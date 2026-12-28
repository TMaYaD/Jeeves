#!/usr/bin/env bash
# Tests for macos-sandbox-denials.sh.
#
# Each case feeds the real script system log lines, in the form `log show
# --style syslog` writes, and reads its exit status.
#
# The case worth protecting is the near match: an allowed denial must not let
# through another one that merely starts with the same words.
#
# Usage: ./test-macos-sandbox-denials.sh
set -uo pipefail

TESTS_DIR=$(cd -- "$(dirname -- "$0")" && pwd)
SCRIPT="${TESTS_DIR}/../macos-sandbox-denials.sh"

FAILURES=0

ok()  { printf '  ok   — %s\n' "$1"; }
bad() { printf '  FAIL — %s\n' "$1"; FAILURES=$((FAILURES + 1)); }

# A log line in which the sandbox denies process $1 the operation and target $2.
denial() {
  printf '%s %s\n' \
    '2026-12-26 03:28:06.694250+0000  localhost kernel[0]: (Sandbox) [com.apple.sandbox.reporting:violation]' \
    "Sandbox: $1(24687) deny(1) $2"
}

# Runs the script over $2 and expects exit status $1.
expect() {
  local wanted="$1" input="$2" name="$3" output status
  output="$(printf '%s\n' "$input" | "$SCRIPT" 2>&1)"
  status=$?
  if [ "$status" -eq "$wanted" ]; then
    ok "$name"
  else
    bad "$name: exit ${status}, expected ${wanted}: ${output}"
  fi
}

probe='iokit-open-user-client AppleNVMeEANUC'

expect 0 '' 'an empty log passes'
expect 0 'Jeeves[1]: started' 'a log with no denial passes'
expect 0 "$(denial Jeeves "$probe")" 'the allowed denial passes'
expect 0 "$(denial JeevesShare "$probe")" 'the allowed denial of the extension passes'
expect 1 "$(denial Jeeves "${probe}Extra")" \
  'a longer target that starts like the allowed one fails'
expect 1 "$(denial Jeeves "${probe} extra")" \
  'the allowed words followed by more fail'
expect 1 "$(denial Jeeves "file-read-data /tmp/${probe}")" \
  'another operation that only mentions the allowed words fails'
expect 1 "$(denial JeevesShare 'network-outbound /private/var/run/mDNSResponder')" \
  'any other denial fails'
expect 1 "$(denial Jeeves "$probe"; denial Jeeves "${probe}Extra")" \
  'the allowed denial does not excuse one beside it'
expect 1 "Sandbox: Jeeves(1) deny file-read-data /etc/hosts" \
  'a denial written another way fails'

if [ "$FAILURES" -ne 0 ]; then
  echo "${FAILURES} test(s) failed"
  exit 1
fi
echo "all tests passed"
