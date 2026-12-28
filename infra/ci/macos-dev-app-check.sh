#!/usr/bin/env bash
# Check that the release app and a development build are two apps that live side
# by side (#1596): each has its own identifier and name, the development build
# leaves the release app's stores alone, and both can be open at once.
#
# It opens apps that use the real Jeeves stores and drives them with synthetic
# input, so it runs in CI only.
#
# Usage: infra/ci/macos-dev-app-check.sh <release-app> <dev-app>
#   <release-app>  the release Jeeves.app, opened at least once already,
#                  relative to the current directory
#   <dev-app>      the debug "Jeeves dev.app", relative to the current directory
#
# Exit status: 0 when every check passed, 1 when one failed, 2 when called
# wrongly or outside CI.
#
# Written for the bash 3.2 that macOS ships.
set -euo pipefail

if [ "$#" -ne 2 ]; then
  echo "usage: $0 <release-app> <dev-app>" >&2
  exit 2
fi
if [ "${CI:-}" != "true" ]; then
  echo "This drives the real apps over the real Jeeves stores: it runs only where CI=true." >&2
  exit 2
fi

script_dir="$(cd "$(dirname "$0")" && pwd)"
# shellcheck source=infra/ci/macos-app-lib.sh
. "${script_dir}/macos-app-lib.sh"

release_name="Jeeves"
release_id="loonyb.in.jeeves"
dev_name="Jeeves dev"
dev_id="loonyb.in.jeeves.dev"
# The library's helpers act on the app named here.
process_name="$dev_name"

# In place of the library's: ends both apps.
cleanup() {
  pkill -x "$release_name" 2>/dev/null || true
  pkill -x "$dev_name" 2>/dev/null || true
  rm -rf "$work_dir"
}

# Where the app with identifier $1 keeps its data.
container_of() {
  printf '%s' "${HOME}/Library/Containers/$1/Data"
}

plist_value() {
  /usr/libexec/PlistBuddy -c "Print :$2" "$1/Contents/Info.plist" ||
    fail "Could not read $2 from $1."
}

# Fails unless the app at $1 and its Share extension are called $2 and carry the
# identifier $3.
expect_identity() {
  local app="$1" name="$2" id="$3"
  local extension="$1/Contents/PlugIns/JeevesShare.appex"
  [ -d "$extension" ] || fail "No Share extension at ${extension}."
  [ "$(plist_value "$app" CFBundleIdentifier)" = "$id" ] ||
    fail "${app} does not have the identifier ${id}."
  [ "$(plist_value "$app" CFBundleName)" = "$name" ] ||
    fail "${app} is not named ${name}."
  [ "$(plist_value "$extension" CFBundleIdentifier)" = "${id}.share" ] ||
    fail "${extension} does not have the identifier ${id}.share."
  [ "$(plist_value "$extension" CFBundleDisplayName)" = "$name" ] ||
    fail "${extension} is not shown as ${name} in the Share menu."
}

# Fails unless the program at $1 is signed to reach the development Share folder
# and no other folder.
expect_dev_shared_folder() {
  local refusal
  codesign -d --entitlements - --xml "$1" >"$work_dir/entitlements.plist" 2>"$work_dir/codesign.err" ||
    fail "Could not read the entitlements of $1: $(cat "$work_dir/codesign.err")"
  refusal="$(python3 -I -c '
import plistlib
import sys

entitlements = plistlib.loads(sys.stdin.buffer.read().rstrip(b"\0"))
exception = "com.apple.security.temporary-exception.files.home-relative-path.read-write"
expected = ["/Library/Application Support/loonyb.in.jeeves.dev.shared/"]
if entitlements.get(exception) != expected:
    sys.exit("It may write to %r, not %r." % (entitlements.get(exception), expected))
' <"$work_dir/entitlements.plist" 2>&1)" ||
    fail "$1: ${refusal}"
}

# A checksum and the path of each file of the release app's stores.
release_stores() {
  find "$(container_of "$release_id")" -name 'jeeves_*.sqlite*' -type f \
    -exec shasum {} + | sort -k 2
}

# Whether the app has a window titled exactly as the app is named.
has_its_window() {
  [ "$(system_events "exists window \"${process_name}\" of process \"${process_name}\"" 2>/dev/null)" = "true" ]
}

# Opens the app at $1, which is the one `process_name` names.
open_app() {
  open --stdout "$work_dir/output-${process_name}.out" \
    --stderr "$work_dir/output-${process_name}.err" "$1"
  wait_up_to 60 has_its_window ||
    fail "No window titled ${process_name} appeared within 60 seconds."
  # The window is there before the first frame is.
  sleep 5
}

quit_app() {
  bring_to_front
  press 'keystroke "q" using command down'
  wait_up_to 15 app_has_quit || fail "⌘Q did not end ${process_name} within 15 seconds."
}

[ -d "$1" ] || fail "No app at $1."
[ -d "$2" ] || fail "No app at $2."
release_app="$(cd "$1" && pwd)"
dev_app="$(cd "$2" && pwd)"

echo "CHECK: two identifiers and two names"
expect_identity "$release_app" "$release_name" "$release_id"
expect_identity "$dev_app" "$dev_name" "$dev_id"
echo "OK: ${release_name} is ${release_id}, ${dev_name} is ${dev_id}"

echo "CHECK: the development app reaches its own Share folder only"
expect_dev_shared_folder "$dev_app"
expect_dev_shared_folder "$dev_app/Contents/PlugIns/JeevesShare.appex"
echo "OK: the app and its extension"

process_name="$release_name"
end_any_earlier_app
process_name="$dev_name"
end_any_earlier_app

echo "CHECK: using the development app leaves the release app's stores alone"
before="$(release_stores)" || fail "Could not read the release app's stores."
[ -n "$before" ] || fail "The release app has no stores, so there is nothing to compare."
open_app "$dev_app"
quit_app
after="$(release_stores)" || fail "Could not read the release app's stores."
[ "$before" = "$after" ] ||
  fail "The release app's stores changed. Before:
${before}
After:
${after}"
dev_store="$(find "$(container_of "$dev_id")" -name jeeves_domain.sqlite)" ||
  fail "Could not read the development app's container."
[ -n "$dev_store" ] || fail "The development app has no store of its own."
echo "OK: the release stores are untouched, and ${dev_name} has its own"

echo "CHECK: both apps are open at the same time"
process_name="$release_name"
open_app "$release_app"
process_name="$dev_name"
open_app "$dev_app"
has_its_window || fail "${dev_name} is not open beside ${release_name}."
quit_app
process_name="$release_name"
has_its_window || fail "${release_name} did not stay open beside ${dev_name}."
quit_app
echo "OK: two processes, with windows titled ${release_name} and ${dev_name}"

process_name="$dev_name"
check_system_log
