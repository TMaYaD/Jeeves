#!/usr/bin/env bash
# Tests for the Keychain checks in macos-app-lib.sh, against a stub `security`
# and a stub `log`: a locked Keychain or a refusal in the system log cannot be
# staged on a runner.
#
# Usage: ./test-macos-keychain-check.sh
set -uo pipefail

TESTS_DIR=$(cd -- "$(dirname -- "$0")" && pwd)
LIB="${TESTS_DIR}/../macos-app-lib.sh"

WORK=$(mktemp -d) || { echo "could not create a work directory" >&2; exit 1; }
FAILURES=0

start_case() { printf '\n%s\n' "$1"; }
ok()  { printf '  ok   — %s\n' "$1"; }
bad() { printf '  FAIL — %s\n' "$1"; FAILURES=$((FAILURES + 1)); }

# What `security` exits with: STUB_TOKEN_STATUS for a lookup that names an
# account, STUB_SERVICE_STATUS for one that names only the service, and for each
# deletion the next line of STUB_DELETE_STATUSES.
# What `log show` prints: STUB_SYSTEM_LOG, after a line of the app's own.
mkdir -p "${WORK}/bin" || exit 1
cat > "${WORK}/bin/security" <<'STUB' || exit 1
#!/usr/bin/env bash
case "$1" in
  find-generic-password)
    case " $* " in
      *" -a "*) exit "${STUB_TOKEN_STATUS}" ;;
      *) exit "${STUB_SERVICE_STATUS}" ;;
    esac
    ;;
  delete-generic-password)
    status="$(head -n 1 "${STUB_DELETE_STATUSES}")"
    sed '1d' "${STUB_DELETE_STATUSES}" >"${STUB_DELETE_STATUSES}.rest"
    mv "${STUB_DELETE_STATUSES}.rest" "${STUB_DELETE_STATUSES}"
    # Running out means the check asked more often than the case allows for.
    exit "${status:-99}"
    ;;
esac
exit 99
STUB
cat > "${WORK}/bin/log" <<'STUB' || exit 1
#!/usr/bin/env bash
echo "2026-01-01 10:00:00.000000+0000 localhost Jeeves[42]: started"
printf '%s\n' "${STUB_SYSTEM_LOG:-}"
STUB
chmod +x "${WORK}/bin/security" "${WORK}/bin/log" || exit 1
export PATH="${WORK}/bin:${PATH}"
# A real `security` would delete real Keychain items.
[ "$(command -v security)" = "${WORK}/bin/security" ] || { echo "stub not in use" >&2; exit 1; }

# shellcheck source=infra/ci/macos-app-lib.sh
source "${LIB}"
# The library's own trap ends any running Jeeves, which these tests never start.
# shellcheck disable=SC2154  # work_dir is the library's.
trap 'rm -rf "${WORK}" "${work_dir}"' EXIT
# shellcheck disable=SC2034  # Read by the library.
keychain_service="loonyb.in.jeeves"

export STUB_TOKEN_STATUS=44 STUB_SERVICE_STATUS=0 STUB_SYSTEM_LOG=""
export STUB_DELETE_STATUSES="${WORK}/delete-statuses"
echo "quiet" >"${work_dir}/output-1.out"

OUT=""; RC=0
# `fail` exits, so each check runs in a shell of its own.
run() { OUT=$("$@" 2>&1); RC=$?; }

expect_pass() {
  if [ "${RC}" -eq 0 ]; then ok "$1"; else bad "$1: rc=${RC} '${OUT}'"; fi
}
expect_refusal() { # expect_refusal <text the message holds> <description>
  if [ "${RC}" -ne 0 ] && [[ "${OUT}" == *"::error::"*"$1"* ]]; then ok "$2"
  else bad "$2: expected a failure mentioning '$1', got rc=${RC} '${OUT}'"; fi
}

both_log_checks() { check_system_log && expect_no_keychain_errors; }

start_case "sign-out"
run expect_signed_out
expect_pass "items that are not found count as removed"
STUB_TOKEN_STATUS=0 run expect_signed_out
expect_refusal "left jwt_token" "a token still there fails"
STUB_TOKEN_STATUS=51 run expect_signed_out
expect_refusal "exit status 51" "a lookup that errors is not an absent item"
STUB_SERVICE_STATUS=44 run expect_signed_out
expect_refusal "no item at all" "a Keychain that lists nothing proves no removal"

start_case "cleanup"
printf '0\n0\n44\n' >"${STUB_DELETE_STATUSES}"
run delete_keychain_items
expect_pass "deletes until nothing is found"
printf '0\n36\n' >"${STUB_DELETE_STATUSES}"
run delete_keychain_items
expect_refusal "exit status 36" "a deletion that errors is not completion"

start_case "Keychain errors"
run both_log_checks
expect_pass "quiet logs pass"
for refusal in \
  "SecItemCopyMatching failed: -34018" \
  "OSStatus -25291" \
  "Error Domain=NSOSStatusErrorDomain Code=-25291" \
  "errSecMissingEntitlement" \
  "Unexpected security result code"; do
  STUB_SYSTEM_LOG="Jeeves[42]: ${refusal}" run both_log_checks
  expect_refusal "The Keychain refused" "in the system log only: ${refusal}"
done
echo "Unexpected security result code" >"${work_dir}/output-1.err"
run both_log_checks
expect_refusal "The Keychain refused" "in what the app wrote only"
rm "${work_dir}/output-1.err"
STUB_SYSTEM_LOG="Jeeves[42]: activity 1B2C-34018, region 0x1-252910" run both_log_checks
expect_pass "the same digits inside an identifier are not an error"

if [ "${FAILURES}" -ne 0 ]; then
  printf '\n%d check(s) failed\n' "${FAILURES}"
  exit 1
fi
printf '\nall checks passed\n'
