#!/usr/bin/env bash
# Check that what is shared into the built Mac app reaches the Inbox exactly
# once, shared while Jeeves is closed and while it is open, and that neither the
# app nor its Share extension is denied anything by the sandbox (#1458).
#
# The shares go through the real macOS Share service, from a small helper app
# (infra/ci/share-to-jeeves.swift). It switches the extension on, empties the
# shared folder and reads the real Jeeves store, so it runs in CI only, after
# the app has been opened once.
#
# Usage: infra/ci/macos-share-check.sh <app-path>
#   <app-path>  the release Jeeves.app, relative to the current directory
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
  echo "This shares into the real app and empties the shared folder: it runs only where CI=true." >&2
  exit 2
fi

script_dir="$(cd "$(dirname "$0")" && pwd)"
process_name="Jeeves"
extension_name="JeevesShare"
extension_id="loonyb.in.jeeves.share"
shared_folder="${HOME}/Library/Application Support/loonyb.in.jeeves.shared"
shared_entitlement="/Library/Application Support/loonyb.in.jeeves.shared/"
lsregister="/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister"
# The app's own Application Support folder, inside its container.
support_root="${HOME}/Library/Containers/loonyb.in.jeeves/Data/Library/Application Support"

# Sandbox denials that are Apple's own frameworks probing for something neither
# program needs. Each entry is a fixed string matched against the whole log
# line, with a comment saying why it is harmless. A file or network denial
# caused by our own code is never added here.
allowed_denials=(
  # A probe of the machine's NVMe drive, seen once as the app started. It is a
  # device, not a file or the network: neither program has any code that opens
  # one, and every share still arrived exactly once.
  "iokit-open-user-client AppleNVMeEANUC"
)

work_dir="$(mktemp -d)"
log_start="$(date '+%Y-%m-%d %H:%M:%S')"

fail() {
  echo "::error::$1"
  echo "--- the extensions macOS knows for ${extension_id} ---"
  pluginkit -m -A -D -v -i "$extension_id" 2>&1 || true
  echo "--- the shared folder ---"
  ls -lR "$shared_folder" 2>&1 || true
  echo "--- what the app wrote ---"
  cat "$work_dir"/output-* 2>/dev/null | tail -100 || true
  echo "--- the system log about ${process_name} ---"
  log show --start "$log_start" --style syslog --info \
    --predicate "process == \"${process_name}\" OR process == \"${extension_name}\" OR eventMessage CONTAINS \"${extension_name}\" OR eventMessage CONTAINS \"${extension_id}\" OR eventMessage CONTAINS \"loonyb.in.jeeves.shared\"" \
    2>/dev/null | tail -200 || true
  exit 1
}

cleanup() {
  pkill -x share-to-jeeves 2>/dev/null || true
  pkill -x "$process_name" 2>/dev/null || true
  rm -rf "$work_dir"
}
trap cleanup EXIT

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

app_has_quit() { ! pgrep -x "$process_name" >/dev/null; }

# Runs one AppleScript statement block against System Events.
system_events() {
  osascript -e "tell application \"System Events\"
$1
end tell"
}

main_window_is_open() {
  local names
  names="$(system_events "get name of windows of process \"${process_name}\"" 2>/dev/null)" || return 1
  [[ "$names" == *"${process_name}"* ]]
}

front_process() {
  system_events "get name of first process whose frontmost is true"
}

finder_is_in_front() { [ "$(front_process 2>/dev/null)" = "Finder" ]; }

launch_count=0

open_app() {
  launch_count=$((launch_count + 1))
  open --stdout "$work_dir/output-${launch_count}.out" \
    --stderr "$work_dir/output-${launch_count}.err" "$app_path"
  wait_up_to 30 main_window_is_open ||
    fail "No window titled Jeeves appeared within 30 seconds."
}

quit_app() {
  system_events "set frontmost of process \"${process_name}\" to true" >/dev/null
  sleep 1
  system_events "tell process \"${process_name}\" to click menu item \"Quit Jeeves\" of menu \"Jeeves\" of menu bar item \"Jeeves\" of menu bar 1" >/dev/null ||
    fail "Could not quit ${process_name} from its menu."
  wait_up_to 10 app_has_quit || fail "Quit Jeeves did not end the app within 10 seconds."
}

# What is still waiting to become a Capture, in the shared folder or in the
# app's own.
waiting_items() {
  find "${shared_folder}/share_inbox" "${shared_folder}/capture_attachments" \
    "$(dirname "$store")/share_inbox" -type f 2>/dev/null
}
nothing_is_waiting() { [ -z "$(waiting_items)" ]; }

query() {
  sqlite3 "$store" "$1"
}

# How many Captures shared through the share sheet match the SQL condition $1.
capture_count() {
  query "SELECT count(*) FROM captures WHERE capture_source = 'share_sheet' AND ($1);"
}

expect_count() {
  local found
  found="$(capture_count "$1")" || fail "Could not read ${store}."
  [ "$found" = "$2" ] || fail "$3: ${found} Captures, not $2."
}

[ -d "$1" ] || fail "No app at $1."
app_path="$(cd "$1" && pwd)"
extension_path="${app_path}/Contents/PlugIns/${extension_name}.appex"
[ -d "$extension_path" ] || fail "The app holds no extension at ${extension_path}."

echo "CHECK: the extension is sandboxed, offline, and reaches the shared folder only"
codesign -d --entitlements - --xml "$extension_path" >"$work_dir/entitlements.plist" 2>"$work_dir/codesign.err" ||
  fail "Could not read the entitlements of ${extension_path}: $(cat "$work_dir/codesign.err")"
refusal="$("${script_dir}/macos-entitlements-check.sh" <"$work_dir/entitlements.plist" 2>&1)" ||
  fail "$refusal"
refusal="$(python3 -I -c '
import plistlib
import sys

entitlements = plistlib.loads(sys.stdin.buffer.read().rstrip(b"\0"))
exception = "com.apple.security.temporary-exception.files.home-relative-path.read-write"
# Xcode adds this one itself to a locally signed build.
entitlements.pop("com.apple.security.get-task-allow", None)
expected = {"com.apple.security.app-sandbox": True, exception: [sys.argv[1]]}
if entitlements != expected:
    sys.exit("The extension is entitled to %r, not %r." % (entitlements, expected))
' "$shared_entitlement" <"$work_dir/entitlements.plist" 2>&1)" ||
  fail "$refusal"
echo "OK: the sandbox and the shared folder, nothing else"

echo "CHECK: macOS offers the release app's extension"
# The integration tests leave a Debug copy of the app registered, with an
# extension of the same identifier.
debug_app="$(dirname "$(dirname "$app_path")")/Debug/${process_name}.app"
if [ -d "$debug_app" ]; then
  "$lsregister" -u "$debug_app" || echo "::warning::Could not unregister ${debug_app}."
fi
"$lsregister" -f "$app_path" || fail "Could not register ${app_path}."
extension_is_registered() {
  pluginkit -m -A -D -v -i "$extension_id" 2>/dev/null | grep -q -F "$extension_path"
}
wait_up_to 60 extension_is_registered ||
  fail "macOS did not register ${extension_path}."
# Not 'pluginkit -a', which can unregister an embedded extension.
pluginkit -e use -i "$extension_id" || fail "Could not switch the extension on."
pluginkit -m -A -D -v -i "$extension_id"
echo "OK: registered and switched on"

echo "CHECK: a text shared while Jeeves is closed is queued"
if ! app_has_quit; then
  echo "::warning::A ${process_name} was still running before this check; ending it."
  pkill -x "$process_name" || true
  wait_up_to 10 app_has_quit || fail "An earlier ${process_name} would not end."
fi
store="$(find "$support_root" -name jeeves_domain.sqlite | head -1)" ||
  fail "Could not read ${support_root}."
[ -n "$store" ] || fail "No Jeeves store: the app must have been opened first."
# Gone, so that the extension has to make it: a share may come before Jeeves
# was ever opened.
rm -rf "$shared_folder"

helper="${work_dir}/ShareToJeeves.app/Contents"
mkdir -p "${helper}/MacOS"
swiftc -target "$(uname -m)-apple-macosx12.0" -o "${helper}/MacOS/share-to-jeeves" \
  "${script_dir}/share-to-jeeves.swift" ||
  fail "Could not compile the helper that shares."
cat >"${helper}/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleExecutable</key><string>share-to-jeeves</string>
  <key>CFBundleIdentifier</key><string>loonyb.in.share-to-jeeves</string>
  <key>CFBundleName</key><string>Share to Jeeves</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>NSPrincipalClass</key><string>NSApplication</string>
</dict>
</plist>
PLIST

# Shares one item and waits for macOS to report it done.
share() {
  "${helper}/MacOS/share-to-jeeves" "$1" "$2" || fail "Could not share the $1 into Jeeves."
}

# The queued files that hold $1.
queued_with() {
  grep -l -F "$1" "$shared_folder"/share_inbox/*.json 2>/dev/null
}
is_queued() { queued_with "$1" >/dev/null; }

text="shared while Jeeves was closed $$"
share text "$text"
wait_up_to 30 is_queued "$text" || fail "No queued file holds the shared text."
queued="$(queued_with "$text")"
echo "Queued at ${queued}:"
cat "$queued"
echo
mode="$(stat -f '%Lp' "$shared_folder")"
[ "$mode" = "700" ] || fail "The shared folder's mode is ${mode}, not 700."
app_has_quit || fail "Sharing opened ${process_name}."
echo "OK: queued, the folder is the user's alone, and Jeeves stayed closed"

echo "CHECK: a link and an image shared while Jeeves is closed are queued"
closed_text="a second text shared while Jeeves was closed $$"
link="https://example.com/jeeves-share-$$"
image="${work_dir}/shared.png"
python3 -I -c '
import base64
import sys

png = "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNkYPhfDwAChwGA60e6kgAAAABJRU5ErkJggg=="
open(sys.argv[1], "wb").write(base64.b64decode(png))
' "$image"
share text "$closed_text"
share link "$link"
share file "$image"
queued_count() {
  find "${shared_folder}/share_inbox" -name '*.json' 2>/dev/null | wc -l | tr -d ' '
}
all_are_queued() { [ "$(queued_count)" = "4" ]; }
wait_up_to 30 all_are_queued || fail "$(queued_count) items are queued, not 4."
app_has_quit || fail "Sharing opened ${process_name}."
echo "OK: four items queued"

echo "CHECK: opening Jeeves turns each into one Capture"
open_app
wait_up_to 30 nothing_is_waiting || fail "Still waiting: $(waiting_items)"
quit_app
expect_count "title = '${text}'" 1 "The first text"
expect_count "title = '${closed_text}'" 1 "The second text"
expect_count "notes = '${link}'" 1 "The link"
expect_count "1" 4 "All shared Captures"
attachments="$(query "SELECT a.relative_path FROM capture_attachments a JOIN captures c ON c.id = a.capture_id WHERE c.capture_source = 'share_sheet';")" ||
  fail "Could not read the attachments in ${store}."
[ "$(printf '%s' "$attachments" | grep -c .)" = "1" ] ||
  fail "Not one attachment: ${attachments}"
cmp "$image" "$(dirname "$store")/${attachments}" ||
  fail "The stored image is not the one shared."
echo "OK: one Capture each, and the image byte for byte"

echo "CHECK: a text shared while Jeeves is open is collected without a restart"
open_app
# Its first pass over the queue is done before anything new is shared.
sleep 5
# With Finder in front, Jeeves is not brought back to the foreground when the
# helper ends, so only its watch on the folder can find the item.
open -a Finder
wait_up_to 10 finder_is_in_front || fail "Could not put Finder in front."
open_text="shared while Jeeves was open $$"
share text "$open_text"
open_text_is_a_capture() { [ "$(capture_count "title = '${open_text}'" 2>/dev/null)" = "1" ]; }
wait_up_to 30 open_text_is_a_capture ||
  fail "The text shared while Jeeves was open did not reach the Inbox. In front: $(front_process)."
[ "$(front_process)" != "$process_name" ] ||
  fail "Jeeves came back to the front, so this does not show that it watches the folder."
wait_up_to 10 nothing_is_waiting || fail "Still waiting: $(waiting_items)"
quit_app
open_app
sleep 5
quit_app
expect_count "title = '${open_text}'" 1 "The text shared while open"
expect_count "1" 5 "All shared Captures after opening again"
echo "OK: collected while open, and every Capture is still there once"

echo "CHECK: no sandbox denial"
# A log that cannot be read is not an empty one, so a failed read fails.
log show --start "$log_start" --style syslog --info \
  --predicate "process == \"${process_name}\" OR process == \"${extension_name}\" OR ((process == \"kernel\" OR process == \"sandboxd\") AND eventMessage CONTAINS \"${process_name}\")" \
  >"$work_dir/system.log" || fail "Could not read the system log."
# Nor is a log with nothing of the extension's in it: that would pass whatever
# the extension did.
grep -q -F "${extension_name}[" "$work_dir/system.log" ||
  fail "The system log holds nothing from ${extension_name}, so it proves nothing."
denials="$(grep -E "Sandbox: (${process_name}|${extension_name})\([0-9]+\) deny" "$work_dir/system.log" || true)"
for allowed in ${allowed_denials[@]+"${allowed_denials[@]}"}; do
  # Still shown, so that what was let through can be read in the job's log.
  printf '%s\n' "$denials" | grep -F "$allowed" | sed 's/^/Allowed: /' || true
  denials="$(printf '%s\n' "$denials" | grep -v -F "$allowed" || true)"
done
[ -z "$denials" ] || fail "The sandbox denied something:
${denials}"
echo "OK: no sandbox denial"
