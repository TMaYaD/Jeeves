#!/usr/bin/env bash
# Check the entitlements the release Mac app was signed with against an exact
# list: the App Sandbox, outgoing network connections, the files the user picks
# may be opened and saved, the one folder the Share extension writes to, and the
# loading of the app's own frameworks, and nothing else (#1439, #1440, #1442,
# #1444, #1458). Anything added later, such as a Keychain permission, fails
# until it is added here on purpose.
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
# and export go through. The temporary exception is how the app reads what the
# Share extension leaves, and it names that folder and no other. Under Hardened
# Runtime a build signed without an Apple certificate cannot load its own
# Flutter frameworks unless library validation is off.
EXPECTED = {
    "com.apple.security.app-sandbox": True,
    "com.apple.security.network.client": True,
    "com.apple.security.files.user-selected.read-write": True,
    "com.apple.security.temporary-exception.files.home-relative-path.read-write": [
        "/Library/Application Support/loonyb.in.jeeves.shared/"
    ],
    "com.apple.security.cs.disable-library-validation": True,
}

try:
    # codesign ends what it writes with a NUL, which plistlib refuses.
    entitlements = plistlib.loads(sys.stdin.buffer.read().rstrip(b"\0"))
except Exception:
    sys.exit("The entitlements are not a property list.")

# The type as well as the value, and not truthiness: the string "false" is
# truthy, and 1 equals True.
for name, value in EXPECTED.items():
    found = entitlements.get(name)
    if type(found) is not type(value) or found != value:
        sys.exit("The app is missing an entitlement: %s is not %r." % (name, value))

extra = sorted(set(entitlements) - set(EXPECTED))
if extra:
    sys.exit("The app has entitlements beyond the expected list: %s." % ", ".join(extra))
'
