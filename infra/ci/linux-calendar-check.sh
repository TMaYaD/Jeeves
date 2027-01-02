#!/usr/bin/env bash
# Check that Jeeves reads today's events from a real Evolution Data Server
# (#1496), the calendar store behind GNOME Calendar and Evolution.
#
# It adds made-up events to the desktop's own calendar, so it runs in CI only.
# It needs xvfb, dbus and evolution-data-server, and starts its own display and
# session bus.
#
# Usage: infra/ci/linux-calendar-check.sh
#
# Exit status: 0 when every check passed, 1 when one failed, 2 when called
# wrongly or outside CI.
set -euo pipefail

if [ "${CI:-}" != "true" ]; then
  echo "This writes to the desktop's own calendar: it runs only where CI=true." >&2
  exit 2
fi

if [ "$#" -ne 0 ]; then
  echo "usage: $0" >&2
  exit 2
fi

cd "$(dirname "$0")/../../app"

echo "CHECK: today's events are read from the real calendar store"
if ! dbus-run-session -- xvfb-run -a flutter test --no-pub \
  integration_test/linux_calendar_test.dart -d linux \
  --dart-define=JEEVES_DISPOSABLE_STORE=true; then
  echo "FAIL: The calendar test failed." >&2
  exit 1
fi

echo "OK: the Linux calendar passed every check"
