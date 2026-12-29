#!/usr/bin/env bash
# Check the Linux app as a developer meets it: `make linux` opens one window,
# a second launch does not open another, closing the window ends the app, and
# its data is in the XDG data folder (#1465).
#
# The on-device tests drive widgets from inside the app, so none of them sees
# the window, the single-copy guard or what closing it does.
#
# It runs the app over the real Jeeves store, so it runs in CI only. Run it
# inside a virtual display and a D-Bus session:
#
# Usage: dbus-run-session -- xvfb-run -a infra/ci/linux-app-check.sh
#
# Exit status: 0 when every check passed, 1 when one failed, 2 when called
# wrongly or outside CI.
set -euo pipefail

if [ "$#" -ne 0 ]; then
  echo "usage: $0" >&2
  exit 2
fi
if [ "${CI:-}" != "true" ]; then
  echo "This runs the real app over the real Jeeves store: it runs only where CI=true." >&2
  exit 2
fi

cd "$(dirname "$0")/../.."
binary="app/build/linux/x64/debug/bundle/jeeves"
data_directory="${XDG_DATA_HOME:-$HOME/.local/share}/loonyb.in.jeeves"
work_directory="$(mktemp -d)"
output="$work_directory/make-linux.log"
window_manager_pid=""
make_pid=""

clean_up() {
  status=$?
  if [ "$status" -ne 0 ] && [ -f "$output" ]; then
    echo "----- output of make linux -----"
    cat "$output"
    echo "----- windows -----"
    wmctrl -lG || true
  fi
  # `make linux` leads its own process group: flutter and the app go with it.
  if [ -n "$make_pid" ]; then kill -- "-$make_pid" 2>/dev/null || true; fi
  if [ -n "$window_manager_pid" ]; then kill "$window_manager_pid" 2>/dev/null || true; fi
  rm -rf "$work_directory"
}
trap clean_up EXIT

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

# The ids of the windows titled exactly "Jeeves". `wmctrl -l` prints the id,
# the desktop, the host and then the title.
window_ids() {
  wmctrl -l 2>/dev/null |
    awk '{ id = $1; $1 = $2 = $3 = ""; sub(/^ +/, ""); if ($0 == "Jeeves") print id }'
}

window_count() { window_ids | grep -c . || true; }

window_size() {
  wmctrl -lG | awk -v id="$1" '$1 == id { print $5 "x" $6 }'
}

window_manager_is_up() { wmctrl -m >/dev/null 2>&1; }

window_is_open_or_make_ended() {
  [ "$(window_count)" -ge 1 ] || ! kill -0 "$make_pid" 2>/dev/null
}

size_differs_from() { [ "$(window_size "$window_id")" != "$1" ]; }

app_has_ended() { ! pgrep -x jeeves >/dev/null; }

openbox >"$work_directory/openbox.log" 2>&1 &
window_manager_pid=$!
wait_up_to 30 window_manager_is_up || fail "The window manager did not start."

echo "CHECK: make linux opens one window titled Jeeves"
setsid make linux >"$output" 2>&1 </dev/null &
make_pid=$!
wait_up_to 600 window_is_open_or_make_ended ||
  fail "No window titled Jeeves appeared within 10 minutes."
[ "$(window_count)" -ge 1 ] || fail "make linux ended without opening a window."
# The window is there before the app has finished starting.
sleep 15
[ "$(window_count)" -eq 1 ] || fail "Expected one window titled Jeeves, found $(window_count)."
window_id="$(window_ids)"

echo "CHECK: the window can be resized"
size_before="$(window_size "$window_id")"
wmctrl -i -r "$window_id" -e 0,-1,-1,1000,700
wait_up_to 10 size_differs_from "$size_before" ||
  fail "The window stayed ${size_before}."

echo "CHECK: a second launch opens no second window"
second_status=0
timeout 10 "$binary" >"$work_directory/second-launch.log" 2>&1 || second_status=$?
[ "$second_status" -eq 0 ] ||
  fail "The second launch exited with ${second_status}: $(cat "$work_directory/second-launch.log")"
[ "$(window_count)" -eq 1 ] || fail "Expected one window titled Jeeves, found $(window_count)."

echo "CHECK: closing the window ends the app"
wmctrl -i -c "$window_id"
wait_up_to 10 app_has_ended || fail "Jeeves was still running 10 seconds after its window closed."
# Let flutter write its last lines.
wait "$make_pid" || true

echo "CHECK: the stores are in the XDG data folder, not in Documents"
for store in jeeves_domain.sqlite jeeves_sync.sqlite; do
  [ -f "$data_directory/$store" ] || fail "No ${store} in ${data_directory}."
  [ ! -e "$HOME/Documents/$store" ] || fail "${store} is in ${HOME}/Documents."
done

# `libsecret_error: KeyringLocked` warnings are expected: there is no keyring.
echo "CHECK: the app raised no exception"
# Without this line the output is not the running app's, and proves nothing.
grep -q "Dart VM Service" "$output" || fail "flutter run never attached to the app."
if grep -E "Unhandled exception|EXCEPTION CAUGHT BY|MissingPluginException" "$output"; then
  fail "The app raised an exception."
fi

echo "OK: the Linux app passed every check"
