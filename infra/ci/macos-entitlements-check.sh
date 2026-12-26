#!/usr/bin/env bash
# Check the entitlements the release Mac app was signed with against an exact
# list: the App Sandbox, outgoing network connections, and the files the user
# picks may be opened and saved, all on, and nothing else (#1439, #1440, #1442).
# Anything added later, such as a Keychain permission, fails until it is added
# here on purpose.
#
# It reads the values, not only the names: an app can carry the sandbox
# entitlement set to false.
#
# Usage: codesign -d --entitlements - --xml <app-path> | infra/ci/macos-entitlements-check.sh
#
# Exit status: 0 when the entitlements are exactly the list, 1 otherwise.
#
# Written for the bash 3.2 that macOS ships.
set -euo pipefail

exec python3 -I -c '
import plistlib
import sys

# Without network.client the sandbox refuses every connection to the server.
# Without files.user-selected it blocks the open and save dialogs that import
# and export go through.
EXPECTED = (
    "com.apple.security.app-sandbox",
    "com.apple.security.network.client",
    "com.apple.security.files.user-selected.read-write",
)

try:
    # codesign ends what it writes with a NUL, which plistlib refuses.
    entitlements = plistlib.loads(sys.stdin.buffer.read().rstrip(b"\0"))
except Exception:
    sys.exit("The entitlements are not a property list.")

# "is True" and not truthiness: the string "false" is truthy.
for name in EXPECTED:
    if entitlements.get(name) is not True:
        sys.exit("The app is missing an entitlement: %s is not true." % name)

extra = sorted(set(entitlements) - set(EXPECTED))
if extra:
    sys.exit("The app has entitlements beyond the expected list: %s." % ", ".join(extra))
'
