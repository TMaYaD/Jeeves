#!/usr/bin/env bash
# Install an Android APK on the running emulator, start it, and fail unless the
# app reached its first screen afterwards.
#
# The code shrinker runs on release builds only, and until this script existed
# nothing ever started a release build: a build that died on launch reached
# testers while every check stayed green (see #1092 and #1138). Starting the
# app is the only check that sees what a shrinker fault does — inspecting the
# APK statically cannot tell that a removed constructor is reached at run time.
#
# The check is deliberately narrow: install, start through the launcher intent,
# wait a fixed settle window, then ask two questions about the app. Is its own
# activity the resumed one, and did its start-up raise an error? It drives no
# screens and asserts nothing about the UI, so it cannot rot the way an
# on-device test tier did (#713).
#
# The permission to notify is granted before the launch. On Android 13 and
# later a fresh install has no POST_NOTIFICATIONS grant, so the app opens the
# system permission dialog and waits there: the process stays alive, so the
# check used to pass while `runApp` had never run and nothing after the
# permission request had been reached (#1284). A live process behind a system
# dialog is not a started app.
#
# The app's own log is the second question. A Dart error during the start-up
# leaves the process alive with the app's own activity resumed, so the resumed
# activity alone cannot tell a broken start-up from a working one; the engine
# logs the unhandled exception, and that is what the check reads.
#
# Usage: infra/ci/android-start-check.sh <apk-path> <package> [activity]
#   <apk-path>  path to the APK to install, relative to the current directory
#   <package>   application id to launch, and to look for in the crash buffer
#   [activity]  launcher activity that must be resumed; defaults to MainActivity
#
# Exit status: 0 when the app is alive, its own activity is resumed and its
# start-up raised no error after the settle window, 1 when it died, crashed,
# never got past a system dialog or raised an error while starting up, 2 when
# called with the wrong number of arguments.
set -euo pipefail

if [ "$#" -lt 2 ] || [ "$#" -gt 3 ]; then
  echo "usage: $0 <apk-path> <package> [activity]" >&2
  exit 2
fi

apk_path="$1"
package="$2"
activity_name="${3:-MainActivity}"

# The activity that must be resumed when the app has really started. Both
# spellings are accepted: dumpsys writes the short form (`pkg/.MainActivity`),
# and the long one (`pkg.MainActivity`) is kept as a defensive match for a
# dump that spells the component without a slash.
expected_activity="${package}.${activity_name}"
expected_activity_short="${package}/.${activity_name}"

# The permission the app asks for at start-up. Without it the launch stops in
# the system permission dialog and nothing after the request is reached.
notification_permission='android.permission.POST_NOTIFICATIONS'

# How long the app has to stay alive after the launch intent before the check
# calls it started. A fault the shrinker causes dies at process start, within a
# second or two, so this is comfortably past it — while still short enough to
# keep the check cheap.
start_settle_seconds=20

if [ ! -f "$apk_path" ]; then
  echo "::error::No APK at ${apk_path}"
  exit 1
fi

echo "Installing ${apk_path} (package ${package})"
adb install -r "$apk_path"

# Grant the notification permission before the launch, so the app runs past
# the system permission dialog. A failed grant is not fatal on its own: the
# resumed-activity check below is the real gate, and it says which activity
# was resumed when the app did not get that far. But a grant that fails is
# the most likely reason for that, so it is reported.
echo "Granting ${notification_permission} to ${package}"
if ! grant_output="$(adb shell pm grant "$package" "$notification_permission" 2>&1)"; then
  echo "::warning::Could not grant ${notification_permission} to ${package}: ${grant_output}"
fi

# Clear the crash buffer right before the launch, so a crash that happened
# earlier — Play services crashes on some system images — is not read as ours.
# The main buffer goes with it: the app's own log is read below, and only what
# this launch wrote may count.
adb logcat -c

echo "Starting ${package}"
adb shell monkey -p "$package" -c android.intent.category.LAUNCHER 1

echo "Waiting ${start_settle_seconds}s for the app to settle"
sleep "$start_settle_seconds"

# `pidof` prints nothing and exits non-zero when the package has no process,
# which is exactly the "the app died on launch" case. The crash buffer is the
# other half: a process can be alive and still have crashed earlier, and the
# trace names the fault.
pid="$(adb shell pidof "$package" 2>/dev/null | tr -d '\r' || true)"

# The crash buffer has to be readable. A failed read means the buffer is
# unknown, and an unknown buffer is not an empty one: the check has not
# established that the app did not crash, so it fails. Swallowing the failure
# would turn a broken read into a pass — the one outcome this check must not
# produce.
crash_buffer=''
if ! crash_buffer="$(adb logcat -b crash -d)"; then
  echo "::error::Could not read the crash buffer for ${package}."
  echo "--- last 300 lines of the log ---"
  adb logcat -d 2>/dev/null | tail -300 || true
  adb uninstall "$package" || true
  exit 1
fi

# The crash buffer is matched by the shell, not by a pipeline. A pipeline
# loses this test exactly when it matters: `grep -q` stops at the first
# match, so on a buffer bigger than a pipe buffer the writer is killed by
# SIGPIPE, and `pipefail` reports that death as "no match" — a crashing
# build would pass. A crash loop writes thousands of traces, so big buffers
# are the norm, not the exception.
if [ -z "$pid" ] || [[ "$crash_buffer" == *"$package"* ]]; then
  echo "::error::${package} did not stay running after launch."
  if [ -z "$pid" ]; then
    echo "::error::No process is running for ${package}."
  else
    echo "::error::The crash buffer names ${package}."
  fi
  echo "--- crash buffer ---"
  printf '%s\n' "$crash_buffer"
  echo "--- last 300 lines of the log ---"
  adb logcat -d 2>/dev/null | tail -300 || true
  adb uninstall "$package" || true
  exit 1
fi

# Which activity is on top. A live process is not enough: the app can sit
# behind a system dialog (the permission dialog, for one) with its own
# activity never resumed, and everything the app does after the start-up
# request stays unreached.
echo "Reading the resumed activity"
activity_dump="$(adb shell dumpsys activity activities 2>/dev/null | tr -d '\r' || true)"
resumed_line="$(printf '%s\n' "${activity_dump}" | grep -m1 -E 'topResumedActivity|mResumedActivity' || true)"
# The activity sits inside the ActivityRecord braces, after the record hash and
# the user id. The component is the field with a slash in it (`pkg/.Activity`);
# when there is none, the long spelling (`pkg.Activity`) is the last dotted
# field.
resumed_fields="$(printf '%s\n' "${resumed_line}" | sed -e 's/^[^{]*{//' -e 's/}[^}]*$//' | tr ' ' '\n' | grep -v '^$' || true)"
resumed_activity="$(printf '%s\n' "${resumed_fields}" | grep '/' | head -n1 || true)"
if [ -z "${resumed_activity}" ]; then
  resumed_activity="$(printf '%s\n' "${resumed_fields}" | grep -E '^[A-Za-z0-9_]+(\.[A-Za-z0-9_]+)+$' | tail -n1 || true)"
fi

if [ "${resumed_activity}" != "${expected_activity}" ] && [ "${resumed_activity}" != "${expected_activity_short}" ]; then
  echo "::error::${package} did not reach its first screen: ${expected_activity} is not the resumed activity."
  if [ -n "${resumed_activity}" ]; then
    echo "::error::Resumed activity: ${resumed_activity}"
  else
    echo "::error::Resumed activity: none could be read from dumpsys."
  fi
  if [ -n "${resumed_line}" ]; then
    echo "--- resumed activity line ---"
    printf '%s\n' "${resumed_line}"
  fi
  echo "--- last 300 lines of the log ---"
  adb logcat -d 2>/dev/null | tail -300 || true
  adb uninstall "$package" || true
  exit 1
fi

# A Dart error during the start-up leaves the app alive, with its own activity
# resumed: the process is up and the top activity is the app's, but everything
# the start-up does after the error never runs. A live process and a resumed
# activity cannot tell that apart from an app that works, so the app's own log
# is what does: the engine logs the unhandled exception.
echo "Reading the app log"
app_log_read=1
if ! app_log="$(adb logcat -d --pid="${pid}" 2>/dev/null)"; then
  # Older images do not know --pid. Take the whole buffer and keep the lines
  # that belong to the app's process.
  if ! app_log="$(adb logcat -d -v threadtime 2>/dev/null | awk -v pid="${pid}" '$3 == pid')"; then
    app_log_read=0
  fi
fi
# The app's log has to be readable, for the same reason the crash buffer has
# to be: an unreadable log is not an empty one. Swallowing the failure would
# turn a broken read into a pass, which is the one outcome this check must
# not produce.
if [ "${app_log_read}" -eq 0 ]; then
  echo "::error::Could not read the app log for ${package}."
  echo "--- last 300 lines of the log ---"
  adb logcat -d 2>/dev/null | tail -300 || true
  adb uninstall "$package" || true
  exit 1
fi
if [[ "${app_log}" == *"Unhandled Exception:"* ]] || [[ "${app_log}" == *"Unhandled exception:"* ]]; then
  echo "::error::${package} logged an unhandled exception during the start-up: the app did not get past it."
  echo "--- the unhandled exception ---"
  printf '%s\n' "${app_log}" | grep -i -A 10 'unhandled exception' || true
  echo "--- last 300 lines of the log ---"
  adb logcat -d 2>/dev/null | tail -300 || true
  adb uninstall "$package" || true
  exit 1
fi

echo "OK: ${package} is running (pid ${pid}), ${resumed_activity} is resumed and the start-up raised no error"

# Uninstall so a second APK of the same package can be started in the same
# emulator session.
adb uninstall "$package"
