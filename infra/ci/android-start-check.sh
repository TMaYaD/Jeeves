#!/usr/bin/env bash
# Install an Android APK on the running emulator, start it, and fail unless the
# app is still alive afterwards.
#
# The code shrinker runs on release builds only, and until this script existed
# nothing ever started a release build: a build that died on launch reached
# testers while every check stayed green (see #1092 and #1138). Starting the
# app is the only check that sees what a shrinker fault does — inspecting the
# APK statically cannot tell that a removed constructor is reached at run time.
#
# The check is deliberately narrow: install, start through the launcher intent,
# wait a fixed settle window, then ask whether the process is still alive. It
# drives no screens and asserts nothing about the UI, so it cannot rot the way
# an on-device test tier did (#713).
#
# Usage: infra/ci/android-start-check.sh <apk-path> <package>
#   <apk-path>  path to the APK to install, relative to the current directory
#   <package>   application id to launch, and to look for in the crash buffer
#
# Exit status: 0 when the app is alive after the settle window, 1 when it died
# or crashed, 2 when called with the wrong number of arguments.
set -euo pipefail

if [ "$#" -ne 2 ]; then
  echo "usage: $0 <apk-path> <package>" >&2
  exit 2
fi

apk_path="$1"
package="$2"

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

# Clear the crash buffer right before the launch, so a crash that happened
# earlier — Play services crashes on some system images — is not read as ours.
adb logcat -b crash -c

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

echo "OK: ${package} is running (pid ${pid})"

# Uninstall so a second APK of the same package can be started in the same
# emulator session.
adb uninstall "$package"
