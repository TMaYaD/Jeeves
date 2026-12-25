# shellcheck shell=bash
# What the checks that drive the Mac app through System Events share (#1439,
# #1440, #1442): naming the app, opening and ending it, failing with what it and
# the system logged, pressing keys, and the last look at the system log.
#
# Sourced by those checks, never run on its own. Sourcing it makes a scratch
# folder, `work_dir`, removes it on exit and ends the app, and starts the period
# `check_system_log` reads. A check writes what the app said to files named
# `output-…` in that folder.
#
# Written for the bash 3.2 that macOS ships.

# The executable's name, which is also what System Events calls the process.
process_name="Jeeves"
# shellcheck disable=SC2034 # read by the script that sources this.
bundle_id="loonyb.in.jeeves"

# Sandbox denials that are Apple's own frameworks probing for something Jeeves
# does not need. Each entry is a fixed string matched against the whole log
# line, with a comment saying why it is harmless. A file or network denial
# caused by Jeeves's own code is never added here.
allowed_denials=()

work_dir="$(mktemp -d)"
log_start="$(date '+%Y-%m-%d %H:%M:%S')"

fail() {
  echo "::error::$1"
  echo "--- what the app wrote ---"
  cat "$work_dir"/output-* 2>/dev/null | tail -100 || true
  echo "--- the system log about ${process_name} ---"
  log show --start "$log_start" --style syslog \
    --predicate "process == \"${process_name}\" OR eventMessage CONTAINS \"${process_name}\"" \
    2>/dev/null | tail -150 || true
  exit 1
}

cleanup() {
  pkill -x "$process_name" 2>/dev/null || true
  rm -rf "$work_dir"
}
trap cleanup EXIT

# Runs one AppleScript statement block against System Events.
system_events() {
  osascript -e "tell application \"System Events\"
$1
end tell"
}

# Waits up to $1 seconds for the command that follows to succeed.
wait_up_to() {
  local deadline=$((SECONDS + $1))
  shift
  until "$@"; do
    if [ "$SECONDS" -ge "$deadline" ]; then
      return 1
    fi
    sleep 1
  done
}

app_is_running() { pgrep -x "$process_name" >/dev/null; }
app_has_quit() { ! app_is_running; }

window_names() {
  system_events "get name of windows of process \"${process_name}\""
}

main_window_is_open() {
  local names
  names="$(window_names 2>/dev/null)" || return 1
  [[ "$names" == *"Jeeves"* ]]
}

bring_to_front() {
  system_events "set frontmost of process \"${process_name}\" to true" >/dev/null
  sleep 1
}

press() {
  system_events "$1" >/dev/null || fail "Could not press a key: $1"
  sleep 1
}

# Ends an app left over from an earlier step, which `open` would otherwise bring
# forward instead of starting a new one.
end_any_earlier_app() {
  if app_is_running; then
    echo "::warning::A ${process_name} was still running before this check; ending it."
    pkill -x "$process_name" || true
    wait_up_to 10 app_has_quit || fail "An earlier ${process_name} would not end."
  fi
}

# Fails on an unhandled exception or a sandbox denial since this file was
# sourced.
check_system_log() {
  echo "CHECK: no unhandled exception and no sandbox denial"
  # A log that cannot be read is not an empty one, so a failed read fails.
  log show --start "$log_start" --style syslog --info \
    --predicate "process == \"${process_name}\" OR ((process == \"kernel\" OR process == \"sandboxd\") AND eventMessage CONTAINS \"${process_name}\")" \
    >"$work_dir/system.log" || fail "Could not read the system log."
  # Nor is a log with nothing of the app's in it: that would pass whatever the
  # app did.
  grep -q -F "${process_name}[" "$work_dir/system.log" ||
    fail "The system log holds nothing from ${process_name}, so it proves nothing."
  exceptions="$(grep -h -i -E 'Unhandled exception|EXCEPTION CAUGHT BY' \
    "$work_dir"/output-* "$work_dir/system.log" || true)"
  [ -z "$exceptions" ] || fail "The app raised an exception: ${exceptions}"
  denials="$(grep -E "Sandbox: ${process_name}\([0-9]+\) deny" "$work_dir/system.log" || true)"
  for allowed in ${allowed_denials[@]+"${allowed_denials[@]}"}; do
    denials="$(printf '%s\n' "$denials" | grep -v -F "$allowed" || true)"
  done
  [ -z "$denials" ] || fail "The sandbox denied the app something:
${denials}"
  echo "OK: no unhandled exception and no sandbox denial"
}
