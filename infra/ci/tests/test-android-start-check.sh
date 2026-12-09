#!/usr/bin/env bash
# Tests for android-start-check.sh, against a stub `adb`.
#
# The script decides between "the app started" and "the app died" from two
# facts: whether the package has a process, and whether the crash buffer
# names the package. Both are exercised here, and the crash buffer is
# exercised at the sizes that matter: a crash loop writes thousands of
# traces, so the buffer is far bigger than a pipe buffer. Reading it through
# a pipeline (`printf ... | grep -q`) loses exactly that case — `grep -q`
# stops at the first match, the writer dies of SIGPIPE, and under `pipefail`
# the pipeline reports the death as "no match", so a crashing build passes.
#
# The real emulator is exercised by the "Android Gradle Build" check; these
# tests cover the script's decisions, quickly.
#
# Usage: ./test-android-start-check.sh
set -uo pipefail

TESTS_DIR=$(cd -- "$(dirname -- "$0")" && pwd)
SCRIPT="${TESTS_DIR}/../android-start-check.sh"
PACKAGE='loonyb.in.jeeves'

WORK=$(mktemp -d) || { echo "could not create a work directory" >&2; exit 1; }
trap 'rm -rf "${WORK}"' EXIT
FAILURES=0

# Setup must fail loudly. If the stub `adb` cannot be written or made
# executable, a later run of the check would pick a real `adb` off the host
# PATH and talk to a real device — and the tests would quietly stop testing
# anything. The test phase below keeps its own expected nonzero results, so
# this is the only place that aborts.
must_succeed() { # must_succeed <command...>
  if ! "$@"; then
    echo "setup failed: $*" >&2
    exit 1
  fi
}

start_case() { printf '\n%s\n' "$1"; }
ok()  { printf '  ok   — %s\n' "$1"; }
bad() { printf '  FAIL — %s\n' "$1"; FAILURES=$((FAILURES + 1)); }

# Run the real script, with the settle window shortened so the tests do not
# spend 20 seconds each. If the substitution does not happen the tests would
# still pass, only slowly — so fail loudly instead.
START_CHECK="${WORK}/android-start-check.sh"
if ! sed 's/^start_settle_seconds=.*/start_settle_seconds=0/' "${SCRIPT}" > "${START_CHECK}"; then
  echo "could not copy ${SCRIPT} into the work directory" >&2
  exit 1
fi
must_succeed chmod +x "${START_CHECK}"
if ! grep -q '^start_settle_seconds=0$' "${START_CHECK}"; then
  echo "could not shorten the settle window in ${SCRIPT}" >&2
  exit 1
fi

# The stub answers the questions the script asks. STUB_PID is the
# package's process id (empty when the app has died); STUB_CRASH_FILE is the
# crash buffer; STUB_CRASH_READ_FAILS makes reading the crash buffer fail;
# STUB_RESUMED_ACTIVITY is the activity that is on top when the settle window
# ends (empty when the app is stuck behind a system dialog that holds no
# activity of its own); STUB_GRANT_FAILS makes the permission grant fail.
# Every call is appended to STUB_ADB_LOG, so the tests can check the order of
# the calls and not only their results.
must_succeed mkdir -p "${WORK}/bin"
if ! cat > "${WORK}/bin/adb" <<'STUB'
#!/usr/bin/env bash
set -uo pipefail
printf '%s\n' "${*}" >> "${STUB_ADB_LOG:-/dev/null}"
command="${1:-}"
shift || true
case "${command}" in
  install|uninstall)
    exit 0
    ;;
  logcat)
    if [ "${1:-}" = "-b" ] && [ "${2:-}" = "crash" ] && [ "${3:-}" = "-d" ]; then
      if [ -n "${STUB_CRASH_READ_FAILS:-}" ]; then
        echo 'adb: cannot open the crash buffer' >&2
        exit 1
      fi
      cat "${STUB_CRASH_FILE:-/dev/null}"
    fi
    case "${*}" in
      *threadtime*)
        # The fallback read of the app's log, on images without --pid.
        if [ -n "${STUB_APP_LOG_FALLBACK_READ_FAILS:-}" ]; then
          echo 'adb: cannot read the log' >&2
          exit 1
        fi
        cat "${STUB_APP_LOG_FALLBACK:-/dev/null}"
        exit 0
        ;;
    esac
    for argument in "$@"; do
      case "${argument}" in
        --pid=*)
          # The app's own log: what the engine wrote while it was running.
          if [ -n "${STUB_APP_LOG_PID_READ_FAILS:-}" ]; then
            echo 'adb: unknown option --pid' >&2
            exit 1
          fi
          cat "${STUB_APP_LOG:-/dev/null}"
          exit 0
          ;;
      esac
    done
    exit 0
    ;;
  shell)
    case "${1:-}" in
      pidof) printf '%s' "${STUB_PID:-}" ;;
      monkey) ;;
      pm)
        if [ "${2:-}" = "grant" ] && [ -n "${STUB_GRANT_FAILS:-}" ]; then
          echo 'Operation not allowed: java.lang.SecurityException' >&2
          exit 1
        fi
        ;;
      dumpsys)
        if [ -n "${STUB_RESUMED_ACTIVITY:-}" ]; then
          printf '  topResumedActivity=ActivityRecord{8a2b u0 %s t42}\n' "${STUB_RESUMED_ACTIVITY}"
        fi
        ;;
    esac
    exit 0
    ;;
esac
exit 0
STUB
then
  echo "could not write the stub adb" >&2
  exit 1
fi
must_succeed chmod +x "${WORK}/bin/adb"
export PATH="${WORK}/bin:${PATH}"

APK="${WORK}/app.apk"
: > "${APK}"

EMPTY_CRASH="${WORK}/crash-empty.txt"
: > "${EMPTY_CRASH}"

# A crash buffer that names our package on its first line, followed by noise.
CRASH_OURS_SMALL="${WORK}/crash-ours-small.txt"
printf 'E AndroidRuntime: Process: %s, PID: 3310\n' "${PACKAGE}" > "${CRASH_OURS_SMALL}"

# The app's own log, as the Flutter engine writes it: a Dart error that
# nothing ever answers leaves the process alive and its activity resumed.
APP_LOG_FAULT="${WORK}/app-log-fault.txt"
printf '12-09 19:14:34.663  4695  4695 E flutter : [ERROR:flutter/runtime/dart_vm_initializer.cc(40)] Unhandled Exception: Bad state: deliberate start-up fault after requestPermissions()\n' > "${APP_LOG_FAULT}"

# The whole buffer as the fallback read sees it, in the threadtime format:
# the process id is the third field.
APP_LOG_FALLBACK_FAULT="${WORK}/app-log-fallback-fault.txt"
printf '12-09 19:14:34.663  1234  1234 E flutter : [ERROR:flutter/runtime/dart_vm_initializer.cc(40)] Unhandled Exception: Bad state: deliberate start-up fault after requestPermissions()\n' > "${APP_LOG_FALLBACK_FAULT}"

# A log with nothing wrong in it.
APP_LOG_CLEAN="${WORK}/app-log-clean.txt"
printf '12-09 19:14:34.663  4695  4695 I flutter : The Dart VM service is listening on http://127.0.0.1:1234/\n' > "${APP_LOG_CLEAN}"

# 94 KB is over a pipe buffer (64 KB on the Linux runners), so a reader that
# stops at the first match kills the writer mid-write. That is the case the
# shell match removes.
CRASH_OURS_PIPE="${WORK}/crash-ours-pipe.txt"
{
  printf 'E AndroidRuntime: Process: %s, PID: 3310\n' "${PACKAGE}"
  head -c 94000 /dev/zero | tr '\0' 'x'
  printf '\n'
} > "${CRASH_OURS_PIPE}"

# The same, but far bigger: a crash loop writes megabytes.
CRASH_OURS_BIG="${WORK}/crash-ours-big.txt"
{
  printf 'E AndroidRuntime: Process: %s, PID: 3310\n' "${PACKAGE}"
  head -c 2000000 /dev/zero | tr '\0' 'x'
  printf '\n'
} > "${CRASH_OURS_BIG}"

# A big buffer that does not name our package: Play services crash on some
# system images, and that is not our fault.
CRASH_OTHER_BIG="${WORK}/crash-other-big.txt"
{
  printf 'E AndroidRuntime: Process: com.example.other, PID: 1\n'
  head -c 2000000 /dev/zero | tr '\0' 'x'
  printf '\n'
} > "${CRASH_OTHER_BIG}"

RC=0
OUT=''
run_check() { # run_check <apk> [activity] -> sets RC and OUT
  if [ "$#" -ge 2 ]; then
    OUT=$("${START_CHECK}" "$1" "${PACKAGE}" "$2" 2>&1)
  else
    OUT=$("${START_CHECK}" "$1" "${PACKAGE}" 2>&1)
  fi
  RC=$?
}

# The resumed activity the stub reports. The app's own activity is the
# default: the cases below say so explicitly when they mean something else.
export STUB_RESUMED_ACTIVITY="${PACKAGE}/.MainActivity"

# The order of the adb calls, one per line.
ADB_LOG="${WORK}/adb-calls.log"
: > "${ADB_LOG}"
export STUB_ADB_LOG="${ADB_LOG}"

expect_rc() { # expect_rc <expected> <description>
  if [ "${RC}" -eq "$1" ]; then ok "$2 (exit ${RC})"
  else bad "$2: expected exit $1, got ${RC}: ${OUT}"; fi
}

expect_says() { # expect_says <text> <description>
  case "${OUT}" in
    *"$1"*) ok "$2" ;;
    *) bad "$2: output does not mention '$1': ${OUT}" ;;
  esac
}

start_case "the app is alive and the crash buffer is empty"
export STUB_PID=1234 STUB_CRASH_FILE="${EMPTY_CRASH}"
run_check "${APK}"
expect_rc 0 "healthy build passes"
expect_says "is running" "reports the pid"

start_case "the app is alive and a big crash buffer names another package"
export STUB_PID=1234 STUB_CRASH_FILE="${CRASH_OTHER_BIG}"
run_check "${APK}"
expect_rc 0 "another app's crash does not fail the check"

start_case "the app has no process"
export STUB_PID='' STUB_CRASH_FILE="${EMPTY_CRASH}"
run_check "${APK}"
expect_rc 1 "a dead process fails the check"
expect_says "No process is running" "says the process is gone"

start_case "the app is alive and the crash buffer names it"
export STUB_PID=1234 STUB_CRASH_FILE="${CRASH_OURS_SMALL}"
run_check "${APK}"
expect_rc 1 "a crash in the buffer fails the check"
expect_says "crash buffer names" "says the crash buffer names the package"

start_case "the app is alive and a crash buffer over a pipe buffer names it"
export STUB_PID=1234 STUB_CRASH_FILE="${CRASH_OURS_PIPE}"
run_check "${APK}"
expect_rc 1 "a big crash buffer fails the check"

start_case "the app is alive and a much bigger crash buffer names it"
export STUB_PID=1234 STUB_CRASH_FILE="${CRASH_OURS_BIG}"
run_check "${APK}"
expect_rc 1 "a very big crash buffer fails the check"

start_case "the crash buffer cannot be read"
export STUB_PID=1234 STUB_CRASH_FILE="${EMPTY_CRASH}" STUB_CRASH_READ_FAILS=1
run_check "${APK}"
expect_rc 1 "an unreadable crash buffer fails the check"
expect_says "Could not read the crash buffer" "says the crash buffer could not be read"
unset STUB_CRASH_READ_FAILS

start_case "the notification permission is granted before the launch"
: > "${ADB_LOG}"
export STUB_PID=1234 STUB_CRASH_FILE="${EMPTY_CRASH}"
run_check "${APK}"
expect_rc 0 "the app starts"
grant_line="$(grep -n 'pm grant' "${ADB_LOG}" | head -n1 || true)"
launch_line="$(grep -n 'monkey' "${ADB_LOG}" | head -n1 || true)"
if [ -z "${grant_line}" ]; then
  bad "the permission is granted: no 'pm grant' call was made"
elif [ -z "${launch_line}" ]; then
  bad "the permission is granted: the app was never launched"
elif [ "${grant_line%%:*}" -gt "${launch_line%%:*}" ]; then
  bad "the permission is granted: the grant came after the launch"
else
  ok "the permission is granted before the launch"
fi
expect_says "android.permission.POST_NOTIFICATIONS" "says which permission it granted"

start_case "the app is alive but a system dialog is on top"
export STUB_PID=1234 STUB_CRASH_FILE="${EMPTY_CRASH}"
export STUB_RESUMED_ACTIVITY='com.android.permissioncontroller.permission.ui/.GrantPermissionsActivity'
run_check "${APK}"
expect_rc 1 "a dialog on top fails the check"
expect_says "Resumed activity: com.android.permissioncontroller.permission.ui/.GrantPermissionsActivity" "says what was resumed instead"

start_case "the app is alive and no activity could be read"
export STUB_PID=1234 STUB_CRASH_FILE="${EMPTY_CRASH}"
export STUB_RESUMED_ACTIVITY=''
run_check "${APK}"
expect_rc 1 "an unreadable resumed activity fails the check"
expect_says "none could be read" "says that no resumed activity could be read"

start_case "the app is alive and its own activity is resumed"
export STUB_PID=1234 STUB_CRASH_FILE="${EMPTY_CRASH}"
export STUB_RESUMED_ACTIVITY="${PACKAGE}.MainActivity"
run_check "${APK}"
expect_rc 0 "the defensive long spelling of the activity passes"
expect_says "is resumed" "says the activity is resumed"

start_case "the activity is named on the command line"
export STUB_PID=1234 STUB_CRASH_FILE="${EMPTY_CRASH}"
export STUB_RESUMED_ACTIVITY="${PACKAGE}/.SecondActivity"
run_check "${APK}" 'SecondActivity'
expect_rc 0 "the named activity is the one that has to be resumed"
export STUB_RESUMED_ACTIVITY="${PACKAGE}/.MainActivity"

start_case "the app logged an unhandled exception during the start-up"
export STUB_PID=1234 STUB_CRASH_FILE="${EMPTY_CRASH}"
export STUB_RESUMED_ACTIVITY="${PACKAGE}/.MainActivity" STUB_APP_LOG="${APP_LOG_FAULT}"
run_check "${APK}"
expect_rc 1 "an unhandled exception fails the check"
expect_says "unhandled exception" "says the start-up raised an error"
expect_says "deliberate start-up fault" "prints the error"

start_case "the app logged nothing but its own noise"
export STUB_PID=1234 STUB_CRASH_FILE="${EMPTY_CRASH}"
export STUB_RESUMED_ACTIVITY="${PACKAGE}/.MainActivity" STUB_APP_LOG="${APP_LOG_CLEAN}"
run_check "${APK}"
expect_rc 0 "a clean log passes"

start_case "the app log cannot be read"
export STUB_PID=1234 STUB_CRASH_FILE="${EMPTY_CRASH}"
export STUB_RESUMED_ACTIVITY="${PACKAGE}/.MainActivity"
export STUB_APP_LOG_PID_READ_FAILS=1 STUB_APP_LOG_FALLBACK_READ_FAILS=1
run_check "${APK}"
expect_rc 1 "an unreadable app log fails the check"
expect_says "Could not read the app log" "says the app log could not be read"
unset STUB_APP_LOG_PID_READ_FAILS STUB_APP_LOG_FALLBACK_READ_FAILS

start_case "the app log is read without --pid and shows an unhandled exception"
export STUB_PID=1234 STUB_CRASH_FILE="${EMPTY_CRASH}"
export STUB_RESUMED_ACTIVITY="${PACKAGE}/.MainActivity"
export STUB_APP_LOG_PID_READ_FAILS=1 STUB_APP_LOG_FALLBACK="${APP_LOG_FALLBACK_FAULT}"
run_check "${APK}"
expect_rc 1 "an unhandled exception in the fallback read fails the check"
expect_says "unhandled exception" "says the start-up raised an error"
unset STUB_APP_LOG_PID_READ_FAILS STUB_APP_LOG_FALLBACK

start_case "the permission cannot be granted"
export STUB_PID=1234 STUB_CRASH_FILE="${EMPTY_CRASH}"
export STUB_RESUMED_ACTIVITY="${PACKAGE}/.MainActivity" STUB_GRANT_FAILS=1
run_check "${APK}"
expect_rc 0 "a failed grant alone does not fail the check"
expect_says "Could not grant" "says the grant failed"
unset STUB_GRANT_FAILS

start_case "called with the wrong number of arguments"
OUT=$("${START_CHECK}" "${APK}" 2>&1); RC=$?
expect_rc 2 "wrong arguments exit 2"

start_case "the APK does not exist"
export STUB_PID=1234 STUB_CRASH_FILE="${EMPTY_CRASH}"
run_check "${WORK}/missing.apk"
expect_rc 1 "a missing APK fails the check"

echo
if [ "${FAILURES}" -eq 0 ]; then echo "All checks passed."; exit 0; fi
echo "${FAILURES} check(s) failed."
exit 1
