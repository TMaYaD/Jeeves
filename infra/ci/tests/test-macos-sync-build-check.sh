#!/usr/bin/env bash
# Tests for macos-sync-build-check.sh.
#
# Each case writes the record a Mac build leaves of its options, in the form
# `flutter build macos` gives Flutter-Generated.xcconfig, and reads the real
# script's exit status.
#
# The case worth protecting is the build with no server named: a release build
# then talks to the live server.
#
# Usage: ./test-macos-sync-build-check.sh
set -uo pipefail

TESTS_DIR=$(cd -- "$(dirname -- "$0")" && pwd)
SCRIPT="${TESTS_DIR}/../macos-sync-build-check.sh"

FAILURES=0
work_dir="$(mktemp -d)"
trap 'rm -rf "$work_dir"' EXIT

ok()  { printf '  ok   — %s\n' "$1"; }
bad() { printf '  FAIL — %s\n' "$1"; FAILURES=$((FAILURES + 1)); }

# The comma-separated base64 Flutter writes for the defines given.
defines() {
  local encoded="" define
  for define in "$@"; do
    encoded="${encoded}${encoded:+,}$(printf '%s' "$define" | base64 | tr -d '\n')"
  done
  printf '%s' "$encoded"
}

# Writes a record naming the target $1 and the defines that follow.
record() {
  local target="$1"
  shift
  printf '%s\n' \
    '// This is a generated file; do not edit or check into version control.' \
    "FLUTTER_TARGET=${target}" \
    'FLUTTER_BUILD_DIR=build' \
    "DART_DEFINES=$(defines "$@")" \
    'TREE_SHAKE_ICONS=true' >"$work_dir/Flutter-Generated.xcconfig"
}

# Runs the script over the record and expects exit status $1.
expect() {
  local wanted="$1" name="$2" output status
  output="$("$SCRIPT" "$work_dir/Flutter-Generated.xcconfig" 2>&1)"
  status=$?
  if [ "$status" -eq "$wanted" ]; then
    ok "$name"
  else
    bad "$name: exit ${status}, expected ${wanted}: ${output}"
  fi
}

journey='integration_test/macos_sync_journey.dart'
local_server='JEEVES_API_URL=http://localhost:8000'
disposable='JEEVES_DISPOSABLE_STORE=true'

record "$journey" "$disposable" "$local_server"
expect 0 'the journey built against the local server passes'
record "/Users/runner/work/app/${journey}" "$local_server"
expect 0 'a target named by its full path passes'
record "$journey" "$disposable"
expect 1 'no server named fails: a release build would use the live one'
record "$journey" 'JEEVES_API_URL=https://jeeves.loonyb.in'
expect 1 'the live server fails'
record "$journey" 'JEEVES_API_URL=http://localhost:8000.example.com'
expect 1 'a server that only starts like the local one fails'
record "$journey" "$local_server" 'JEEVES_API_URL=https://jeeves.loonyb.in'
expect 1 'a second server beside the local one fails'
record 'lib/main.dart' "$local_server"
expect 1 'a record left by another build fails'
printf 'FLUTTER_TARGET=%s\n' "$journey" >"$work_dir/Flutter-Generated.xcconfig"
expect 1 'no defines at all fails'
rm "$work_dir/Flutter-Generated.xcconfig"
expect 1 'no record of a build fails'

echo
if [ "$FAILURES" -eq 0 ]; then
  echo "All checks passed."
  exit 0
fi
echo "${FAILURES} check(s) failed."
exit 1
