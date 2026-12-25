#!/usr/bin/env bash
# Check the built Mac app as its user meets it: it opens a window, the menu bar
# and the Edit shortcuts work, ⌘Q quits it, its data is where it belongs and
# its sandbox stays quiet (#1439).
#
# The headless tests mock the platform underneath the menus, and the
# integration tests drive widgets from inside the app. Neither sees AppKit:
# only clicking the real menu bar shows that an item reaches the text field,
# and only a real ⌘Q shows that the app quits. So this drives the release app
# through System Events, which needs the Accessibility permission that GitHub's
# macOS runners grant to bash and osascript.
#
# It opens an app that uses the real Jeeves store and drives it with synthetic
# input, so it runs in CI only.
#
# Usage: infra/ci/macos-app-check.sh <app-path>
#   <app-path>  the built Jeeves.app, relative to the current directory
#
# Exit status: 0 when every check passed, 1 when one failed, 2 when called
# wrongly or outside CI.
#
# Written for the bash 3.2 that macOS ships.
set -euo pipefail

if [ "$#" -ne 1 ]; then
  echo "usage: $0 <app-path>" >&2
  exit 2
fi
if [ "${CI:-}" != "true" ]; then
  echo "This drives the real app over the real Jeeves store: it runs only where CI=true." >&2
  exit 2
fi

app_path="$1"
# The executable's name, which is also what System Events calls the process.
process_name="Jeeves"
bundle_id="loonyb.in.jeeves"
container="${HOME}/Library/Containers/${bundle_id}/Data"

# Sandbox denials that are Apple's own frameworks probing for something Jeeves
# does not need. Each entry is a fixed string matched against the whole log
# line, with a comment saying why it is harmless. A file or network denial
# caused by Jeeves's own code is never added here.
allowed_denials=()

work_dir="$(mktemp -d)"
launch_count=0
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

window_count() {
  system_events "count windows of process \"${process_name}\""
}

has_a_second_window() { [ "$(window_count 2>/dev/null || echo 0)" -ge 2 ]; }
has_one_window() { [ "$(window_count 2>/dev/null || echo 0)" -eq 1 ]; }

app_is_hidden() {
  [ "$(system_events "get visible of process \"${process_name}\"" 2>/dev/null)" = "false" ]
}

bring_to_front() {
  system_events "set frontmost of process \"${process_name}\" to true" >/dev/null
  sleep 1
}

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

press() {
  system_events "$1" >/dev/null || fail "Could not press a key: $1"
  sleep 1
}

expect_clipboard() {
  local found
  found="$(pbpaste)"
  [ "$found" = "$1" ] ||
    fail "$2: the clipboard holds '${found}', not '$1'."
}

echo "CHECK: the app is sandboxed, offline, and states its minimum macOS"
[ -d "$app_path" ] || fail "No app at ${app_path}."
codesign -d --entitlements - --xml "$app_path" >"$work_dir/entitlements.plist" 2>"$work_dir/codesign.err" ||
  fail "Could not read the entitlements of ${app_path}: $(cat "$work_dir/codesign.err")"
# Sandboxed with no outgoing connections, so everything checked below happens
# offline.
refusal="$("$(dirname "$0")/macos-entitlements-check.sh" <"$work_dir/entitlements.plist" 2>&1)" ||
  fail "$refusal"
minimum_version="$(/usr/libexec/PlistBuddy -c 'Print :LSMinimumSystemVersion' "$app_path/Contents/Info.plist")" ||
  fail "The app states no minimum macOS version."
[ "$minimum_version" = "12.0" ] ||
  fail "The minimum macOS version is ${minimum_version}, not 12.0."
echo "OK: sandboxed, no outgoing connections, macOS 12.0 or later"

if app_is_running; then
  echo "::warning::A ${process_name} was still running before this check; ending it."
  pkill -x "$process_name" || true
  wait_up_to 10 app_has_quit || fail "An earlier ${process_name} would not end."
fi

echo "CHECK: the app opens a window titled Jeeves"
open_app
echo "OK: window titled Jeeves"

echo "CHECK: About Jeeves"
click_menu "Jeeves" "About Jeeves"
wait_up_to 10 has_a_second_window || fail "About Jeeves opened no window."
system_events "tell process \"${process_name}\"
repeat with w in (every window whose name is not \"Jeeves\")
click (first button of w whose subrole is \"AXCloseButton\")
end repeat
end tell" >/dev/null || fail "Could not close the About window."
wait_up_to 10 has_one_window || fail "The About window did not close."
echo "OK: the About window opened and closed"

echo "CHECK: Hide Jeeves"
bring_to_front
click_menu "Jeeves" "Hide Jeeves"
wait_up_to 10 app_is_hidden || fail "Hide Jeeves left the app on screen."
system_events "set visible of process \"${process_name}\" to true" >/dev/null
bring_to_front
echo "OK: the app hid and came back"

echo "CHECK: the Edit menu in the Search field"
press 'keystroke "/"'
printf 'jeeves menu paste' | pbcopy
click_menu "Edit" "Paste"
printf 'something else' | pbcopy
click_menu "Edit" "Select All"
click_menu "Edit" "Copy"
expect_clipboard "jeeves menu paste" "Edit → Paste, Select All, Copy"
printf 'something else' | pbcopy
click_menu "Edit" "Select All"
click_menu "Edit" "Cut"
expect_clipboard "jeeves menu paste" "Edit → Select All, Cut"
echo "OK: Edit → Paste, Select All, Copy and Cut"

echo "CHECK: the Edit shortcuts"
press 'keystroke "a" using command down'
printf 'jeeves key paste' | pbcopy
press 'keystroke "v" using command down'
printf 'something else' | pbcopy
press 'keystroke "a" using command down'
press 'keystroke "x" using command down'
expect_clipboard "jeeves key paste" "⌘A, ⌘V, ⌘A, ⌘X"
press 'keystroke "v" using command down'
printf 'something else' | pbcopy
press 'keystroke "a" using command down'
press 'keystroke "c" using command down'
expect_clipboard "jeeves key paste" "⌘V, ⌘A, ⌘C"
echo "OK: ⌘A, ⌘X, ⌘V and ⌘C"

echo "CHECK: ⌘Q quits, and the app opens again"
press 'keystroke "q" using command down'
wait_up_to 10 app_has_quit || fail "⌘Q did not end the app within 10 seconds."
open_app

echo "CHECK: the Capture and Search shortcuts"
# ⌘N opens Capture; Return saves what was pasted into it, Escape closes it.
press 'keystroke "n" using command down'
printf 'Captured with the shortcut' | pbcopy
press 'keystroke "v" using command down'
press 'key code 36' # Return
press 'key code 53' # Escape
# So does File → New Capture.
click_menu "File" "New Capture"
printf 'Captured from the menu' | pbcopy
press 'keystroke "v" using command down'
press 'key code 36' # Return
press 'key code 53' # Escape
# ⌘K opens Search, and its field takes the paste. With no field focused, ⌘A
# and ⌘C would copy nothing and the clipboard would still hold the other text.
press 'keystroke "k" using command down'
printf 'jeeves search shortcut' | pbcopy
press 'keystroke "v" using command down'
printf 'something else' | pbcopy
press 'keystroke "a" using command down'
press 'keystroke "c" using command down'
expect_clipboard "jeeves search shortcut" "⌘K opens Search, ⌘A and ⌘C"
echo "OK: ⌘N and File → New Capture captured, and ⌘K opened Search"

click_menu "Jeeves" "Quit Jeeves"
wait_up_to 10 app_has_quit || fail "Quit Jeeves did not end the app within 10 seconds."
echo "OK: ⌘Q and Quit Jeeves end the app, and it opens again"

echo "CHECK: the stores are in Application Support"
support_dir="${container}/Library/Application Support"
documents_dir="${container}/Documents"
for store in jeeves_domain.sqlite jeeves_sync.sqlite; do
  in_support="$(find "$support_dir" -name "$store")" ||
    fail "Could not read ${support_dir}."
  [ -n "$in_support" ] || fail "${store} is not in ${support_dir}."
  if [ -e "$documents_dir" ]; then
    in_documents="$(find "$documents_dir" -name "$store")" ||
      fail "Could not read ${documents_dir}."
    [ -z "$in_documents" ] || fail "${store} is in the Documents folder: ${in_documents}"
  fi
done
echo "OK: both stores are in Application Support"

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
