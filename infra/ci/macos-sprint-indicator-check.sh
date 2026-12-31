#!/usr/bin/env bash
# Check the running Sprint in the real menu bar of a Mac (#1487): the item is
# there with its minutes, they change while Jeeves is hidden, Open Focus Mode
# brings Jeeves forward and Stop removes the item.
#
# It drives the menu bar with synthetic input, so it runs in CI only.
#
# Usage: infra/ci/macos-sprint-indicator-check.sh <dev-app>
#   <dev-app>  "Jeeves dev.app" built with
#              `flutter build macos --debug -t integration_test/sprint_indicator_launch.dart`,
#              relative to the current directory
#
# Exit status: 0 when every check passed, 1 when one failed, 2 when called
# wrongly or outside CI.
#
# Written for the bash 3.2 that macOS ships.
set -euo pipefail

if [ "$#" -ne 1 ]; then
  echo "usage: $0 <dev-app>" >&2
  exit 2
fi
if [ "${CI:-}" != "true" ]; then
  echo "This drives the menu bar with synthetic input: it runs only where CI=true." >&2
  exit 2
fi

script_dir="$(cd "$(dirname "$0")" && pwd)"
# shellcheck source=infra/ci/macos-app-lib.sh
. "${script_dir}/macos-app-lib.sh"

process_name="Jeeves dev"
# shellcheck disable=SC2034 # read by the library's open_app.
app_path="$1"
support_dir="${HOME}/Library/Containers/loonyb.in.jeeves.dev/Data/Library/Application Support"

# What the program wrote of the indicator, wherever in Application Support it
# keeps it.
recorded() {
  find "$support_dir" -name sprint_indicator.txt -exec cat {} + 2>/dev/null
}
has_recorded() { recorded | grep -q -x "$1"; }

# Status items are in the process's second menu bar.
status_item="menu bar item 1 of menu bar 2"

item_title() {
  system_events "tell process \"${process_name}\" to get title of ${status_item}" 2>/dev/null
}
item_is_there() {
  [ "$(exists_in_app "$status_item")" = "true" ]
}
# Gone only when the running app says so: an app that quit, or a query that
# failed, shows nothing about the item.
item_is_gone() {
  app_is_running && [ "$(exists_in_app "$status_item")" = "false" ]
}
title_ends_with_min() { [[ "$(item_title)" == *min ]]; }
title_differs_from() {
  local now
  now="$(item_title)" || return 1
  [ -n "$now" ] && [ "$now" != "$1" ]
}
app_is_frontmost() {
  [ "$(system_events "get frontmost of process \"${process_name}\"" 2>/dev/null)" = "true" ]
}

fail_with_menu_bar() {
  echo "--- the menu bar, as System Events sees it ---"
  system_events "tell process \"${process_name}\" to get properties of every menu bar item of menu bar 2" 2>&1 || true
  echo "--- what the program recorded ---"
  recorded || true
  fail "$1"
}

choose() {
  system_events "tell process \"${process_name}\"
click ${status_item}
delay 1
click menu item \"$1\" of menu 1 of ${status_item}
end tell" >/dev/null || fail_with_menu_bar "Could not choose $1 in the menu."
}

end_any_earlier_app
find "$support_dir" -name sprint_indicator.txt -delete 2>/dev/null || true
open_app

echo "CHECK: the item is in the menu bar with its minutes"
wait_up_to 30 item_is_there || fail_with_menu_bar "No item appeared in the menu bar."
wait_up_to 10 title_ends_with_min ||
  fail_with_menu_bar "The item's title is '$(item_title)', not minutes."

echo "CHECK: the minutes change while Jeeves is hidden"
system_events "set visible of process \"${process_name}\" to false" >/dev/null
title="$(item_title)"
wait_up_to 15 title_differs_from "$title" ||
  fail_with_menu_bar "The item still says '${title}' after 15 seconds."

echo "CHECK: Open Focus Mode brings Jeeves forward"
! app_is_frontmost || fail "Jeeves is frontmost although hidden."
choose "Open Focus Mode"
wait_up_to 10 has_recorded open || fail_with_menu_bar "Open did not reach the app."
wait_up_to 10 app_is_frontmost || fail_with_menu_bar "Jeeves did not come forward."

echo "CHECK: Stop removes the item"
choose "Stop"
wait_up_to 10 has_recorded stop || fail_with_menu_bar "Stop did not reach the app."
wait_up_to 10 item_is_gone || fail_with_menu_bar "The item is still in the menu bar."

check_system_log
echo "OK: the running Sprint is in the menu bar"
