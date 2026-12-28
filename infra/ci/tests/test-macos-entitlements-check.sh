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
shared='com.apple.security.temporary-exception.files.home-relative-path.read-write'
shared_path='/Library/Application Support/loonyb.in.jeeves.shared/'
libraries='com.apple.security.cs.disable-library-validation'

# The temporary exception for home-relative paths, holding the paths given.
exception() {
  printf '<key>%s</key><array>' "$shared"
  [ "$#" -eq 0 ] || printf '<string>%s</string>' "$@"
  printf '</array>'
}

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
reads_shares="$(exception "$shared_path")"
loads_libraries="$(entitlement "$libraries" true)"
good="${sandboxed}${connects}${picks_files}${reads_shares}${loads_libraries}"

expect 0 "$(plist "$good")" \
  'a sandboxed app that may connect out, use picked files, reach the shared folder and load its frameworks passes'
expect 1 "$(plist "$(entitlement "$sandbox" false)${connects}${picks_files}${reads_shares}${loads_libraries}")" \
  'a sandbox entitlement that is switched off fails'
expect 1 "$(plist "${connects}${picks_files}${reads_shares}${loads_libraries}")" \
  'no sandbox entitlement fails'
expect 1 "$(plist "<key>${sandbox}</key><string>true</string>${connects}${picks_files}${reads_shares}${loads_libraries}")" \
  'a sandbox entitlement that is not a Boolean fails'
expect 1 "$(plist "${sandboxed}${picks_files}${reads_shares}${loads_libraries}")" \
  'no network client entitlement fails: the app could not reach the server'
expect 1 "$(plist "${sandboxed}${picks_files}$(entitlement "$client" false)${reads_shares}${loads_libraries}")" \
  'a network client entitlement that is switched off fails'
expect 1 "$(plist "${sandboxed}${connects}${reads_shares}${loads_libraries}")" \
  'an app that may not open or save the files the user picks fails'
expect 1 "$(plist "${sandboxed}${connects}$(entitlement "$files" false)${reads_shares}${loads_libraries}")" \
  'a file entitlement that is switched off fails'
expect 1 "$(plist "${good}$(entitlement com.apple.security.network.server true)")" \
  'an app that may accept incoming connections fails'
expect 1 "$(plist "${good}<key>keychain-access-groups</key><array/>")" \
  'a Keychain access group fails'
expect 1 "$(plist "${good}$(entitlement com.apple.security.files.downloads.read-write true)")" \
  'a further file permission fails'
expect 1 "$(plist "${good}$(entitlement com.apple.security.device.camera false)")" \
  'an extra entitlement fails even switched off'
expect 1 "$(plist "${sandboxed}${connects}${picks_files}${loads_libraries}")" \
  'an app that may not reach the folder the Share extension writes to fails'
expect 1 "$(plist "${sandboxed}${connects}${picks_files}$(exception)${loads_libraries}")" \
  'a shared folder exception with no path fails'
expect 1 "$(plist "${sandboxed}${connects}${picks_files}$(exception '/Library/Application Support/')${loads_libraries}")" \
  'a shared folder exception for another path fails'
expect 1 "$(plist "${sandboxed}${connects}${picks_files}$(exception "$shared_path" '/Documents/')${loads_libraries}")" \
  'a second path beside the shared folder fails'
expect 1 "$(plist "${sandboxed}${connects}${picks_files}$(entitlement "$shared" true)${loads_libraries}")" \
  'a shared folder exception that is not a list of paths fails'
expect 1 "$(plist "${sandboxed}${connects}${picks_files}${reads_shares}")" \
  'an app that may not load its own frameworks fails: it would not start'
expect 1 "$(plist "${sandboxed}${connects}${picks_files}${reads_shares}$(entitlement "$libraries" false)")" \
  'a library validation exception that is switched off fails'
expect 1 "$(plist "${good}$(entitlement com.apple.security.get-task-allow true)")" \
  'an app that other programs may debug fails: Apple would not notarise it'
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
