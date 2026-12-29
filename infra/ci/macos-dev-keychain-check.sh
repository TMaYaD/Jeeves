#!/usr/bin/env bash
# Check that a development build keeps its credentials apart from the release
# app's in the login Keychain, which every app shares (#1596).
#
# It puts made-up credentials where the release app keeps its own, runs
# integration_test/macos_keychain_test.dart, which expects no session at the
# start and then saves, replaces and clears one, and finds the made-up ones
# unchanged.
#
# It writes to the login Keychain under the release app's name, so it runs in CI
# only.
#
# Usage: infra/ci/macos-dev-keychain-check.sh
#
# Needs flutter on PATH.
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
  echo "This writes to the release app's Keychain items: it runs only where CI=true." >&2
  exit 2
fi

repository="$(cd "$(dirname "$0")/../.." && pwd)"
# shellcheck source=infra/ci/macos-app-lib.sh
. "${repository}/infra/ci/macos-app-lib.sh"
# The test is a debug build, which is the development app.
process_name="Jeeves dev"

# The release app's Keychain service name, and the accounts of its session.
release_service="loonyb.in.jeeves"
release_accounts=(jwt_token refresh_token)
stand_in_prefix="stand-in-for-the-release-"
added_accounts=()

# The release app must never meet an item that `security` made: macOS would ask
# for the login password before letting it read one.
delete_stand_ins() {
  local account
  for account in ${added_accounts[@]+"${added_accounts[@]}"}; do
    security delete-generic-password -s "$release_service" -a "$account" >/dev/null 2>&1 ||
      echo "::warning::Could not delete the stand-in ${account}."
  done
  added_accounts=()
}

cleanup_stand_ins() {
  delete_stand_ins
  cleanup
}
trap cleanup_stand_ins EXIT

echo "CHECK: made-up release credentials are in place"
for account in "${release_accounts[@]}"; do
  security add-generic-password -s "$release_service" -a "$account" \
    -w "${stand_in_prefix}${account}" ||
    fail "Could not save the stand-in ${account}."
  added_accounts+=("$account")
done
echo "OK: saved under ${release_service}"

echo "CHECK: the development app starts signed out, then saves and clears a session of its own"
(
  cd "${repository}/app"
  flutter test integration_test/macos_keychain_test.dart -d macos \
    --dart-define=JEEVES_DISPOSABLE_STORE=true
) || fail "The Keychain test failed."
echo "OK: the test passed"

echo "CHECK: the release credentials are unchanged"
for account in "${release_accounts[@]}"; do
  found="$(security find-generic-password -s "$release_service" -a "$account" -w)" ||
    fail "${account} is gone from ${release_service}."
  [ "$found" = "${stand_in_prefix}${account}" ] ||
    fail "${account} under ${release_service} was overwritten."
done
echo "OK: both as they were"
