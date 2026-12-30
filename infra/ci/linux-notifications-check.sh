#!/usr/bin/env bash
# Check Jeeves' notifications on real Linux (#1467): the app starts where there
# is no session bus, and a real notification server shows, clicks and withdraws
# what it sends. And check that the running Sprint's tray icon is still drawn
# and read over D-Bus while the window is minimised (#1487).
#
# It runs the app over the real Jeeves store, so it runs in CI only. It needs
# xvfb, dbus, dunst, openbox, wmctrl and xprop, and starts its own display and
# session bus.
#
# Usage: infra/ci/linux-notifications-check.sh
#
# Exit status: 0 when every check passed, 1 when one failed, 2 when called
# wrongly or outside CI.
set -euo pipefail

if [ "${CI:-}" != "true" ]; then
  echo "This runs the real app over the real Jeeves store: it runs only where CI=true." >&2
  exit 2
fi

script="$(cd "$(dirname "$0")" && pwd)/$(basename "$0")"
cd "$(dirname "$script")/../.."

fail() {
  echo "FAIL: $*" >&2
  exit 1
}

# The second half: inside the session bus and the virtual display.
if [ "${1:-}" = "--in-session" ]; then
  work_directory="$2"
  dunst -config "$work_directory/dunstrc" >"$work_directory/dunst.log" 2>&1 &
  dunst_pid=$!
  trap 'kill "$dunst_pid" 2>/dev/null || true' EXIT
  seconds_left=30
  # Asking the bus, not dunst: a call to the service before this dunst owns it
  # would have the bus start a second one, with no display.
  until dbus-send --session --print-reply --dest=org.freedesktop.DBus \
    /org/freedesktop/DBus org.freedesktop.DBus.NameHasOwner \
    string:org.freedesktop.Notifications | grep -q 'boolean true'; do
    if [ "$seconds_left" -le 0 ]; then
      cat "$work_directory/dunst.log"
      fail "dunst did not start."
    fi
    seconds_left=$((seconds_left - 1))
    sleep 1
  done
  cd app
  if ! flutter test --no-pub integration_test/linux_notifications_test.dart \
    -d linux --dart-define=JEEVES_DISPOSABLE_STORE=true; then
    echo "----- output of dunst -----"
    cat "$work_directory/dunst.log"
    fail "The notification test failed."
  fi
  # A window manager, so that the window can be minimised.
  openbox >"$work_directory/openbox.log" 2>&1 &
  openbox_pid=$!
  trap 'kill "$dunst_pid" "$openbox_pid" 2>/dev/null || true' EXIT
  seconds_left=30
  until wmctrl -m >/dev/null 2>&1; do
    if [ "$seconds_left" -le 0 ]; then
      cat "$work_directory/openbox.log"
      fail "openbox did not start."
    fi
    seconds_left=$((seconds_left - 1))
    sleep 1
  done
  flutter test --no-pub integration_test/linux_sprint_indicator_test.dart \
    -d linux || fail "The Sprint indicator test failed."
  exit 0
fi

if [ "$#" -ne 0 ]; then
  echo "usage: $0" >&2
  exit 2
fi

work_directory="$(mktemp -d)"
output="$work_directory/app.log"
app_pid=""

clean_up() {
  # The app leads its own process group: the display goes with it.
  if [ -n "$app_pid" ]; then kill -- "-$app_pid" 2>/dev/null || true; fi
  rm -rf "$work_directory"
}
trap clean_up EXIT

echo "CHECK: the app starts where there is no session bus"
(cd app && flutter build linux --debug)
DBUS_SESSION_BUS_ADDRESS=unix:path=/nonexistent setsid xvfb-run -a \
  app/build/linux/x64/debug/bundle/jeeves >"$output" 2>&1 </dev/null &
app_pid=$!
sleep 20
if ! kill -0 "$app_pid" 2>/dev/null; then
  cat "$output"
  fail "The app ended by itself."
fi
kill -- "-$app_pid" 2>/dev/null || true
wait "$app_pid" 2>/dev/null || true
app_pid=""
cat "$output"
# Without this line the output does not show that notifications were started.
grep -q "Desktop notifications are unavailable" "$output" ||
  fail "The app did not say that notifications are unavailable."
if grep -E "Unhandled [Ee]xception|EXCEPTION CAUGHT BY|MissingPluginException" "$output"; then
  fail "The app raised an exception."
fi

echo "CHECK: a notification server shows, clicks and withdraws notifications"
# So a notification stays until it is clicked or withdrawn.
cat >"$work_directory/dunstrc" <<'DUNSTRC'
[urgency_low]
    timeout = 0
[urgency_normal]
    timeout = 0
[urgency_critical]
    timeout = 0
DUNSTRC
dbus-run-session -- xvfb-run -a "$script" --in-session "$work_directory"

echo "OK: Linux notifications passed every check"
