#!/usr/bin/env bash
# Check that the built Mac app starts, shows its version and quits.
#
# It neither types into the app nor depends on what is in its store, so it works
# on a machine where Jeeves has never been opened, which the fuller
# macos-app-check.sh does not.
#
# It opens an app that uses the real Jeeves store and drives it with synthetic
# input, so it runs in CI only.
#
# Usage: infra/ci/macos-start-check.sh <app-path> <version> <build-number>
#
# Exit status: 0 when every check passed, 1 when one failed, 2 when called
# wrongly or outside CI.
#
# Written for the bash 3.2 that macOS ships.
set -euo pipefail

if [ "$#" -ne 3 ]; then
  echo "usage: $0 <app-path> <version> <build-number>" >&2
  exit 2
fi
if [ "${CI:-}" != "true" ]; then
  echo "This drives the real app over the real Jeeves store: it runs only where CI=true." >&2
  exit 2
fi

app_path="$1"
version="$2"
build_number="$3"
# shellcheck source=infra/ci/macos-app-lib.sh
. "$(dirname "$0")/macos-app-lib.sh"

[ -d "$app_path" ] || fail "No app at ${app_path}."
end_any_earlier_app

echo "CHECK: the app opens a window titled Jeeves"
open_app
echo "OK: window titled Jeeves"

echo "CHECK: About Jeeves shows ${version} (${build_number})"
click_menu "Jeeves" "About Jeeves"
wait_up_to 10 has_a_second_window || fail "About Jeeves opened no window."
about_text="$(system_events "tell process \"${process_name}\" to get value of every static text of (every window whose name is not \"${process_name}\")")" ||
  fail_with_windows "Could not read the About window."
[[ "$about_text" == *"$version"* && "$about_text" == *"(${build_number})"* ]] ||
  fail_with_windows "The About window does not show ${version} (${build_number}), it says: ${about_text}"
close_other_windows
echo "OK: About Jeeves shows ${version} (${build_number})"

echo "CHECK: Quit Jeeves"
click_menu "Jeeves" "Quit Jeeves"
wait_up_to 10 app_has_quit || fail "Quit Jeeves did not end the app within 10 seconds."
echo "OK: the app quit"

check_system_log
