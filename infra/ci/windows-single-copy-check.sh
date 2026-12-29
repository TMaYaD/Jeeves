#!/usr/bin/env bash
# Check that starting Jeeves twice leaves one copy running (#1473): the second
# start ends by itself and the first stays. Two copies would share the file that
# holds the session and the Device keys.
#
# Run from Git Bash on the Windows runner, straight after a step that built the
# app from lib/main.dart: an on-device test leaves its own entrypoint in the
# same place.
#
# It opens an app that uses the real Jeeves store, so it runs in CI only.
#
# Usage: infra/ci/windows-single-copy-check.sh
#
# Exit status: 0 when the check passed, 1 when it failed, 2 when run outside CI.
set -euo pipefail

if [ "${CI:-}" != "true" ]; then
  echo "This opens the real app over the real Jeeves store: it runs only where CI=true." >&2
  exit 2
fi

app="$(cd "$(dirname "$0")/../.." && pwd)/app/build/windows/x64/runner/Debug/jeeves.exe"
first=""
second=""

fail() {
  echo "::error::$1"
  exit 1
}

running() { kill -0 "$1" 2>/dev/null; }

clean_up() {
  local pid
  for pid in $first $second; do
    if running "$pid"; then
      taskkill //F //PID "$(cat "/proc/${pid}/winpid")" >/dev/null || true
    fi
  done
}
trap clean_up EXIT

jeeves_is_up() {
  tasklist //FI "IMAGENAME eq jeeves.exe" //FI "WINDOWTITLE eq Jeeves" //NH |
    grep -q -i 'jeeves.exe'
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

ended() { ! running "$1"; }

[ -f "$app" ] || fail "No app at ${app}."
if tasklist //FI "IMAGENAME eq jeeves.exe" //NH | grep -q -i 'jeeves.exe'; then
  fail "Jeeves is already running."
fi

"$app" &
first=$!
wait_up_to 60 jeeves_is_up || fail "No window titled Jeeves appeared within 60 seconds."

"$app" &
second=$!
wait_up_to 15 ended "$second" || fail "The second copy was still running after 15 seconds."
wait "$second" || fail "The second copy ended with status $?."
running "$first" || fail "The first copy ended when the second was started."

# Without /F the window is asked to close, as a user does.
taskkill //PID "$(cat "/proc/${first}/winpid")" >/dev/null ||
  fail "The first copy would not take a close request."
wait_up_to 15 ended "$first" || fail "Jeeves was still running 15 seconds after it was asked to close."

echo "A second start ends by itself, and the first copy stays."
