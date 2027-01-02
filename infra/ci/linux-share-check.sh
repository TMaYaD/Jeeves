#!/usr/bin/env bash
# Check sending items to the packaged Linux app as a desktop does it (#1500):
# "Open With" Jeeves while it is closed and while it is open, then dragging
# onto its window from another GTK app (linux-drag-source.py), each item in the
# Inbox once.
#
# It starts the app through its launcher entry with `gtk-launch`, which is what
# a file manager does, and reads what arrived from the app's own database. It
# runs the real app, on a data folder of its own, so it runs in CI only. It
# needs openbox, wmctrl, xdotool, sqlite3, gtk-launch, desktop-file-utils, the
# system Python with python3-gi and gir1.2-gtk-3.0, a virtual display and a
# D-Bus session:
#
# Usage: dbus-run-session -- infra/ci/linux-with-keyring.sh \
#          xvfb-run -a -s "-screen 0 1280x1024x24" \
#          infra/ci/linux-share-check.sh <unpacked jeeves folder>
#
# Exit status: 0 when every check passed, 1 when one failed, 2 when called
# wrongly or outside CI.
set -euo pipefail

if [ "$#" -ne 1 ] || [ ! -x "${1:-}/jeeves" ]; then
  echo "usage: $0 <unpacked jeeves folder>" >&2
  exit 2
fi
if [ "${CI:-}" != "true" ]; then
  echo "This runs the real app: it runs only where CI=true." >&2
  exit 2
fi

folder="$(cd -- "$1" && pwd -P)"
drag_source="$(cd -- "$(dirname -- "$0")" && pwd -P)/linux-drag-source.py"
work="$(mktemp -d)"
output="$work/app.log"
window_manager_pid=""
drag_source_pid=""
second_source_pid=""

# The launcher entry, the default apps and the app's data all stay in here, so
# no other check's data is touched.
export XDG_DATA_HOME="$work/data"
export XDG_CONFIG_HOME="$work/config"
export LC_ALL=C.UTF-8
export LANGUAGE=en
data_directory="$XDG_DATA_HOME/loonyb.in.jeeves"
database="$data_directory/jeeves_domain.sqlite"
applications="$XDG_DATA_HOME/applications"

fail() {
  echo "FAIL: $*" >&2
  exit 1
}

# Runs the command every second until it succeeds, for at most $1 seconds.
wait_up_to() {
  local seconds_left="$1"
  shift
  until "$@"; do
    [ "$seconds_left" -gt 0 ] || return 1
    seconds_left=$((seconds_left - 1))
    sleep 1
  done
}

# The processes running the unpacked program, found by /proc/<pid>/exe.
app_pids() {
  local process
  for process in /proc/[0-9]*; do
    if [ "$(readlink "${process}/exe" 2>/dev/null || true)" = "$folder/jeeves" ]; then
      printf '%s\n' "${process#/proc/}"
    fi
  done
}

app_has_ended() { [ -z "$(app_pids)" ]; }

# The ids of the windows titled exactly "Jeeves".
window_ids() {
  wmctrl -l 2>/dev/null |
    awk '{ id = $1; $1 = $2 = $3 = ""; sub(/^ +/, ""); if ($0 == "Jeeves") print id }'
}

window_count() { window_ids | grep -c . || true; }

window_is_open() { [ "$(window_count)" -ge 1 ]; }

window_manager_is_up() { wmctrl -m >/dev/null 2>&1; }

query() { sqlite3 -cmd '.timeout 5000' "$database" "$1"; }

capture_count() {
  [ -f "$database" ] || { echo 0; return; }
  query 'select count(*) from captures' 2>/dev/null || echo 0
}

has_captures() { [ "$(capture_count)" -ge "$1" ]; }

# Fails unless the query counts exactly one row.
expect_one() {
  local found
  found="$(query "select count(*) from captures where capture_source = 'share_sheet' and $2")"
  [ "$found" = "1" ] || fail "Expected one Capture for $1, found ${found}."
}

# Starts Jeeves through its launcher entry with whatever it is to open.
open_with_jeeves() { gtk-launch loonyb.in.jeeves "$@" >>"$output" 2>&1; }

quit_app() {
  wmctrl -i -c "$(window_ids)"
  wait_up_to 20 app_has_ended || fail "Jeeves was still running 20 seconds after its window closed."
}

clean_up() {
  local status=$? pids
  if [ "$status" -ne 0 ]; then
    echo "----- output of the app -----"
    cat "$output" 2>/dev/null || true
    echo "----- windows -----"
    wmctrl -lG || true
    echo "----- captures -----"
    query 'select capture_source, title from captures' 2>/dev/null || true
  fi
  pids="$(app_pids)"
  if [ -n "$pids" ]; then printf '%s\n' "$pids" | xargs -r kill 2>/dev/null || true; fi
  if [ -n "$drag_source_pid" ]; then kill "$drag_source_pid" 2>/dev/null || true; fi
  if [ -n "$second_source_pid" ]; then kill "$second_source_pid" 2>/dev/null || true; fi
  if [ -n "$window_manager_pid" ]; then kill "$window_manager_pid" 2>/dev/null || true; fi
  rm -rf "$work"
}
trap clean_up EXIT

source_window_is_open() { wmctrl -l 2>/dev/null | grep -q " $1\$"; }

# Opens a source window titled $1, $2 pixels down the right of the screen,
# offering what the further arguments say (see linux-drag-source.py).
open_drag_source() {
  local title="$1" top="$2"
  shift 2
  /usr/bin/python3 -I "$drag_source" --title "$title" "$@" >>"$work/drag-source.log" 2>&1 &
  opened_pid=$!
  wait_up_to 30 source_window_is_open "$title" ||
    fail "The drag source did not open: $(cat "$work/drag-source.log")"
  wmctrl -r "$title" -e "0,700,${top},300,300"
}

# Drags from the source window $1 pixels down onto Jeeves, the two side by side,
# in small steps as a hand does.
drag_from() {
  local y=$(($1 + 150)) x
  wmctrl -i -r "$(window_ids)" -e 0,0,0,600,600
  sleep 2
  xdotool mousemove 850 "$y"
  sleep 1
  xdotool mousedown 1
  sleep 1
  for x in 820 780 720 640 560 480 400 340 300; do
    xdotool mousemove "$x" 300
    sleep 0.3
  done
  sleep 1
  xdotool mouseup 1
}

close_drag_source() {
  kill "$drag_source_pid"
  wait "$drag_source_pid" 2>/dev/null || true
  drag_source_pid=""
}

# Drags and waits, with no restart, for the Captures to number $1.
drag_and_expect() {
  local count="$1"
  shift
  open_drag_source 'Drag source' 100 "$work/drag" "$@"
  drag_source_pid="$opened_pid"
  drag_from 100
  wait_up_to 30 has_captures "$count" ||
    fail "Expected ${count} Captures after dragging $1, found $(capture_count)."
  close_drag_source
}

# Fails unless the source behind marker prefix $1 is told its drag ended as $2.
expect_drag_ended() {
  wait_up_to 30 test -s "$1.ended" || fail "The source was never told its drag ended."
  [ "$(cat "$1.ended")" = "$2" ] || fail "Expected the drag to be $2, it was $(cat "$1.ended")."
}

# Drops a second item while the source of the first has yet to answer, then
# waits for the Captures to number $1. The further arguments are what the first
# source offers (see linux-drag-source.py).
drop_during_a_drop() {
  local count="$1"
  shift
  rm -f "$work/release" "$work/slow".* "$work/second".*
  open_drag_source 'Slow source' 100 --release "$work/release" "$work/slow" "$@"
  drag_source_pid="$opened_pid"
  drag_from 100
  wait_up_to 10 test -e "$work/slow.asked" || fail "Jeeves did not ask for the first drop."
  # GTK gives a source 30 seconds to answer: the second drag takes about 10.
  open_drag_source 'Second source' 450 "$work/second" UTF8_STRING "$work/second-drop-text"
  second_source_pid="$opened_pid"
  drag_from 450
  expect_drag_ended "$work/second" refused
  touch "$work/release"
  expect_drag_ended "$work/slow" taken
  wait_up_to 30 has_captures "$count" ||
    fail "Expected ${count} Captures after the slow drop, found $(capture_count)."
  kill "$second_source_pid"
  wait "$second_source_pid" 2>/dev/null || true
  second_source_pid=""
  close_drag_source
}

link='https://example.com/a?b=1&c=2#d'
picture="$work/a picture.png"
note="$work/first note.txt"
second_note="$work/second note.txt"
binary_file="$work/binary.txt"
printf '%s' 'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNkYPhfDwAChwGA60e6kgAAAABJRU5ErkJggg==' |
  base64 -d >"$picture"
printf 'Buy stamps é' >"$note"
printf 'Water the plants' >"$second_note"
printf 'not\0text' >"$binary_file"
printf 'Ring the dentist' >"$work/dragged-text"
slow_link='https://example.org/slow'
printf '%s\r\n' "$slow_link" >"$work/slow-uri-list"
printf '%s\nA slow page' "$slow_link" |
  iconv -f utf-8 -t utf-16le >"$work/slow-moz-url"
pictured_link='https://example.net/picture'
printf '%s\r\n' "$pictured_link" >"$work/pictured-uri-list"
printf 'Refused while busy' >"$work/second-drop-text"
titled_link='https://example.org/titled'
printf '%s\nA page with a title' "$titled_link" |
  iconv -f utf-8 -t utf-16le >"$work/dragged-moz-url"
cp "$picture" "$work/dragged.png"
printf 'file://%s\r\n' "$work/dragged.png" >"$work/dragged-uri-list"

openbox >"$work/openbox.log" 2>&1 &
window_manager_pid=$!
wait_up_to 30 window_manager_is_up || fail "The window manager did not start."

echo "CHECK: the launcher entry offers Jeeves for images without taking over as the default"
mkdir -p "$applications" "$XDG_CONFIG_HOME"
printf '%s\n' '[Desktop Entry]' 'Type=Application' 'Name=Other viewer' \
  'Exec=true %U' 'MimeType=image/png;' >"$applications/other-viewer.desktop"
gio mime image/png other-viewer.desktop >/dev/null
"$folder/add-to-launcher.sh" >"$work/launcher.log" 2>&1 ||
  fail "add-to-launcher.sh failed: $(cat "$work/launcher.log")"
types="$(gio mime image/png)"
grep -q 'loonyb.in.jeeves.desktop' <<<"$types" ||
  fail "Jeeves is not listed for image/png: ${types}"
grep -q '^Default application.*other-viewer.desktop' <<<"$types" ||
  fail "The default application for image/png changed: ${types}"

echo "CHECK: an image, a text file and a link open a closed Jeeves"
open_with_jeeves "$picture" "$note" "$link"
wait_up_to 90 window_is_open || fail "No window titled Jeeves appeared."
wait_up_to 90 has_captures 3 || fail "Expected 3 Captures, found $(capture_count)."

echo "CHECK: a second launch hands its files to the open window"
open_with_jeeves "$second_note" "$binary_file"
wait_up_to 60 has_captures 4 || fail "Expected 4 Captures, found $(capture_count)."
# The refused file shows that the app's own log lines reach this output, so the
# search for exceptions below is a search of something.
refusal_logged() { grep -q 'linux share: refused an item' "$output"; }
wait_up_to 30 refusal_logged || fail "The app did not log the file it refused."
[ "$(window_count)" -eq 1 ] || fail "Expected one window titled Jeeves, found $(window_count)."

echo "CHECK: text, a titled link, images and a file dragged onto the window"
drag_and_expect 5 'text/plain;charset=utf-8' "$work/dragged-text" \
  UTF8_STRING "$work/dragged-text"
drag_and_expect 6 text/x-moz-url "$work/dragged-moz-url"
drag_and_expect 7 image/png "$picture"
drag_and_expect 8 text/uri-list "$work/dragged-uri-list"
# All that Chrome offers an image as under Wayland.
drag_and_expect 9 'application/octet-stream;name=picture.png' "$picture"

echo "CHECK: a drop made while another is being read is refused, and the first arrives"
# The first drop loses nothing by it: a link keeps its page title, and an image
# offered beside its link arrives as the image.
drop_during_a_drop 10 text/uri-list "$work/slow-uri-list" \
  text/x-moz-url "$work/slow-moz-url"
drop_during_a_drop 11 text/uri-list "$work/pictured-uri-list" image/png "$picture"
[ -z "$(find "$work" -name '*.deleted')" ] || fail "Jeeves asked the app it was dragged from to delete its data."

echo "CHECK: opened again, Jeeves holds each item once"
quit_app
open_with_jeeves
wait_up_to 90 window_is_open || fail "No window titled Jeeves appeared."
sleep 15
quit_app
[ "$(capture_count)" -eq 11 ] || fail "Expected 11 Captures, found $(capture_count)."
expect_one "the link" "notes = '$link'"
expect_one "the text file" "title = 'Buy stamps é'"
expect_one "the second text file" "title = 'Water the plants'"
expect_one "the dragged text" "title = 'Ring the dentist'"
expect_one "the slow link" "title = 'A slow page' and notes = '$slow_link'"
expect_one "the dragged link" "title = 'A page with a title' and notes = '$titled_link'"
# Opened, dragged as bytes, as a file, as Chrome offers it and in the slow drop.
images=0
while IFS= read -r stored; do
  cmp "$data_directory/$stored" "$picture" || fail "A stored image differs from the one sent."
  images=$((images + 1))
done < <(query "select relative_path from capture_attachments where mime_type = 'image/png'")
[ "$images" -eq 5 ] || fail "Expected 5 stored images, found ${images}."
left="$(find "$data_directory/share_inbox" -type f)"
[ -z "$left" ] || fail "The share queue still holds ${left}."

echo "CHECK: the app raised no exception"
if grep -E "Unhandled [Ee]xception|EXCEPTION CAUGHT BY|MissingPluginException" "$output"; then
  fail "The app raised an exception."
fi

echo "OK: sending items to the packaged app passed every check"
