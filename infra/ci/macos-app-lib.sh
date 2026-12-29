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
  [[ "$names" == *"${process_name}"* ]]
}

bring_to_front() {
  system_events "set frontmost of process \"${process_name}\" to true" >/dev/null
  sleep 1
}

window_count() {
  system_events "count windows of process \"${process_name}\""
}

has_a_second_window() { [ "$(window_count 2>/dev/null || echo 0)" -ge 2 ]; }
has_one_window() { [ "$(window_count 2>/dev/null || echo 0)" -eq 1 ]; }

launch_count=0

# Opens the app at `app_path`, which the sourcing script sets. A script that
# opens the app another way defines its own.
# shellcheck disable=SC2154
open_app() {
  launch_count=$((launch_count + 1))
  open --stdout "$work_dir/output-${launch_count}.out" \
    --stderr "$work_dir/output-${launch_count}.err" "$app_path"
  wait_up_to 30 main_window_is_open ||
    fail "No window titled Jeeves appeared within 30 seconds."
  # The window is there before the first frame is.
  sleep 5
  bring_to_front
}

# Clicks the item $2 of the menu $1.
click_menu() {
  system_events "tell process \"${process_name}\" to click menu item \"$2\" of menu \"$1\" of menu bar item \"$1\" of menu bar 1" >/dev/null ||
    fail "Could not click $1 → $2 in the menu bar."
  sleep 1
}

# Closes every window but the app's own, such as About.
close_other_windows() {
  system_events "tell process \"${process_name}\"
repeat with w in (every window whose name is not \"${process_name}\")
click (first button of w whose subrole is \"AXCloseButton\")
end repeat
end tell" >/dev/null || fail "Could not close the other window."
  wait_up_to 10 has_one_window || fail "The other window did not close."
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

# The macOS open and save dialogs, as sheets of the main window.

# Fails with what System Events sees of the app, which is what there is to go on
# when a dialog was not found.
fail_with_windows() {
  echo "--- the app's windows, as System Events sees them ---"
  system_events "tell process \"${process_name}\" to get entire contents of every window" 2>&1 |
    tr ',' '\n' | tail -100 || true
  fail "$1"
}

# Waits up to $1 seconds for the command after $2, which names what is waited
# for. A check that has more to watch while it waits redefines this.
expect_soon() {
  local seconds="$1" what="$2"
  shift 2
  wait_up_to "$seconds" "$@" ||
    fail_with_windows "Waited ${seconds} seconds for ${what}."
}

# Whether $1, an AppleScript reference within the app's process, exists: prints
# true or false.
exists_in_app() {
  system_events "tell process \"${process_name}\" to exists $1" 2>/dev/null
}

sheet_is_open() { [ "$(exists_in_app "sheet 1 of window \"${process_name}\"")" = "true" ]; }
go_to_is_open() {
  [ "$(exists_in_app "sheet 1 of sheet 1 of window \"${process_name}\"")" = "true" ]
}
go_to_is_closed() {
  [ "$(exists_in_app "sheet 1 of sheet 1 of window \"${process_name}\"")" = "false" ]
}

# Points the open or save dialog at $1, through its "Go to" field.
go_to() {
  press 'keystroke "g" using {command down, shift down}'
  expect_soon 30 "the Go to field" go_to_is_open
  press "keystroke \"$1\""
  press 'key code 36'
  expect_soon 30 "the Go to field to close" go_to_is_closed
}

# Return opens the file that is selected, or saves into the folder shown under
# the suggested name.
choose() {
  go_to "$1"
  press 'key code 36'
}

# The Keychain checks. The script that uses them sets `keychain_service`.

# `security` exits with this for errSecItemNotFound. Any other failure says
# nothing about whether an item is there.
item_not_found_status=44

# shellcheck disable=SC2154  # keychain_service is the sourcing script's.
delete_keychain_items() {
  local deleted=0 status
  while :; do
    status=0
    security delete-generic-password -s "$keychain_service" >/dev/null 2>&1 || status=$?
    [ "$status" -ne "$item_not_found_status" ] || return 0
    [ "$status" -eq 0 ] ||
      fail "Could not delete a Keychain item: security gave exit status ${status}."
    deleted=$((deleted + 1))
    [ "$deleted" -lt 100 ] || fail "The Keychain items would not go."
  done
}

# Whether Jeeves holds a Keychain item. Only attributes are asked for, and they
# are thrown away: no secret is read or printed. A lookup that could not be made
# fails the check rather than answering "no".
keychain_holds() {
  local status=0
  security find-generic-password "$@" >/dev/null 2>&1 || status=$?
  [ "$status" -ne "$item_not_found_status" ] || return 1
  [ "$status" -eq 0 ] ||
    fail "Could not look in the Keychain: security gave exit status ${status}."
}

# Fails unless signing out removed the session from the Keychain.
expect_signed_out() {
  local item
  # An unavailable Keychain can also answer "not found". The device's keys
  # outlive a sign-out, so one that can be read still lists an item.
  keychain_holds -s "$keychain_service" ||
    fail "The Keychain lists no item at all under ${keychain_service}, so it cannot show that the session is gone."
  for item in jwt_token refresh_token; do
    if keychain_holds -s "$keychain_service" -a "$item"; then
      fail "Signing out left ${item} in the Keychain."
    fi
  done
}

# Fails when the Keychain refused the app, whether the app said so itself or
# only the system log did. Run after check_system_log, which collects that log.
expect_no_keychain_errors() {
  local keychain_errors
  [ -f "$work_dir/system.log" ] || fail "There is no system log to search."
  # What macOS and the plugin say on refusal. The numbers are matched whole,
  # since the system log is full of identifiers that may hold the same digits.
  keychain_errors="$(grep -h -E \
    'Unexpected security result code|errSecMissingEntitlement|(^|[^0-9A-Za-z])-(34018|25291)($|[^0-9A-Za-z])' \
    "$work_dir"/output-* "$work_dir/system.log" || true)"
  [ -z "$keychain_errors" ] || fail "The Keychain refused the app: ${keychain_errors}"
}
