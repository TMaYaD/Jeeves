#!/usr/bin/env bash
# Tests for macos-entitlements-check.sh.
#
# Each case feeds the real script an entitlements property list, in the XML
# form `codesign -d --entitlements - --xml` writes, and reads its exit status.
#
# The case worth protecting is the one a text search passes: an entitlement that
# is named but switched off. An app signed that way is not sandboxed, and
# everything the Mac check concludes from the sandbox would be worth nothing.
#
# Usage: ./test-macos-entitlements-check.sh
set -uo pipefail

TESTS_DIR=$(cd -- "$(dirname -- "$0")" && pwd)
SCRIPT="${TESTS_DIR}/../macos-entitlements-check.sh"

FAILURES=0

ok()  { printf '  ok   — %s\n' "$1"; }
bad() { printf '  FAIL — %s\n' "$1"; FAILURES=$((FAILURES + 1)); }

# A property list whose top-level dictionary holds $1.
plist() {
  printf '%s\n' \
    '<?xml version="1.0" encoding="UTF-8"?>' \
    '<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "https://www.apple.com/DTDs/PropertyList-1.0.dtd">' \
    "<plist version=\"1.0\"><dict>$1</dict></plist>"
}

entitlement() { printf '<key>%s</key><%s/>' "$1" "$2"; }

sandbox='com.apple.security.app-sandbox'
client='com.apple.security.network.client'
files='com.apple.security.files.user-selected.read-write'

# Runs the script over $2 and expects exit status $1. The input ends in a NUL,
# as what codesign writes does; a shell variable cannot hold one.
expect() {
  local wanted="$1" input="$2" name="$3" output status
  output="$(printf '%s\0' "$input" | "$SCRIPT" 2>&1)"
  status=$?
  if [ "$status" -eq "$wanted" ]; then
    ok "$name"
  else
    bad "$name: exit ${status}, expected ${wanted}: ${output}"
  fi
}

# What a good build carries. Every case that must fail for one reason holds the
# rest of it, so it cannot fail for another.
sandboxed="$(entitlement "$sandbox" true)"
connects="$(entitlement "$client" true)"
picks_files="$(entitlement "$files" true)"
good="${sandboxed}${connects}${picks_files}"

expect 0 "$(plist "$good")" \
  'a sandboxed app that may connect out and use the files the user picks passes'
expect 1 "$(plist "$(entitlement "$sandbox" false)${connects}${picks_files}")" \
  'a sandbox entitlement that is switched off fails'
expect 1 "$(plist "${connects}${picks_files}")" \
  'no sandbox entitlement fails'
expect 1 "$(plist "<key>${sandbox}</key><string>true</string>${connects}${picks_files}")" \
  'a sandbox entitlement that is not a Boolean fails'
expect 1 "$(plist "${sandboxed}${picks_files}")" \
  'no network client entitlement fails: the app could not reach the server'
expect 1 "$(plist "${sandboxed}${picks_files}$(entitlement "$client" false)")" \
  'a network client entitlement that is switched off fails'
expect 1 "$(plist "${sandboxed}${connects}")" \
  'an app that may not open or save the files the user picks fails'
expect 1 "$(plist "${sandboxed}${connects}$(entitlement "$files" false)")" \
  'a file entitlement that is switched off fails'
expect 1 "$(plist "${good}$(entitlement com.apple.security.network.server true)")" \
  'an app that may accept incoming connections fails'
expect 1 "$(plist "${good}<key>keychain-access-groups</key><array/>")" \
  'a Keychain access group fails'
expect 1 "$(plist "${good}$(entitlement com.apple.security.files.downloads.read-write true)")" \
  'a further file permission fails'
expect 1 "$(plist "${good}$(entitlement com.apple.security.device.camera false)")" \
  'an extra entitlement fails even switched off'
expect 1 '' \
  'no entitlements at all fails'
expect 1 "Executable=/x/Jeeves.app ${sandbox}" \
  'text that is not a property list fails'

echo
if [ "$FAILURES" -eq 0 ]; then
  echo "All checks passed."
  exit 0
fi
echo "${FAILURES} check(s) failed."
exit 1
