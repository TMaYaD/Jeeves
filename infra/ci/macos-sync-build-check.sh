#!/usr/bin/env bash
# Check that the app the Mac sync check is about to open is the sync journey,
# built to talk to the server on the runner (#1444). A release build that names
# no server talks to the live one.
#
# It reads what the build recorded of its own options, so it must run before
# anything else makes Flutter rewrite that record.
#
# Usage: infra/ci/macos-sync-build-check.sh <Flutter-Generated.xcconfig>
#
# Exit status: 0 when the build was that one, 1 otherwise, 2 when called wrongly.
#
# Written for the bash 3.2 that macOS ships.
set -euo pipefail

if [ "$#" -ne 1 ]; then
  echo "usage: $0 <Flutter-Generated.xcconfig>" >&2
  exit 2
fi

exec python3 -I -c '
import base64
import sys

LOCAL_SERVER = "JEEVES_API_URL=http://localhost:8000"

try:
    with open(sys.argv[1], encoding="utf-8") as record:
        settings = dict(
            line.rstrip("\n").split("=", 1) for line in record if "=" in line
        )
except OSError as error:
    sys.exit("No record of the build: %s" % error)

target = settings.get("FLUTTER_TARGET", "")
if not target.endswith("integration_test/macos_sync_journey.dart"):
    sys.exit("The last build was of %r, not of the sync journey." % target)

defines = [
    base64.b64decode(define).decode("utf-8")
    for define in settings.get("DART_DEFINES", "").split(",")
    if define
]
servers = [define for define in defines if define.startswith("JEEVES_API_URL=")]
if servers != [LOCAL_SERVER]:
    sys.exit(
        "The app was not built with --dart-define=%s, so it could talk to the "
        "live server." % LOCAL_SERVER
    )
' "$1"
