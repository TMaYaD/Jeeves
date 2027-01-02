#!/usr/bin/env bash
# Prove that the real Linux app signs in and syncs (#1466), and keeps a vault
# folder of pages (#1471).
#
#   no-keyring  with nothing serving the Secret Service, the app says sign-in
#               needs a keyring, asks no server and keeps running. Run it before
#               a keyring is installed. It removes Jeeves's data afterwards.
#   sync        it founds an account, keeps working while the server is gone,
#               catches up when it returns, joins again from nothing and signs
#               out, with a second device without a screen looking on. Tokens and
#               Device keys are in the keyring and in no file of Jeeves's.
#   notify      the app is not started: a Daily Planning notification is
#               scheduled, fired, and shown by a notification server this script
#               starts. Run it after dunst is installed.
#   vault       with no account and no server, it keeps a folder picked through
#               the real folder dialog of the GTK desktop portal: across a
#               restart, and after the folder is moved.
#
# The app is built once from app/integration_test/linux_sync_journey.dart, and
# each run is one opening of that app, ended by ending its process.
#
# It empties the app's own store and keyring item, so it runs in CI only. The
# recovery passphrase it prints on a failure belongs to a throwaway account on
# the runner's own server. It never prints a token or a key.
#
# Usage: dbus-run-session -- xvfb-run -a infra/ci/linux-sync-check.sh no-keyring <app>
#        dbus-run-session -- infra/ci/linux-with-keyring.sh \
#          xvfb-run -a infra/ci/linux-sync-check.sh sync <app>
#        dbus-run-session -- xvfb-run -a infra/ci/linux-sync-check.sh notify <app>
#        dbus-run-session -- infra/ci/linux-with-keyring.sh \
#          xvfb-run -a infra/ci/linux-sync-check.sh vault <app>
#   <app>  the release `jeeves` built from the journey, relative to the current
#          directory
#
# `sync` needs the server already started (infra/ci/sync-server.sh start), and
# flutter and uv on PATH. `notify` needs dunst. `vault` needs openbox, wmctrl,
# xdotool, ImageMagick, xdg-desktop-portal and xdg-desktop-portal-gtk.
#
# Exit status: 0 when every check passed, 1 when one failed, 2 when called
# wrongly or outside CI. `vault` leaves pictures of the folder dialog in
# RUNNER_TEMP, to see what a dialog that would not close looked like.
set -euo pipefail

if [ "$#" -ne 2 ] || { [ "$1" != "no-keyring" ] && [ "$1" != "sync" ] &&
  [ "$1" != "notify" ] && [ "$1" != "vault" ]; }; then
  echo "usage: $0 no-keyring|sync|notify|vault <app>" >&2
  exit 2
fi
if [ "${CI:-}" != "true" ]; then
  echo "This empties the real Jeeves store and keyring item: it runs only where CI=true." >&2
  exit 2
fi

mode="$1"
app="$2"
script_dir="$(cd "$(dirname "$0")" && pwd)"
app_dir="${script_dir}/../../app"
work_dir="$(mktemp -d)"

# APPLICATION_ID in app/linux/CMakeLists.txt, and the name the storage plugin
# gives its one keyring item.
application_id="loonyb.in.jeeves"
keyring_account="${application_id}.secureStorage"
data_dir="${XDG_DATA_HOME:-$HOME/.local/share}/${application_id}"
config_dir="${XDG_CONFIG_HOME:-$HOME/.config}/${application_id}"
cache_dir="${XDG_CACHE_HOME:-$HOME/.cache}/${application_id}"

email="sync-check-$(date +%s)@example.com"
password="throwaway-password"
passphrase=""
host_name="$(hostname)"
launch_count=0
app_pid=""
dunst_pid=""
run_output=""
# The window manager and the portals the vault check starts.
helper_pids=()

running() { kill -0 "$1" 2>/dev/null; }
ended() { ! running "$1"; }

clean_up() {
  if [ -n "$app_pid" ] && running "$app_pid"; then
    kill -KILL "$app_pid" 2>/dev/null || true
  fi
  if [ -n "$dunst_pid" ] && running "$dunst_pid"; then
    kill "$dunst_pid" 2>/dev/null || true
  fi
  local pid
  for pid in ${helper_pids[@]+"${helper_pids[@]}"}; do
    kill "$pid" 2>/dev/null || true
  done
  rm -rf "$work_dir"
}
trap clean_up EXIT

fail() {
  echo "::error::$1"
  local output="$work_dir/run-${launch_count}.out"
  if [ -f "$output" ]; then
    echo "--- ${output##*/} ---"
    cat "$output"
  fi
  if [ -f "$work_dir/dunst.log" ]; then
    echo "--- dunst.log ---"
    cat "$work_dir/dunst.log"
  fi
  for output in "$work_dir"/helper-*.log; do
    [ -f "$output" ] || continue
    echo "--- ${output##*/} ---"
    cat "$output"
  done
  exit 1
}

# Waits up to $1 seconds for the rest of the arguments to succeed.
wait_up_to() {
  local deadline=$((SECONDS + $1))
  shift
  until "$@"; do
    [ "$SECONDS" -lt "$deadline" ] || return 1
    sleep 1
  done
}

# Opens the app for the run $1.
open_run() {
  launch_count=$((launch_count + 1))
  run_output="${work_dir}/run-${launch_count}.out"
  JEEVES_SYNC_RUN="$1" \
    JEEVES_SYNC_EMAIL="$email" \
    JEEVES_SYNC_PASSWORD="$password" \
    JEEVES_SYNC_PASSPHRASE="$passphrase" \
    "$app" >"$run_output" 2>&1 </dev/null &
  app_pid=$!
}

# What a run writes when it has gone wrong.
run_failures='SYNC-RUN-FAILED|EXCEPTION CAUGHT BY|Some tests failed'

# Waits up to $2 seconds for the open app to write the line starting $1.
await_line() {
  local deadline=$((SECONDS + $2))
  until grep -q -F "$1" "$run_output"; do
    if grep -q -E "$run_failures" "$run_output"; then
      # What follows the first line is the reason.
      sleep 5
      fail "The run failed before writing '$1'."
    fi
    running "$app_pid" || fail "The app ended before writing '$1'."
    [ "$SECONDS" -lt "$deadline" ] || fail "No '$1' within $2 seconds."
    sleep 2
  done
}

# Ends the process, which also checks that it was still alive. The next run may
# start only once it has ended: until then a new copy exits at once.
close_app() {
  running "$app_pid" || fail "The app had ended on its own."
  kill "$app_pid"
  wait_up_to 30 ended "$app_pid" || fail "Jeeves was still running 30 seconds after it was told to end."
  app_pid=""
  if grep -q -E "${run_failures}|Unhandled [Ee]xception|MissingPluginException" "$run_output"; then
    fail "The app raised an exception."
  fi
}

# The other device, which looks for what the app has made as far as $1.
second_device() {
  (
    cd "$app_dir"
    JEEVES_SYNC_SEEN="$1" \
      JEEVES_SYNC_EMAIL="$email" \
      JEEVES_SYNC_PASSWORD="$password" \
      JEEVES_SYNC_PASSPHRASE="$passphrase" \
      JEEVES_SYNC_DEVICE_NAME="$host_name" \
      flutter test --tags live-server --run-skipped \
      test/live_server/second_device_test.dart \
      --plain-name 'sees what the app made'
  ) || fail "The second device did not see what the app made ($1)."
}

# Fails if anything on this session bus has, or can start, a Secret Service.
expect_no_secret_service() {
  local method names
  for method in ListNames ListActivatableNames; do
    names="$(dbus-send --session --print-reply --dest=org.freedesktop.DBus \
      /org/freedesktop/DBus "org.freedesktop.DBus.${method}")" ||
      fail "Could not ask the session bus for ${method}."
    if grep -q -F '"org.freedesktop.secrets"' <<<"$names"; then
      fail "Something on this bus provides org.freedesktop.secrets."
    fi
  done
}

# Whether anything on this session bus serves org.freedesktop.Notifications.
server_owns_notifications() {
  dbus-send --session --print-reply --dest=org.freedesktop.DBus \
    /org/freedesktop/DBus org.freedesktop.DBus.NameHasOwner \
    string:org.freedesktop.Notifications 2>/dev/null | grep -q 'boolean true'
}

# The one notification this run can show: nothing else is on this bus.
server_shows_one() { [ "$(dunstctl count displayed 2>/dev/null)" = "1" ]; }

# Starts dunst on this session's display, keeping every notification up, and
# waits until the bus knows it: a notification shown before dunst owns the
# service would have the bus start a second one, with no display.
start_notification_server() {
  cat >"$work_dir/dunstrc" <<'DUNSTRC'
[urgency_low]
    timeout = 0
[urgency_normal]
    timeout = 0
[urgency_critical]
    timeout = 0
DUNSTRC
  dunst -config "$work_dir/dunstrc" >"$work_dir/dunst.log" 2>&1 &
  dunst_pid=$!
  wait_up_to 30 server_owns_notifications ||
    fail "The notification server did not start."
}

# Removes Jeeves's keyring item, if there is one.
delete_keyring_item() {
  secret-tool clear account "$keyring_account" || true
  if secret-tool lookup account "$keyring_account" >/dev/null 2>&1; then
    fail "The keyring item would not go."
  fi
}

# Both tokens and a Device key are in the keyring item, and in no file under
# Jeeves's own folders. Prints names only, never a value.
expect_secrets_in_keyring_only() {
  local values="${work_dir}/secrets" item status=0 matches folder
  local folders=()
  item="$(secret-tool lookup account "$keyring_account")" ||
    fail "No keyring item for ${keyring_account}."
  python3 -I -c '
import json, sys

item = json.load(sys.stdin)
values = []
for name in ("jwt_token", "refresh_token"):
    if not item.get(name):
        sys.exit("The keyring item holds no " + name)
    values.append(item[name])
device_keys = [name for name in item if name.startswith("jeeves/sync/device_keys/")]
if not device_keys:
    sys.exit("The keyring item holds no Device key")
for name in device_keys:
    keys = json.loads(item[name])
    values += [keys["sign_seed"], keys["kex_seed"]]
with open(sys.argv[1], "w") as out:
    out.write("\n".join(values) + "\n")
print("The keyring item holds: " + ", ".join(sorted(item)))
' "$values" <<<"$item" || fail "The keyring item is not as expected."

  [ -d "$data_dir" ] || fail "No Jeeves data folder at ${data_dir}."
  for folder in "$data_dir" "$config_dir" "$cache_dir"; do
    if [ -d "$folder" ]; then folders+=("$folder"); fi
  done
  matches="$(grep -r -a -l -F -f "$values" -- "${folders[@]}")" || status=$?
  rm -f "$values"
  case "$status" in
    0) fail "A token or Device key is readable in: ${matches}" ;;
    1) ;;
    *) fail "Could not search Jeeves's folders." ;;
  esac
}

expect_signed_out() {
  local item
  # Signing out keeps the item, for the Device keys: a failed lookup says nothing
  # about the tokens.
  item="$(secret-tool lookup account "$keyring_account")" ||
    fail "Could not read the keyring item after signing out."
  if grep -q -E '"(jwt_token|refresh_token)"' <<<"$item"; then
    fail "A session token stayed in the keyring after signing out."
  fi
}

# Starts the rest of the arguments beside the app, until the script ends.
start_helper() {
  "$@" >"${work_dir}/helper-${1##*/}.log" 2>&1 </dev/null &
  helper_pids+=("$!")
}

# Whether something on this session bus has the name $1.
bus_name_owned() {
  dbus-send --session --print-reply --dest=org.freedesktop.DBus \
    /org/freedesktop/DBus org.freedesktop.DBus.NameHasOwner "string:$1" |
    grep -q -F 'boolean true'
}

# A window manager, and the desktop portal that shows the folder dialog. Started
# from here, so that both portals have the display.
start_desktop() {
  local portals="${XDG_CONFIG_HOME:-$HOME/.config}/xdg-desktop-portal"
  mkdir -p "$portals"
  printf '[preferred]\ndefault=gtk\n' >"${portals}/portals.conf"
  start_helper openbox
  wait_up_to 30 wmctrl -m >/dev/null || fail "No window manager."
  start_helper /usr/libexec/xdg-desktop-portal-gtk
  wait_up_to 30 bus_name_owned org.freedesktop.impl.portal.desktop.gtk ||
    fail "The GTK portal did not start."
  start_helper /usr/libexec/xdg-desktop-portal
  wait_up_to 30 bus_name_owned org.freedesktop.portal.Desktop ||
    fail "The desktop portal did not start."
}

folder_dialog() { xdotool search --onlyvisible --name '^Choose a folder$'; }
folder_dialog_is_closed() { ! folder_dialog >/dev/null; }

# Keeps a picture of the screen, called $1.
picture() {
  import -window root "${RUNNER_TEMP:-/tmp}/folder-dialog-$1.png" || true
}

# Answers the folder dialog, once the run has opened it, with the folder $1.
choose_folder() {
  local dialog key
  wait_up_to 30 folder_dialog >/dev/null || fail "No folder dialog."
  dialog="$(folder_dialog | head -1)"
  xdotool windowactivate --sync "$dialog"
  sleep 2
  picture "opened"
  # The dialog opens on "Recent", which has no current folder: there its button
  # is disabled. The home folder has one.
  xdotool key alt+Home
  sleep 2
  picture "home"
  xdotool key ctrl+l
  sleep 1
  xdotool type --delay 50 "$1"
  sleep 1
  picture "typed"
  # The first Return may only go into the folder. Alt+S is the dialog's own
  # "Select" button, which takes the folder that is shown.
  for key in Return Return alt+s; do
    xdotool key "$key"
    if wait_up_to 3 folder_dialog_is_closed; then
      return 0
    fi
    picture "after-${key}"
  done
  echo "Active window: $(xdotool getactivewindow getwindowname 2>&1 || true)"
  fail "The folder dialog was still open."
}

# Prints the one Outcome page in the vault folder $1 that has the title $2;
# fails while there is none, or more than one.
outcome_page() {
  local pages
  pages="$(grep -l -x -F "title: $2" "$1"/Outcomes/*.md 2>/dev/null)" || return 1
  [ "$(printf '%s\n' "$pages" | wc -l)" -eq 1 ] || return 1
  printf '%s\n' "$pages"
}

# What another editor does: in the vault folder $1, retitles the Outcome page
# titled $2 as $3.
retitle() {
  local page
  wait_up_to 60 outcome_page "$1" "$2" >/dev/null ||
    fail "Not exactly one page titled '$2' in $1/Outcomes: $(ls -R "$1")"
  page="$(outcome_page "$1" "$2")"
  sed -i "s/^title: $2\$/title: $3/" "$page"
}

[ -x "$app" ] || fail "No app at ${app}."

if [ "$mode" = "no-keyring" ]; then
  echo "CHECK: without a keyring, the app says so and keeps working"
  expect_no_secret_service
  open_run no-keyring
  await_line "SYNC-RUN-PASSED no-keyring" 600
  close_app
  rm -rf "$data_dir" "$config_dir" "$cache_dir"
  echo "OK: said sign-in needs a keyring, asked no server and stayed up"
  exit 0
fi

if [ "$mode" = "notify" ]; then
  echo "CHECK: a notification server shows the app's Daily Planning reminder"
  start_notification_server
  [ "$(dunstctl count displayed)" = "0" ] ||
    fail "The notification server was showing something before the app ran."
  open_run notify
  await_line "SYNC-RUN-PASSED notify" 300
  wait_up_to 60 server_shows_one ||
    fail "No notification reached the notification server within 60 seconds."
  close_app
  echo "OK: the notification server showed the one reminder the app fired"
  exit 0
fi

if [ "$mode" = "vault" ]; then
  # The titles are those of app/integration_test/vault_journey.dart.
  vault_dir="${work_dir}/notes"
  moved_dir="${work_dir}/moved"
  mkdir "$vault_dir"
  delete_keyring_item
  start_desktop

  echo "CHECK: the release build writes pages to a picked folder and reads edits"
  open_run vault
  await_line "SYNC-RUN-CHOOSE" 600
  choose_folder "$vault_dir"
  await_line "SYNC-RUN-READY" 300
  retitle "$vault_dir" "Car insurance renewed" "Vault edit one"
  await_line "SYNC-RUN-PASSED vault" 300
  close_app
  echo "OK: the Outcome's page appeared, and an edit to it came back"

  echo "CHECK: after a relaunch the folder is still in use, with nothing picked"
  open_run vault-reopened
  await_line "SYNC-RUN-READY" 600
  retitle "$vault_dir" "Vault edit one" "Vault edit two"
  await_line "SYNC-RUN-PASSED vault-reopened" 300
  close_app
  echo "OK: an edit came back after the relaunch"

  echo "CHECK: a moved folder needs attention, and can be picked at its new place"
  mv "$vault_dir" "$moved_dir"
  open_run vault-moved
  await_line "SYNC-RUN-CHOOSE" 600
  choose_folder "$moved_dir"
  await_line "SYNC-RUN-READY" 300
  retitle "$moved_dir" "Vault edit two" "Vault edit three"
  await_line "SYNC-RUN-PASSED vault-moved" 300
  close_app
  [ ! -e "$vault_dir" ] || fail "The app wrote where the folder was: $(ls -R "$vault_dir")"
  echo "OK: offered to choose again, and carried on in the moved folder"
  exit 0
fi

delete_keyring_item

echo "CHECK: found an account on Linux"
open_run found
await_line "SYNC-RUN-PASSED found" 900
passphrase="$(sed -n 's/^SYNC-RUN-PASSPHRASE //p' "$run_output" | tail -1)"
[ -n "$passphrase" ] || fail "The run printed no recovery passphrase."
close_app
echo "OK: created an account, founded it, and the indicator says synced"

echo "CHECK: the tokens and Device keys are in the keyring, and in no file"
expect_secrets_in_keyring_only
echo "OK: in the keyring only"

echo "CHECK: a second device joins and sees what was made before there was an account"
second_device found
echo "OK: the Capture, the Outcome, the day's plan and the host name arrived"

echo "CHECK: offline, the app stays signed in and keeps working"
"${script_dir}/sync-server.sh" stop
open_run offline
await_line "SYNC-RUN-PASSED offline" 600
close_app
echo "OK: no passphrase asked; a Capture and a planned Outcome made offline"

echo "CHECK: after a relaunch the offline edits sync, and changes arrive live"
"${script_dir}/sync-server.sh" start
open_run online
await_line "SYNC-RUN-READY" 600
second_device offline
await_line "SYNC-RUN-PASSED online" 300
close_app
echo "OK: the other device saw the offline edits, and its Capture appeared on Linux"

echo "CHECK: an empty Linux device joins with the passphrase, then signs out"
delete_keyring_item
open_run join
await_line "SYNC-RUN-PASSED join" 900
close_app
expect_signed_out
echo "OK: everything came back on joining, and signing out removed the session"
