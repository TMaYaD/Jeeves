#!/usr/bin/env bash
# Check the entitlements the Mac app was signed with: the App Sandbox is on,
# and no outgoing network connection is allowed (#1439).
#
# It reads the values, not only the names: an app can carry the sandbox
# entitlement set to false.
#
# Usage: codesign -d --entitlements - --xml <app-path> | infra/ci/macos-entitlements-check.sh
#
# Exit status: 0 when both hold, 1 otherwise.
#
# Written for the bash 3.2 that macOS ships.
set -euo pipefail

exec python3 -I -c '
import plistlib
import sys

try:
    # codesign ends what it writes with a NUL, which plistlib refuses.
    entitlements = plistlib.loads(sys.stdin.buffer.read().rstrip(b"\0"))
except Exception:
    sys.exit("The entitlements are not a property list.")

# "is True" and not truthiness: the string "false" is truthy.
if entitlements.get("com.apple.security.app-sandbox") is not True:
    sys.exit("The app is not sandboxed: com.apple.security.app-sandbox is not true.")

# Without this entitlement the sandbox refuses every outgoing connection.
if entitlements.get("com.apple.security.network.client", False) is not False:
    sys.exit("The app may open network connections: com.apple.security.network.client is set.")
'
