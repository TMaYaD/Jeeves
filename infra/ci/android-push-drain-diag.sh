#!/usr/bin/env bash
# DIAGNOSTIC ONLY — never merged. Finds out why a queued push is not drained
# after Jeeves is started on the CI emulator.
#
# Runs the push check's steps several times under different procedures and,
# for each run, records every two seconds what is on screen and whether the
# queue file is still there. Nothing here fails the job: the output is the
# result.
#
# Procedures:
#   root-first  the first version of the check: `adb root` before the send, so
#               the send and the launch both run with adbd as root.
#   shell       the current check: send and launch as the shell user, root only
#               to read the queue folder.
#   granted     `shell`, with the notification permission granted before the
#               launch, so no permission dialog can appear.
#   answered    `shell`, and 30 s after the launch the BACK key is sent to
#               whatever is on screen.
#
# Usage: infra/ci/android-push-drain-diag.sh <apk-path> <package> <output-dir>
set -uo pipefail

if [ "$#" -ne 3 ]; then
  echo "usage: $0 <apk-path> <package> <output-dir>" >&2
  exit 2
fi

apk_path="$1"
package="$2"
output_directory="$3"
authority="${package}.captures"
inbox_directory="/data/data/${package}/files/share_inbox"
summary_file="${output_directory}/summary.txt"

mkdir -p "$output_directory"
: >"$summary_file"

# A bigger log buffer, so 3 minutes of a noisy emulator do not push the app's
# own lines out before they are read.
adb logcat -G 16M || true

adb_user_id() {
  adb shell id -u 2>/dev/null | tr -d '\r'
}

# adbd restarts when it changes user, and `adb wait-for-device` can return
# before the restart has begun. Wait for the user id instead.
become() {
  local wanted_user_id="$1"
  if [ "$wanted_user_id" = "0" ]; then
    adb root >/dev/null 2>&1 || true
  else
    adb unroot >/dev/null 2>&1 || true
  fi
  local attempt
  for attempt in $(seq 1 30); do
    if [ "$(adb_user_id)" = "$wanted_user_id" ]; then
      return 0
    fi
    sleep 1
  done
  echo "!! adbd did not become user ${wanted_user_id} (attempt ${attempt})"
  return 1
}

send_full() {
  adb shell "content insert --uri content://${authority}/inbox --bind text:s:'Reply to Priya about the lease' --bind notes:s:'She needs an answer by Friday' --bind link:s:'https\://mail.example.com/m/123' --bind app_name:s:'Mail Watcher' --bind id:s:'m-123'" 2>&1 | tr -d '\r'
}

send_without_text() {
  adb shell "content insert --uri content://${authority}/inbox --bind notes:s:'She needs an answer by Friday'" 2>&1 | tr -d '\r' | head -3
}

# Needs adbd as root: the folder is private to the app.
queued_file_names() {
  adb shell "ls ${inbox_directory} 2>/dev/null" | tr -d '\r' | grep '^push-' || true
}

top_resumed_activity() {
  adb shell "dumpsys activity activities" 2>/dev/null | tr -d '\r' \
    | grep -m1 -E 'topResumedActivity=' | sed -E 's/^ *//; s/ActivityRecord\{[0-9a-f]+ //' || true
}

focused_window() {
  adb shell "dumpsys window" 2>/dev/null | tr -d '\r' \
    | grep -m1 'mCurrentFocus=' | sed -E 's/^ *//' || true
}

launch() {
  adb shell monkey -p "$package" -c android.intent.category.LAUNCHER 1 2>&1 | tr -d '\r' \
    | grep -E 'Events injected|Rejecting|Allowing|No activities|aborted' || true
}

seconds_since() {
  local started_at_seconds="$1"
  awk -v now="$EPOCHREALTIME" -v then="$started_at_seconds" 'BEGIN { printf "%.1f", now - then }'
}

# trial <name> <procedure> <observe-seconds>
trial() {
  local name="$1"
  local procedure="$2"
  local observe_seconds="$3"
  local drained_after_seconds="never"
  local sender_file=""
  local answered="no"
  local granted_late="no"

  echo "::group::trial ${name}: procedure ${procedure}, watching ${observe_seconds}s"
  become 2000
  adb uninstall "$package" >/dev/null 2>&1 || true
  adb install -r "$apk_path" | tail -1
  adb logcat -c || true

  if [ "$procedure" = "root-first" ]; then
    become 0
  fi

  echo "send (every field): $(send_full)"
  echo "send (no text):     $(send_without_text)"

  become 0
  sender_file="$(queued_file_names | tr '\n' ' ')"
  echo "queued: ${sender_file}"

  if [ "$procedure" != "root-first" ]; then
    become 2000
  fi
  if [ "$procedure" = "granted" ]; then
    echo "pm grant: $(adb shell pm grant "$package" android.permission.POST_NOTIFICATIONS 2>&1 | tr -d '\r')ok"
  fi

  echo "adbd user at launch: $(adb_user_id)"
  local launched_at_seconds="$EPOCHREALTIME"
  launch
  become 0

  local elapsed_seconds queued_count top focus
  while :; do
    elapsed_seconds="$(seconds_since "$launched_at_seconds")"
    queued_count="$(queued_file_names | grep -c . || true)"
    top="$(top_resumed_activity)"
    focus="$(focused_window)"
    echo "t=+${elapsed_seconds}s queued=${queued_count} top=[${top}] focus=[${focus}]"
    if [ "$queued_count" = "0" ]; then
      drained_after_seconds="$elapsed_seconds"
      break
    fi
    if [ "$procedure" = "answered" ] && [ "$answered" = "no" ] \
      && awk -v t="$elapsed_seconds" 'BEGIN { exit !(t >= 30) }'; then
      echo ">> sending BACK to whatever is on screen"
      adb shell input keyevent 4
      answered="$elapsed_seconds"
    fi
    if [ "$procedure" = "answered" ] && [ "$granted_late" = "no" ] \
      && awk -v t="$elapsed_seconds" 'BEGIN { exit !(t >= 50) }'; then
      echo ">> BACK did not drain it; granting the permission from the shell"
      adb shell pm grant "$package" android.permission.POST_NOTIFICATIONS
      granted_late="$elapsed_seconds"
    fi
    if awk -v t="$elapsed_seconds" -v limit="$observe_seconds" 'BEGIN { exit !(t >= limit) }'; then
      break
    fi
    sleep 2
  done

  local app_process_id
  app_process_id="$(adb shell pidof "$package" 2>/dev/null | tr -d '\r' || true)"
  echo "--- end state: drained=${drained_after_seconds} pid=${app_process_id:-none}"
  echo "--- notification permission:"
  adb shell "dumpsys package ${package}" 2>/dev/null | tr -d '\r' | grep -E 'POST_NOTIFICATIONS' | sed -E 's/^ *//' | sort -u || true
  adb exec-out screencap -p >"${output_directory}/${name}.png" 2>/dev/null || true
  adb logcat -d >"${output_directory}/${name}.logcat.txt" 2>/dev/null || true
  echo "--- activity starts, permission dialog, monkey's activity controller:"
  grep -E 'ActivityTaskManager: (START|Displayed)|REQUEST_PERMISSIONS|GrantPermissions|Rejecting start|activityStarting|ANR in|AndroidRuntime: FATAL' \
    "${output_directory}/${name}.logcat.txt" | cut -c1-400 | head -60 || true
  echo "--- the app's own log lines (pid ${app_process_id:-none}):"
  if [ -n "$app_process_id" ]; then
    adb logcat -d --pid="$app_process_id" 2>/dev/null | tr -d '\r' \
      | grep -vE 'beginning of' | cut -c1-400 | tail -80 || true
  fi
  echo "--- flutter and share inbox lines:"
  grep -E ' flutter *:|share inbox' "${output_directory}/${name}.logcat.txt" | cut -c1-400 | tail -40 || true

  local top_at_end
  top_at_end="$(top_resumed_activity)"
  printf '%-4s %-11s sender=%-26s drained=%-7s back_at=%-6s grant_at=%-6s end_top=%s\n' \
    "$name" "$procedure" "$(printf '%s' "$sender_file" | cut -c1-24)" \
    "$drained_after_seconds" "$answered" "$granted_late" "$top_at_end" >>"$summary_file"

  become 2000
  adb uninstall "$package" >/dev/null 2>&1 || true
  echo "::endgroup::"
}

# The first trial is what the green run did, straight after the start check.
trial B1 root-first 75
trial A1 shell 180
trial B2 root-first 75
trial A2 shell 75
trial C1 granted 75
trial D1 answered 90
trial B3 root-first 75
trial C2 granted 75
trial D2 answered 90

echo "===== SUMMARY ====="
cat "$summary_file"
exit 0
