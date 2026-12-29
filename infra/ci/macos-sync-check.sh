#!/usr/bin/env bash
# Prove that the real Mac app syncs with other devices (#1440): it founds an
# account, keeps working while the server is gone, catches up when it returns,
# joins again from nothing and signs out, with a second device without a screen
# looking on. It is then notified, and imports a Nirvana export through the real
# open dialog.
#
# The app is a release build, signed with the entitlements and Hardened Runtime
# of the app we ship (#1444), so what passes here passes in that one.
#
# The app is built once from app/integration_test/macos_sync_journey.dart and
# never rebuilt between runs: macOS asks for the login password when a
# differently signed app reads a Keychain item, and nobody answers on a runner.
# Each run is one opening of that app, ended with ⌘Q.
#
# It empties the app's own store and deletes Jeeves's Keychain items, so it runs
# in CI only.
#
# Usage: infra/ci/macos-sync-check.sh <app-path>
#   <app-path>  the release Jeeves.app built from the journey, relative to the
#               current directory
#
# Needs the server already started (infra/ci/sync-server.sh start), and flutter
# and uv on PATH.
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
  echo "This empties the real Jeeves store and Keychain items: it runs only where CI=true." >&2
  exit 2
fi

app_path="$1"
script_dir="$(cd "$(dirname "$0")" && pwd)"
app_dir="${script_dir}/../../app"
# shellcheck source=infra/ci/macos-app-lib.sh
source "${script_dir}/macos-app-lib.sh"

# jeevesMacOsOptions in app/lib/services/mac_keychain.dart.
keychain_service="loonyb.in.jeeves"
email="sync-check-$(date +%s)@example.com"
password="throwaway-password"
passphrase=""
launch_count=0

files_dir="$(mktemp -d "${HOME}/jeeves-import.XXXXXX")"
cleanup_import() {
  rm -rf "$files_dir"
  cleanup
}
trap cleanup_import EXIT

keychain_prompt_is_up() {
  pgrep -x SecurityAgent >/dev/null &&
    [ "$(system_events 'count windows of process "SecurityAgent"' 2>/dev/null || echo 0)" -gt 0 ]
}

# Opens the app for the run $1.
open_run() {
  end_any_earlier_app
  launch_count=$((launch_count + 1))
  open --stdout "$work_dir/output-${launch_count}.out" \
    --stderr "$work_dir/output-${launch_count}.err" \
    --env "CI=true" \
    --env "JEEVES_SYNC_RUN=$1" \
    --env "JEEVES_SYNC_EMAIL=${email}" \
    --env "JEEVES_SYNC_PASSWORD=${password}" \
    --env "JEEVES_SYNC_PASSPHRASE=${passphrase}" \
    "$app_path"
  wait_up_to 60 main_window_is_open ||
    fail "Run $1: no window titled Jeeves appeared within 60 seconds."
  bring_to_front
}

# Waits up to $2 seconds for the open app to write the line starting $1.
await_line() {
  local deadline=$((SECONDS + $2))
  local output="$work_dir/output-${launch_count}.out"
  until grep -q -F "$1" "$output"; do
    if keychain_prompt_is_up; then
      fail "macOS is asking for the login password to open a Keychain item."
    fi
    if grep -q -E 'SYNC-RUN-FAILED|EXCEPTION CAUGHT BY|Some tests failed' \
      "$work_dir"/output-"${launch_count}".*; then
      # What follows the first line is the reason.
      sleep 5
      fail "The run failed before writing '$1'."
    fi
    app_is_running || fail "The app ended before writing '$1'."
    [ "$SECONDS" -lt "$deadline" ] || fail "No '$1' within $2 seconds."
    sleep 2
  done
}

quit_app() {
  bring_to_front
  press 'keystroke "q" using command down'
  wait_up_to 15 app_has_quit || fail "⌘Q did not end the app within 15 seconds."
}

# The other device, which looks for what the app has made as far as $1.
second_device() {
  (
    cd "$app_dir"
    JEEVES_SYNC_SEEN="$1" \
      JEEVES_SYNC_EMAIL="$email" \
      JEEVES_SYNC_PASSWORD="$password" \
      JEEVES_SYNC_PASSPHRASE="$passphrase" \
      JEEVES_SYNC_MAC_NAME="$(scutil --get ComputerName)" \
      flutter test --tags live-server --run-skipped \
      test/live_server/second_device_test.dart \
      --plain-name 'sees what the Mac made'
  ) || fail "The second device did not see what the Mac made ($1)."
}

[ -d "$app_path" ] || fail "No app at ${app_path}."

# Before anything opens it, and before flutter runs again and rewrites the
# record of the build.
echo "CHECK: a release build for the server here, signed as the app we ship is"
refusal="$("${script_dir}/macos-sync-build-check.sh" \
  "${app_dir}/macos/Flutter/ephemeral/Flutter-Generated.xcconfig" 2>&1)" ||
  fail "$refusal"
# A debug build fails this: it may also accept connections and compile code.
codesign -d --entitlements - --xml "$app_path" >"$work_dir/entitlements.plist" 2>"$work_dir/codesign.err" ||
  fail "Could not read the entitlements of ${app_path}: $(cat "$work_dir/codesign.err")"
refusal="$("${script_dir}/macos-entitlements-check.sh" <"$work_dir/entitlements.plist" 2>&1)" ||
  fail "$refusal"
signature="$(codesign -dv "$app_path" 2>&1)" ||
  fail "Could not read the signature of ${app_path}: ${signature}"
printf '%s\n' "$signature" | grep -q -E 'flags=0x[0-9a-f]+\([a-z,-]*runtime' ||
  fail "${app_path} is not signed with Hardened Runtime: ${signature}"
echo "OK: release mode, the local server, the shipped entitlements, Hardened Runtime"

delete_keychain_items

echo "CHECK: found an account on the Mac"
open_run found
await_line "SYNC-RUN-PASSED found" 900
passphrase="$(sed -n 's/^SYNC-RUN-PASSPHRASE //p' "$work_dir/output-${launch_count}.out" | tail -1)"
[ -n "$passphrase" ] || fail "The run printed no recovery passphrase."
quit_app
echo "OK: created an account, founded it, and the indicator says synced"

echo "CHECK: the credentials are Jeeves's own items in the login Keychain"
keychain_holds -s "$keychain_service" ||
  fail "No Keychain item under ${keychain_service}."
if keychain_holds -s "flutter_secure_storage_service"; then
  fail "An item sits under the plugin's default name, which any app may share."
fi
echo "OK: items under ${keychain_service}, none under the plugin's default name"

echo "CHECK: a second device joins and sees what was made before there was an account"
second_device found
echo "OK: the Capture, the Outcome, the day's plan and the Mac's computer name arrived"

echo "CHECK: offline, the app stays signed in and keeps working"
"${script_dir}/sync-server.sh" stop
open_run offline
await_line "SYNC-RUN-PASSED offline" 600
quit_app
echo "OK: no passphrase asked; a Capture and a planned Outcome made offline"

echo "CHECK: after a relaunch the offline edits sync, and changes arrive live"
"${script_dir}/sync-server.sh" start
open_run online
await_line "SYNC-RUN-READY" 600
second_device offline
await_line "SYNC-RUN-PASSED online" 300
quit_app
echo "OK: the other device saw the offline edits, and its Capture appeared on the Mac"

echo "CHECK: an empty Mac joins with the passphrase, then signs out"
delete_keychain_items
open_run join
await_line "SYNC-RUN-PASSED join" 900
quit_app
expect_signed_out
echo "OK: everything came back on joining, and signing out removed the session"

echo "CHECK: macOS delivers a Daily Planning notification from the release build"
open_run notify
await_line "SYNC-RUN-PASSED notify" 300
quit_app
echo "OK: delivered"

echo "CHECK: the release build imports a Nirvana export through the open dialog"
cp "${app_dir}/test/fixtures/nirvana_small.json" "$files_dir"
delete_keychain_items
open_run import
await_line "SYNC-RUN-CHOOSE" 600
expect_soon 30 "the open dialog" sheet_is_open
bring_to_front
choose "${files_dir}/nirvana_small.json"
await_line "SYNC-RUN-PASSED import" 600
quit_app
echo "OK: the Inbox items and the Next tasks each appear once"

check_system_log

echo "CHECK: no Keychain error in any run"
expect_no_keychain_errors
echo "OK: no Keychain error"

# The checks that follow open the app signed out, and macOS would ask for the
# login password before a build signed differently could read an item.
delete_keychain_items
