#!/usr/bin/env bash
# Check that the built Mac app's Share extension takes a share and queues it in
# the shared folder, while Jeeves is not running (#1458).
#
# The share goes through the real macOS Share service, from a small helper app
# (infra/ci/share-to-jeeves.swift). It switches the extension on and empties the
# shared folder, so it runs in CI only.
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
  echo "This switches on the extension and empties the shared folder: it runs only where CI=true." >&2
  exit 2
fi

script_dir="$(cd "$(dirname "$0")" && pwd)"
process_name="Jeeves"
extension_name="JeevesShare"
extension_id="loonyb.in.jeeves.share"
shared_folder="${HOME}/Library/Application Support/loonyb.in.jeeves.shared"
shared_entitlement="/Library/Application Support/loonyb.in.jeeves.shared/"
lsregister="/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister"

work_dir="$(mktemp -d)"
log_start="$(date '+%Y-%m-%d %H:%M:%S')"

fail() {
  echo "::error::$1"
  echo "--- the extensions macOS knows for ${extension_id} ---"
  pluginkit -m -A -D -v -i "$extension_id" 2>&1 || true
  echo "--- the shared folder ---"
  ls -lR "$shared_folder" 2>&1 || true
  echo "--- the system log about ${process_name} ---"
  log show --start "$log_start" --style syslog --info \
    --predicate "process == \"${extension_name}\" OR eventMessage CONTAINS \"${extension_name}\" OR eventMessage CONTAINS \"${extension_id}\" OR eventMessage CONTAINS \"loonyb.in.jeeves.shared\"" \
    2>/dev/null | tail -200 || true
  exit 1
}

cleanup() {
  pkill -x share-to-jeeves 2>/dev/null || true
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
