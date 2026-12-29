#!/usr/bin/env bash
# Check import and export through the real macOS open and save dialogs (#1442).
#
# Flutter's test can tap Jeeves's buttons but not a system dialog, and
# AppleScript can drive the dialog but not the buttons. So this runs
# integration_test/macos_file_dialogs_test.dart in the background and answers
# each of its six dialogs as it appears. The test prints a line when it has
# opened a dialog and when the dialog has answered; this waits for those lines,
# so it cannot mistake one dialog for the next.
#
# The files it opens and saves are in a new folder in $HOME, outside the app's
# container, so only the user's choice in the dialog gets the sandbox to them.
#
# It writes to the real Jeeves store and drives the app with synthetic input, so
# it runs in CI only.
#
# Usage: infra/ci/macos-file-dialogs-check.sh
#
# Exit status: 0 when every check passed, 1 when one failed, 2 when called
# wrongly or outside CI.
#
# Written for the bash 3.2 that macOS ships.
set -euo pipefail

if [ "$#" -ne 0 ]; then
  echo "usage: $0" >&2
  exit 2
fi
if [ "${CI:-}" != "true" ]; then
  echo "This drives the real app over the real Jeeves store: it runs only where CI=true." >&2
  exit 2
fi

repository="$(cd "$(dirname "$0")/../.." && pwd)"
# shellcheck source=infra/ci/macos-app-lib.sh
. "${repository}/infra/ci/macos-app-lib.sh"
# The test is a debug build, which is the development app.
process_name="Jeeves dev"

files_dir="$(mktemp -d "${HOME}/jeeves-dialogs.XXXXXX")"
test_output="${work_dir}/output-test.out"
test_pid=""

cleanup_dialogs() {
  if [ -n "$test_pid" ]; then
    kill "$test_pid" 2>/dev/null || true
  fi
  rm -rf "$files_dir"
  cleanup
}
trap cleanup_dialogs EXIT

cp "${repository}/app/test/fixtures/nirvana_small.json" \
  "${repository}/app/test/fixtures/nirvana_small.csv" "$files_dir"

test_has_ended() { ! kill -0 "$test_pid" 2>/dev/null; }
test_has_said() { grep -q -F "JEEVES-DIALOG $1" "$test_output"; }

# In place of the library's: stops at once if the test has ended.
expect_soon() {
  local seconds="$1" what="$2"
  local deadline=$((SECONDS + seconds))
  shift 2
  until "$@"; do
    if test_has_ended; then
      fail_with_windows "The test ended while this waited for ${what}."
    fi
    if [ "$SECONDS" -ge "$deadline" ]; then
      fail_with_windows "Waited ${seconds} seconds for ${what}."
    fi
    sleep 1
  done
}

cancel() { press 'key code 53'; }

# Answers dialog $1, which the test has $2 seconds to open, with the command
# that follows.
answer_dialog() {
  local dialog="$1" seconds="$2"
  shift 2
  echo "CHECK: dialog ${dialog}"
  expect_soon "$seconds" "the test to open dialog ${dialog}" \
    test_has_said "${dialog} opened"
  expect_soon 30 "dialog ${dialog} to appear" sheet_is_open
  bring_to_front
  "$@"
  expect_soon 60 "dialog ${dialog} to answer" \
    test_has_said "${dialog} returned"
}

: >"$test_output"
(
  cd "${repository}/app"
  exec flutter test integration_test/macos_file_dialogs_test.dart -d macos \
    --reporter expanded --dart-define=JEEVES_DISPOSABLE_STORE=true
) >"$test_output" 2>&1 &
test_pid=$!

# The first wait includes building the app.
answer_dialog 1 600 cancel
echo "OK: dialog 1, the open dialog cancelled"
answer_dialog 2 60 choose "${files_dir}/nirvana_small.json"
echo "OK: dialog 2, a JSON export opened"
answer_dialog 3 60 choose "${files_dir}/nirvana_small.csv"
echo "OK: dialog 3, a CSV export opened"
answer_dialog 4 60 cancel
echo "OK: dialog 4, the save dialog cancelled"

answer_dialog 5 60 choose "$files_dir"
exports=("$files_dir"/jeeves-export-*.json)
if [ "${#exports[@]}" -ne 1 ] || [ ! -f "${exports[0]}" ]; then
  fail "The chosen folder does not hold exactly one export: $(ls "$files_dir")"
fi
grep -q -F '"jeeves_export"' "${exports[0]}" ||
  fail "The saved file is not a Jeeves export: ${exports[0]}"
echo "OK: dialog 5, the export saved where it was chosen"

answer_dialog 6 60 choose "${exports[0]}"
echo "OK: dialog 6, the saved export opened"

echo "CHECK: the app did with each answer what it should"
if ! wait "$test_pid"; then
  test_pid=""
  fail "The test failed."
fi
test_pid=""
cat "$test_output"
echo "OK: imported, exported and cancelled as expected"

check_system_log
