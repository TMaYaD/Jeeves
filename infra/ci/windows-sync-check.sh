#!/usr/bin/env bash
# Prove that the real Windows app syncs with other devices (#1473): it founds an
# account, keeps working while the server is gone, catches up when it returns,
# joins again from nothing and signs out, with a second device without a screen
# looking on. No session token, Device key or recovery passphrase may be
# readable in AppData.
#
# The app is built once from app/integration_test/windows_sync_journey.dart,
# whose runs are in sync_journey.dart. Each run is one opening of that app, ended
# by asking its window to close. A release build has no console to read, so the
# app writes its lines to the file named by JEEVES_SYNC_OUTPUT.
#
# It empties the app's own store and credentials, so it runs in CI only. The
# recovery passphrase it prints on a failure belongs to a throwaway account on
# the runner's own server.
#
# Usage, from Git Bash: infra/ci/windows-sync-check.sh <exe>
#   <exe>  the release jeeves.exe built from the journey, relative to the
#          current directory
#
# Needs the server already started (infra/ci/sync-server.sh start), and flutter
# and uv on PATH.
#
# Exit status: 0 when every check passed, 1 when one failed, 2 when called
# wrongly or outside CI.
set -euo pipefail

if [ "$#" -ne 1 ]; then
  echo "usage: $0 <exe>" >&2
  exit 2
fi
if [ "${CI:-}" != "true" ]; then
  echo "This empties the real Jeeves store and credentials: it runs only where CI=true." >&2
  exit 2
fi

exe="$1"
script_dir="$(cd "$(dirname "$0")" && pwd)"
app_dir="${script_dir}/../../app"
work_dir="$(mktemp -d)"

email="sync-check-$(date +%s)@example.com"
password="throwaway-password"
passphrase=""
computer_name="$(hostname | tr -d '\r')"
launch_count=0
app_pid=""
run_output=""

running() { kill -0 "$1" 2>/dev/null; }
ended() { ! running "$1"; }

clean_up() {
  if [ -n "$app_pid" ] && running "$app_pid"; then
    taskkill //F //T //PID "$(cat "/proc/${app_pid}/winpid")" >/dev/null || true
  fi
  rm -rf "$work_dir"
}
trap clean_up EXIT

fail() {
  echo "::error::$1"
  local output
  for output in "$work_dir"/run-"${launch_count}".*; do
    if [ -f "$output" ]; then
      echo "--- ${output##*/} ---"
      cat "$output"
    fi
  done
  exit 1
}

# Waits up to $1 seconds for the rest of the arguments to succeed.
wait_up_to() {
  local deadline=$((SECONDS + $1))
  shift
  until "$@"; do
    [ "$SECONDS" -lt "$deadline" ] || return 1
    sleep 1
  done
}

# Opens the app for the run $1.
open_run() {
  launch_count=$((launch_count + 1))
  run_output="${work_dir}/run-${launch_count}.out"
  : >"$run_output"
  JEEVES_SYNC_RUN="$1" \
    JEEVES_SYNC_OUTPUT="$(cygpath -w "$run_output")" \
    JEEVES_SYNC_EMAIL="$email" \
    JEEVES_SYNC_PASSWORD="$password" \
    JEEVES_SYNC_PASSPHRASE="$passphrase" \
    "$exe" >"${work_dir}/run-${launch_count}.console" 2>&1 </dev/null &
  app_pid=$!
}

# Waits up to $2 seconds for the open app to write the line starting $1.
await_line() {
  local deadline=$((SECONDS + $2))
  until grep -q -F "$1" "$run_output"; do
    if grep -q -E 'SYNC-RUN-FAILED|EXCEPTION CAUGHT BY|Some tests failed' \
      "$work_dir"/run-"${launch_count}".*; then
      # What follows the first line is the reason.
      sleep 5
      fail "The run failed before writing '$1'."
    fi
    running "$app_pid" || fail "The app ended before writing '$1'."
    [ "$SECONDS" -lt "$deadline" ] || fail "No '$1' within $2 seconds."
    sleep 2
  done
}

# Without /F the window is asked to close, as a user does. The next run may start
# only once this copy has ended: until then a new one exits at once.
close_app() {
  taskkill //PID "$(cat "/proc/${app_pid}/winpid")" >/dev/null ||
    fail "The app would not take a close request."
  wait_up_to 30 ended "$app_pid" || fail "Jeeves was still running 30 seconds after it was asked to close."
  app_pid=""
}

# The other device, which looks for what the app has made as far as $1.
second_device() {
  (
    cd "$app_dir"
    JEEVES_SYNC_SEEN="$1" \
      JEEVES_SYNC_EMAIL="$email" \
      JEEVES_SYNC_PASSWORD="$password" \
      JEEVES_SYNC_PASSPHRASE="$passphrase" \
      JEEVES_SYNC_DEVICE_NAME="$computer_name" \
      flutter test --tags live-server --run-skipped \
      test/live_server/second_device_test.dart \
      --plain-name 'sees what the app made'
  ) || fail "The second device did not see what the app made ($1)."
}

# Fails if $2, called $1 in the message, is readable in any file under the rest.
expect_unreadable() {
  local what="$1" secret="$2" matches status=0
  shift 2
  matches="$(grep -r -a -l -F -e "$secret" -- "$@")" || status=$?
  case "$status" in
    0) fail "${what} is readable in: ${matches}" ;;
    1) ;;
    *) fail "Could not search for ${what}." ;;
  esac
}

[ -f "$exe" ] || fail "No app at ${exe}."

echo "CHECK: found an account on the PC"
open_run found
await_line "SYNC-RUN-PASSED found" 900
passphrase="$(sed -n 's/^SYNC-RUN-PASSPHRASE //p' "$run_output" | tail -1 | tr -d '\r')"
[ -n "$passphrase" ] || fail "The run printed no recovery passphrase."
close_app
echo "OK: created an account, founded it, and the indicator says synced"

echo "CHECK: a second device joins and sees what was made before there was an account"
second_device found
echo "OK: the Capture, the Outcome, the day's plan and the computer name arrived"

echo "CHECK: the credentials are not readable in AppData"
app_data="$(cygpath -u "$APPDATA")/loonyb.in"
local_app_data="$(cygpath -u "$LOCALAPPDATA")/loonyb.in"
searched=("$app_data")
if [ -d "$local_app_data" ]; then
  searched+=("$local_app_data")
fi
[ -f "${app_data}/Jeeves/flutter_secure_storage.dat" ] ||
  fail "No credential file in ${app_data}/Jeeves."
# How every JWT starts.
expect_unreadable "A session token" 'eyJhbGciOi' "${searched[@]}"
expect_unreadable "A Device key" 'sign_seed' "${searched[@]}"
expect_unreadable "The recovery passphrase" "$passphrase" "${searched[@]}"
echo "OK: no token, Device key or passphrase in the clear"

echo "CHECK: offline, the app stays signed in and keeps working"
"${script_dir}/sync-server.sh" stop
open_run offline
await_line "SYNC-RUN-PASSED offline" 600
close_app
echo "OK: no passphrase asked; a Capture and a planned Outcome made offline"

echo "CHECK: after a relaunch the offline edits sync, and changes arrive live"
"${script_dir}/sync-server.sh" start
open_run online
await_line "SYNC-RUN-READY" 600
second_device offline
await_line "SYNC-RUN-PASSED online" 300
close_app
echo "OK: the other device saw the offline edits, and its Capture appeared on the PC"

echo "CHECK: an empty PC joins with the passphrase, then signs out"
open_run join
await_line "SYNC-RUN-PASSED join" 900
close_app
echo "OK: everything came back on joining, and signing out worked"
