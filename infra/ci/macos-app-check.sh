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
# shellcheck source=infra/ci/macos-app-lib.sh
. "$(dirname "$0")/macos-app-lib.sh"
container="${HOME}/Library/Containers/${bundle_id}/Data"

launch_count=0

window_count() {
  system_events "count windows of process \"${process_name}\""
}

has_a_second_window() { [ "$(window_count 2>/dev/null || echo 0)" -ge 2 ]; }
has_one_window() { [ "$(window_count 2>/dev/null || echo 0)" -eq 1 ]; }

app_is_hidden() {
  [ "$(system_events "get visible of process \"${process_name}\"" 2>/dev/null)" = "false" ]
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

expect_clipboard() {
  local found
  found="$(pbpaste)"
  [ "$found" = "$1" ] ||
    fail "$2: the clipboard holds '${found}', not '$1'."
}

echo "CHECK: Hardened Runtime, exactly the expected entitlements and the minimum macOS"
[ -d "$app_path" ] || fail "No app at ${app_path}."
codesign -d --entitlements - --xml "$app_path" >"$work_dir/entitlements.plist" 2>"$work_dir/codesign.err" ||
  fail "Could not read the entitlements of ${app_path}: $(cat "$work_dir/codesign.err")"
# Exactly the sandbox, outgoing connections, the files the user picks, the
# folder shared items arrive in and the app's own frameworks.
refusal="$("$(dirname "$0")/macos-entitlements-check.sh" <"$work_dir/entitlements.plist" 2>&1)" ||
  fail "$refusal"
# Hardened Runtime does not show in the entitlements, only in the signature's
# flags. The Share extension is a program of its own and is signed separately.
for program in "$app_path" "$app_path/Contents/PlugIns/JeevesShare.appex"; do
  signature="$(codesign -dv "$program" 2>&1)" ||
    fail "Could not read the signature of ${program}: ${signature}"
  printf '%s\n' "$signature" | grep -q -E 'flags=0x[0-9a-f]+\([a-z,-]*runtime' ||
    fail "${program} is not signed with Hardened Runtime: ${signature}"
done
minimum_version="$(/usr/libexec/PlistBuddy -c 'Print :LSMinimumSystemVersion' "$app_path/Contents/Info.plist")" ||
  fail "The app states no minimum macOS version."
[ "$minimum_version" = "12.0" ] ||
  fail "The minimum macOS version is ${minimum_version}, not 12.0."
echo "OK: Hardened Runtime, the listed entitlements only, macOS 12.0 or later"

end_any_earlier_app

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

echo "CHECK: ⌘N and File → New Capture each left one Capture"
# The shortcuts above opened the sheet and took the paste. What they saved is
# in the store, once each; the app has quit, so nothing is still on its way.
domain_store="$(find "$support_dir" -name jeeves_domain.sqlite)" ||
  fail "Could not read ${support_dir}."
[ -n "$domain_store" ] || fail "No Jeeves store in ${support_dir}."
for title in 'Captured with the shortcut' 'Captured from the menu'; do
  count="$(sqlite3 "$domain_store" "SELECT count(*) FROM captures WHERE title = '${title}';")" ||
    fail "Could not read the Captures in ${domain_store}."
  [ "$count" = "1" ] ||
    fail "The store holds ${count} Captures titled '${title}', not one."
done
echo "OK: one Capture from ⌘N and one from File → New Capture"

check_system_log
