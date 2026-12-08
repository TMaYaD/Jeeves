#!/usr/bin/env bash
# Send a Capture to an installed Jeeves from the shell, with Jeeves closed, and
# fail unless it lands in the Inbox.
#
# The documented way for another Android app to push a Capture in is a
# ContentProvider insert (docs/PUSH_CAPTURE.md). Nothing else in CI exercises
# that provider on a real device: the JVM tests cover the field rules, and the
# Dart tests cover the drain, but only this check proves that a push made while
# Jeeves is not running reaches the Inbox — the acceptance criterion the story
# turns on.
#
# The command below is the one on the docs page, so a developer who follows the
# page alone sends exactly what CI sends.
#
# **The sends and the launch run as the shell user, never as root.** `adb root`
# makes adbd run as root, and then the `content` tool is a root caller: Android
# names the caller `root` rather than a package, so the queued file is
# `push-root-…` instead of `push-com.android.shell-…`, and the check would no
# longer be sending what an app sends. Root is used here only to read the app's
# private queue folder, which a release build's `run-as` refuses, and it is
# dropped again before the app is started.
#
# Usage: infra/ci/android-push-capture-check.sh <apk-path> <package>
#   <apk-path>  path to the APK to install, relative to the current directory
#   <package>   application id to send to, and to uninstall afterwards
#
# Exit status: 0 when the Capture landed, 1 when it did not, 2 when called with
# the wrong number of arguments.
set -euo pipefail

if [ "$#" -ne 2 ]; then
  echo "usage: $0 <apk-path> <package>" >&2
  exit 2
fi

apk_path="$1"
package="$2"
authority="${package}.captures"
inbox_directory="/data/data/${package}/files/share_inbox"

# The package Android names for the `content` tool's insert, and so the prefix
# of the file the provider queues. A send made while adbd was root would be
# `push-root-`, which this check refuses to accept as a proof.
expected_sender_prefix="push-com.android.shell-"

# How long Jeeves has to drain the queue once it is started. A file is deleted
# only after its Capture is committed, so an empty folder means it landed.
drain_timeout_seconds=60

if [ ! -f "$apk_path" ]; then
  echo "::error::No APK at ${apk_path}"
  exit 1
fi

# ShellCheck does not recognise a function referenced only by `trap`.
# shellcheck disable=SC2329
uninstall() {
  adb uninstall "$package" >/dev/null 2>&1 || true
}

# Uninstall on every way out, so a local run does not leave the app behind.
trap uninstall EXIT

# Root, so the app's private queue folder can be read on any image; `run-as`
# refuses a release build. Both directions are followed by `wait-for-device`,
# because adbd restarts.
as_root() {
  adb root >/dev/null
  adb wait-for-device
}

as_shell() {
  adb unroot >/dev/null
  adb wait-for-device
}

# Judged by output, not by exit code: the `content` tool's exit status is not
# reliable, so a refusal is read off what it printed.
send() {
  adb shell "content insert --uri content://${authority}/inbox --bind text:s:'Reply to Priya about the lease' --bind notes:s:'She needs an answer by Friday' --bind link:s:'https\://mail.example.com/m/123' --bind app_name:s:'Mail Watcher' --bind id:s:'m-123'"
}

# The names of the push files waiting in the app's queue folder.
#
# Fails when the folder cannot be read (the device went away, or the folder is
# not there): an unreadable queue is not an empty queue, and a check that read
# it as empty would pass a Capture that never landed.
queued_file_names() {
  local listing
  if ! listing="$(adb shell "ls ${inbox_directory}" 2>&1 | tr -d '\r')"; then
    echo "::error::Could not read the queue folder on the device:" >&2
    printf '%s\n' "$listing" >&2
    return 1
  fi
  printf '%s\n' "$listing" | grep '^push-' || true
}

# How many push files are waiting. Only grep finding no line counts as zero.
queued_file_count() {
  local names
  names="$(queued_file_names)" || return 1
  printf '%s\n' "$names" | grep -c . || true
}

echo "Installing ${apk_path} (package ${package})"
adb install -r "$apk_path"
adb wait-for-device

echo "Sending a Capture with every field, with Jeeves closed"
accepted_output="$(send 2>&1)"
if [[ "$accepted_output" == *"Error while accessing provider"* ]]; then
  echo "::error::The documented send was refused:"
  printf '%s\n' "$accepted_output"
  exit 1
fi

echo "Sending a Capture with no text, which must be refused"
refused_output="$(adb shell "content insert --uri content://${authority}/inbox --bind notes:s:'She needs an answer by Friday'" 2>&1)"
if [[ "$refused_output" != *"Error while accessing provider"* ]]; then
  echo "::error::A send with no text was accepted:"
  printf '%s\n' "$refused_output"
  exit 1
fi

as_root
queued_names="$(queued_file_names)"
queued="$(printf '%s\n' "$queued_names" | grep -c . || true)"
if [ "$queued" != "1" ]; then
  echo "::error::Expected one queued push, found ${queued}."
  exit 1
fi
case "$queued_names" in
  "${expected_sender_prefix}"*) ;;
  *)
    echo "::error::The queued push is not from ${expected_sender_prefix}: ${queued_names}"
    echo "Android named another caller, so this run did not send what an app sends."
    exit 1
    ;;
esac

# The queued file has to carry the name Android gives the sending app, so the
# Capture can show who it came from without trusting the sender's `app_name`.
# Root is still on here, which is the only way to read a release build's file.
queued_content="$(adb shell "cat ${inbox_directory}/${queued_names}" 2>&1 | tr -d '\r')"
case "$queued_content" in
  *'"senderLabel":"'*) ;;
  *)
    echo "::error::The queued push carries no senderLabel:"
    printf '%s\n' "$queued_content"
    exit 1
    ;;
esac

# Everything that has to happen as a normal app happens before root is dropped:
# the launch below must not run as root either.
as_shell

# A fresh install otherwise stops at Android's notification permission dialog
# before Jeeves builds its first screen, and the share inbox is never drained.
# The grant only stands in for a user answering that dialog.
adb shell pm grant "$package" android.permission.POST_NOTIFICATIONS

echo "Starting ${package} and waiting up to ${drain_timeout_seconds}s for the queue to drain"
launch_output="$(adb shell monkey -p "$package" -c android.intent.category.LAUNCHER 1 2>&1 | tr -d '\r' || true)"
if [[ "$launch_output" != *"Events injected: 1"* ]]; then
  echo "::error::The launcher intent did not start ${package}:"
  printf '%s\n' "$launch_output"
  exit 1
fi

as_root
deadline=$((SECONDS + drain_timeout_seconds))
while [ "$SECONDS" -lt "$deadline" ]; do
  queued_now="$(queued_file_count)" || {
    echo "::error::Could not read the queue while waiting for it to drain."
    exit 1
  }
  if [ "$queued_now" = "0" ]; then
    echo "OK: the pushed Capture landed and its queue file is gone."
    exit 0
  fi
  sleep 2
done

echo "::error::The queue never drained: the Capture did not reach the Inbox."
echo "--- queue ---"
adb shell "ls -l ${inbox_directory}" || true
echo "--- queued file ---"
adb shell "cat ${inbox_directory}/push-*" || true
echo "--- resumed activity ---"
adb shell dumpsys activity activities | grep topResumedActivity || true
echo "--- process ---"
app_pid="$(adb shell pidof "$package" | tr -d '\r' | awk '{print $1}' || true)"
printf '%s\n' "${app_pid:-not running}"
echo "--- app logcat ---"
if [ -n "$app_pid" ]; then
  adb logcat -d --pid="$app_pid" 2>/dev/null || true
else
  echo "No ${package} process, so there is no app log to read."
fi
exit 1
