#!/usr/bin/env bash
# Check the packaged Linux app as a user meets it: the tarball unpacked on a
# machine without Flutter, started from its launcher entry.
#
# That machine is a clean Ubuntu container holding nothing but the runtime
# packages README.md names. The check runs the real app over the real Jeeves
# store, so it runs in CI only.
#
# Usage: infra/ci/linux-bundle-check.sh <jeeves-linux-<arch>.tar.gz>
#
# The script runs in three places: on the runner (above), as root in the
# container (--in-container), and as the ordinary user there (--as-user).
#
# Exit status: 0 when every check passed, 1 when one failed, 2 when called
# wrongly or outside CI.
set -euo pipefail

# ubuntu:24.04, pinned by digest so that a rebuilt tag cannot change what this
# proves. The container's release has to be the runner's own, checked below.
image="ubuntu:24.04@sha256:541f4bc68ba6724c7bbf055e3f8e9fd1be134f690a5521a22e7904249ed82f09"

# Where the container keeps what the program and the launcher script wrote.
log_directory="/tmp/jeeves-bundle-check"
app_output="${log_directory}/app.log"
launcher_output="${log_directory}/launcher.log"

folder=""
stop_file=""
started_pid=""

fail() {
  echo "FAIL: $*" >&2
  exit 1
}

# Runs the command every second until it succeeds, for at most $1 seconds.
wait_up_to() {
  local seconds_left="$1"
  shift
  until "$@"; do
    [ "$seconds_left" -gt 0 ] || return 1
    seconds_left=$((seconds_left - 1))
    sleep 1
  done
}

# On the runner: hand the tarball to a container that has never seen the
# repository, Flutter or a build.
run_in_container() {
  local tarball script runner_release
  if [ "$#" -ne 1 ]; then
    echo "usage: $0 <jeeves-linux-<arch>.tar.gz>" >&2
    exit 2
  fi
  if [ "${CI:-}" != "true" ]; then
    echo "This runs the real app over the real Jeeves store: it runs only where CI=true." >&2
    exit 2
  fi
  script="$(cd -- "$(dirname -- "$0")" && pwd -P)/$(basename -- "$0")"
  tarball="$(cd -- "$(dirname -- "$1")" && pwd -P)/$(basename -- "$1")"
  if [ ! -f "$tarball" ]; then
    echo "No tarball at $1: run make linux-bundle first." >&2
    exit 2
  fi
  runner_release="$(grep -E '^VERSION_ID=' /etc/os-release | cut -d '"' -f 2)"
  # Only the tarball and this script go in, and neither can be written to.
  docker run --rm \
    --volume "${tarball}:/check/jeeves.tar.gz:ro" \
    --volume "${script}:/check/linux-bundle-check.sh:ro" \
    "$image" \
    bash /check/linux-bundle-check.sh --in-container /check/jeeves.tar.gz "$runner_release"
}

# In the container, as root: make a machine that has what a user is told to
# install, then hand over to a user who unpacks the tarball and runs it.
in_container() {
  local tarball="$1" runner_release="$2" container_release ldd_output ldd_status
  export DEBIAN_FRONTEND=noninteractive
  container_release="$(grep -E '^VERSION_ID=' /etc/os-release | cut -d '"' -f 2)"
  [ "$container_release" = "$runner_release" ] ||
    fail "The container is Ubuntu ${container_release} and the runner Ubuntu ${runner_release}."

  # What README.md tells a user to install, and nothing else.
  apt-get update
  apt-get install -y --no-install-recommends libgtk-3-0t64 libsecret-1-0

  # Where a user unpacks: their own folder, which may have a space in its name.
  useradd --create-home --shell /bin/bash jeeves
  install --directory --owner jeeves --group jeeves "/home/jeeves/My Apps"
  tar -xzf "$tarball" -C "/home/jeeves/My Apps"
  chown -R jeeves:jeeves "/home/jeeves/My Apps"
  folder="/home/jeeves/My Apps/jeeves"

  echo "CHECK: every library the bundle links to is installed"
  ldd_status=0
  ldd_output="$(LD_LIBRARY_PATH="${folder}/lib" ldd "${folder}/jeeves" "${folder}"/lib/*.so 2>&1)" || ldd_status=$?
  if grep -n "not found" <<<"$ldd_output"; then
    fail "The bundle needs a library this machine does not have."
  fi
  [ "$ldd_status" -eq 0 ] || fail "ldd could not read the bundle: ${ldd_output}"

  # What a desktop already has, plus the tools to look at a window with. The
  # program opens libGLESv2.so.2 while it runs, so ldd above cannot see that it
  # is needed: without libgles2 the app starts and never draws a window.
  apt-get install -y libegl1 libgles2 libgl1-mesa-dri dbus xvfb xdotool x11-utils libgtk-3-bin

  install --directory --owner jeeves --group jeeves "$log_directory"
  # The app runs as that user: using the bundle needs no root.
  su -s /bin/bash jeeves -c "bash /check/linux-bundle-check.sh --as-user '${folder}'"
  echo "OK: the packaged app passed every check"
}

# The processes running the unpacked program, found by /proc/<pid>/exe.
running_app_pids() {
  local process
  for process in /proc/[0-9]*; do
    if [ "$(readlink "${process}/exe" 2>/dev/null || true)" = "${folder}/jeeves" ]; then
      printf '%s\n' "${process#/proc/}"
    fi
  done
}

app_has_ended() { [ -z "$(running_app_pids)" ]; }

wrapper_has_ended() { ! kill -0 "$started_pid" 2>/dev/null; }

# Whether a window titled exactly "Jeeves" is visible on the current display.
window_is_open() {
  xdotool search --onlyvisible --name '^Jeeves$' >/dev/null 2>&1
}

# Starts a command on a display and a session bus of its own, the way a user
# starts an app: no LD_LIBRARY_PATH. The display number is fixed so that the
# checks can look at the same one.
start_on_display() {
  local number="$1"
  shift
  xvfb-run -n "$number" -f "${log_directory}/xvfb-${number}.auth" -s "-screen 0 1280x1024x24" \
    dbus-run-session -- "$@" >>"$app_output" 2>&1 &
  started_pid=$!
}

# Ends the app, and the display and session bus it ran on.
end_app() {
  local pids
  [ -z "$started_pid" ] || touch "$stop_file"
  pids="$(running_app_pids)"
  if [ -n "$pids" ]; then
    printf '%s\n' "$pids" | xargs -r kill || true
    wait_up_to 10 app_has_ended || printf '%s\n' "$pids" | xargs -r kill -9 || true
  fi
  if [ -n "$started_pid" ]; then
    wait_up_to 10 wrapper_has_ended || kill "$started_pid" 2>/dev/null || true
    wait "$started_pid" 2>/dev/null || true
    started_pid=""
    # The next start waits for this file: left behind, it would stop at once.
    rm -f "$stop_file"
  fi
}

# Every failure prints what the program wrote: a window that never opens is
# usually explained there.
print_output() {
  local output
  for output in "$app_output" "$launcher_output"; do
    if [ -f "$output" ]; then
      echo "----- ${output} -----"
      cat "$output"
    fi
  done
  if [ -n "${DISPLAY:-}" ] && command -v xwininfo >/dev/null; then
    echo "----- windows on ${DISPLAY} -----"
    xwininfo -root -children || true
  fi
}

check_no_exception() {
  # An uncaught Dart error reaches the log as "Unhandled Exception:", with a
  # capital E; the other Linux checks search both spellings, and so does this.
  if grep -nE "Unhandled [Ee]xception|EXCEPTION CAUGHT BY|MissingPluginException" "$app_output"; then
    fail "The app raised an exception."
  fi
}

# On the way out: show what the program wrote if the check failed, then end
# whatever is still running.
finish() {
  local status=$?
  if [ "$status" -ne 0 ]; then
    print_output
  fi
  end_app
}

list_files() { (cd "$folder" && find . | LC_ALL=C sort); }

# In the container, as the user: unpacked, started, and started again through
# the launcher entry.
as_user() {
  local display_number window_id wm_class pids
  folder="$1"
  stop_file="${log_directory}/stop"
  export STOP_FILE="$stop_file"
  trap finish EXIT

  list_files >"${log_directory}/files-before"

  echo "CHECK: the unpacked app opens a window"
  display_number=99
  export DISPLAY=":${display_number}" XAUTHORITY="${log_directory}/xvfb-${display_number}.auth"
  start_on_display "$display_number" "${folder}/jeeves"
  wait_up_to 60 window_is_open || fail "No window titled Jeeves appeared within 60 seconds."
  # The window is there before the app has finished starting.
  sleep 15
  [ -n "$(running_app_pids)" ] || fail "The app ended within 15 seconds of opening its window."
  check_no_exception
  end_app

  echo "CHECK: the launcher entry starts that same program"
  "${folder}/add-to-launcher.sh" >"$launcher_output" 2>&1 || fail "add-to-launcher.sh failed."
  display_number=98
  export DISPLAY=":${display_number}" XAUTHORITY="${log_directory}/xvfb-${display_number}.auth"
  # gtk-launch returns as soon as it has started the app, so something has to
  # keep the display and the session bus alive until the checks are done.
  # shellcheck disable=SC2016 # $STOP_FILE is read by the shell started here.
  start_on_display "$display_number" bash -c \
    'gtk-launch loonyb.in.jeeves; while [ ! -e "$STOP_FILE" ]; do sleep 1; done'
  wait_up_to 60 window_is_open || fail "The launcher entry opened no window titled Jeeves within 60 seconds."
  window_id="$(xdotool search --onlyvisible --name '^Jeeves$' | sed -n 1p)"
  wm_class="$(xprop -id "$window_id" WM_CLASS 2>&1)" || fail "xprop could not read window ${window_id}: ${wm_class}"
  grep -q "loonyb.in.jeeves" <<<"$wm_class" || fail "The window's WM_CLASS is ${wm_class}."
  pids="$(running_app_pids)"
  [ -n "$pids" ] || fail "No process is running ${folder}/jeeves."
  echo "The launcher started ${wm_class} from ${folder}/jeeves, pid ${pids}."
  end_app

  # Updating deletes the unpacked folder, so the app must leave it as it is.
  echo "CHECK: the app raised no exception and left its folder as it was"
  check_no_exception
  list_files >"${log_directory}/files-after"
  if ! diff "${log_directory}/files-before" "${log_directory}/files-after"; then
    fail "The app changed the files in the unpacked folder."
  fi
}

case "${1:-}" in
  --in-container) in_container "$2" "$3" ;;
  --as-user) as_user "$2" ;;
  *) run_in_container "$@" ;;
esac
