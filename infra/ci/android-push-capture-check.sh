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

# How long Jeeves has to drain the queue once it is started. A file is deleted
# only after its Capture is committed, so an empty folder means it landed.
drain_timeout_seconds=60

if [ ! -f "$apk_path" ]; then
  echo "::error::No APK at ${apk_path}"
  exit 1
fi

uninstall() {
  adb uninstall "$package" >/dev/null 2>&1 || true
}

# Judged by output, not by exit code: the `content` tool's exit status is not
# reliable, so a refusal is read off what it printed.
send() {
  adb shell "content insert --uri content://${authority}/inbox --bind text:s:'Reply to Priya about the lease' --bind notes:s:'She needs an answer by Friday' --bind link:s:'https\://mail.example.com/m/123' --bind app_name:s:'Mail Watcher' --bind id:s:'m-123'"
}

queued_file_count() {
  # Read straight from the app's private folder: a release build is not
  # debuggable, so `run-as` would refuse it. The `adb root` above is what makes
  # this readable.
  adb shell "ls /data/data/${package}/files/share_inbox 2>/dev/null" | tr -d '\r' | grep -c '^push-' || true
}

echo "Installing ${apk_path} (package ${package})"
adb install -r "$apk_path"

# Root, so `run-as` can read the app's private queue folder on any image.
adb root >/dev/null
adb wait-for-device

echo "Sending a Capture with every field, with Jeeves closed"
accepted_output="$(send 2>&1)"
if [[ "$accepted_output" == *"Error while accessing provider"* ]]; then
  echo "::error::The documented send was refused:"
  printf '%s\n' "$accepted_output"
  uninstall
  exit 1
fi

queued="$(queued_file_count)"
if [ "$queued" != "1" ]; then
  echo "::error::Expected one queued push, found ${queued}."
  uninstall
  exit 1
fi

echo "Sending a Capture with no text, which must be refused"
refused_output="$(adb shell "content insert --uri content://${authority}/inbox --bind notes:s:'She needs an answer by Friday'" 2>&1)"
if [[ "$refused_output" != *"Error while accessing provider"* ]]; then
  echo "::error::A send with no text was accepted:"
  printf '%s\n' "$refused_output"
  uninstall
  exit 1
fi
queued="$(queued_file_count)"
if [ "$queued" != "1" ]; then
  echo "::error::The refused send queued something: ${queued} files."
  uninstall
  exit 1
fi

echo "Starting ${package} and waiting up to ${drain_timeout_seconds}s for the queue to drain"
adb shell monkey -p "$package" -c android.intent.category.LAUNCHER 1 >/dev/null

deadline=$((SECONDS + drain_timeout_seconds))
while [ "$SECONDS" -lt "$deadline" ]; do
  if [ "$(queued_file_count)" = "0" ]; then
    echo "OK: the pushed Capture landed and its queue file is gone."
    uninstall
    exit 0
  fi
  sleep 2
done

echo "::error::The queue never drained: the Capture did not reach the Inbox."
adb shell "ls /data/data/${package}/files/share_inbox" || true
uninstall
exit 1
