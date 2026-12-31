#!/usr/bin/env bash
# Tests for newer-android-build-shipped.sh, against a stub `gh`.
#
# The stub answers from JSON files and applies the script's own --jq filter to
# them with jq, so the filters are tested along with the decisions.
#
# Usage: ./test-newer-android-build-shipped.sh
set -uo pipefail

TESTS_DIR=$(cd -- "$(dirname -- "$0")" && pwd)
SCRIPT="${TESTS_DIR}/../newer-android-build-shipped.sh"

WORK=$(mktemp -d) || { echo "could not create a work directory" >&2; exit 1; }
trap 'rm -rf "${WORK}"' EXIT
FAILURES=0

start_case() { printf '\n%s\n' "$1"; rm -rf "${WORK}/api"; mkdir -p "${WORK}/api"
  printf '{"commit":{"committer":{"date":"2026-01-02T03:04:05Z"}}}' > "${WORK}/api/commit"; }
ok()  { printf '  ok   — %s\n' "$1"; }
bad() { printf '  FAIL — %s\n' "$1"; FAILURES=$((FAILURES + 1)); }

mkdir -p "${WORK}/bin" || exit 1
cat > "${WORK}/bin/gh" <<'STUB' || exit 1
#!/usr/bin/env bash
set -euo pipefail
[ "$1" = "api" ] || { echo "unexpected call: $*" >&2; exit 2; }
shift
paginate=no
if [ "$1" = "--paginate" ]; then paginate=yes; shift; fi
[ "$2" = "--jq" ] || { echo "unexpected call: $*" >&2; exit 2; }
case "$1" in
  */actions/workflows/cd-app.yml/runs\?*)
    answer=runs
    # Only runs since this commit are asked for: the whole history would cost a
    # comparison for every older run.
    [[ "$1" == *"&created=%3E%3D2026-01-02T03:04:05Z"* ]] || { echo "unbounded run list: $1" >&2; exit 2; }
    ;;
  */commits/this) answer=commit ;;
  */compare/*) answer="compare-${1##*...}" ;;
  */actions/runs/*/jobs\?*) answer="${1%/jobs*}"; answer="jobs-${answer##*/}" ;;
  *) echo "unexpected path: $1" >&2; exit 2 ;;
esac
[ -f "${STUB_API_DIR}/${answer}" ] || { echo "gh: Server Error (HTTP 500)" >&2; exit 1; }
jq -r "$3" "${STUB_API_DIR}/${answer}"
if [ "${paginate}" = yes ] && [ -f "${STUB_API_DIR}/${answer}.page2" ]; then
  jq -r "$3" "${STUB_API_DIR}/${answer}.page2"
fi
STUB
chmod +x "${WORK}/bin/gh" || exit 1

# runs <id>:<built>:<conclusion>[:<reported>]...
# <built> is the commit in the run's title; an empty one leaves the title bare.
# <reported> is the run's head_sha, which is <built> unless main moved on.
runs() {
  local entry id built conclusion reported title list=""
  for entry in "$@"; do
    IFS=: read -r id built conclusion reported <<<"${entry}"
    title="App CD${built:+ ${built}}"
    list="${list}${list:+,}{\"id\":${id},\"head_sha\":\"${reported:-${built}}\",\"display_title\":\"${title}\",\"conclusion\":\"${conclusion}\"}"
  done
  printf '{"workflow_runs":[%s]}' "${list}" > "${WORK}/api/runs"
}
relation() { printf '{"status":"%s"}' "$2" > "${WORK}/api/compare-$1"; }
distribution() {
  printf '{"jobs":[{"name":"Build Web","conclusion":"failure"},{"name":"Distribute Android (Firebase)","conclusion":"%s"}]}' \
    "$2" > "${WORK}/api/jobs-$1"
}

expect() { # expect <stale=true|stale=false|failure> <description>
  local output status=0
  output=$(PATH="${WORK}/bin:${PATH}" STUB_API_DIR="${WORK}/api" \
    "${SCRIPT}" owner/repo this 2>"${WORK}/stderr") || status=$?
  if [ "$1" = "failure" ]; then
    if [ "${status}" -ne 0 ] && [ -z "${output}" ]; then ok "$2"
    else bad "$2 (status ${status}, output '${output}')"; fi
  elif [ "${status}" -eq 0 ] && [ "${output}" = "$1" ]; then ok "$2"
  else bad "$2 (status ${status}, output '${output}'): $(cat "${WORK}/stderr")"; fi
}

start_case "a newer run that was green throughout"
runs 1:newer:success; relation newer ahead; distribution 1 success
expect stale=true "is a newer build that shipped"

start_case "a newer run that failed elsewhere but distributed"
runs 1:newer:failure; relation newer ahead; distribution 1 success
expect stale=true "still counts as shipped"

start_case "a newer run whose distribution failed"
runs 1:newer:failure; relation newer ahead; distribution 1 failure
expect stale=false "did not ship"

start_case "only older runs, this commit's own and a skipped one"
runs 1:older:success 2:this:success 3:newer:skipped; relation older behind
expect stale=false "none of them is a newer build"

start_case "a shipped build beyond the first page of runs"
runs 1:newer:success; mv "${WORK}/api/runs" "${WORK}/api/runs.page2"
runs 2:other:failure; relation other ahead; distribution 2 failure
relation newer ahead; distribution 1 success
expect stale=true "is still found"

start_case "a run that built an older commit and reports a newer one"
runs 1:older:success:newer; relation older behind; relation newer ahead; distribution 1 success
expect stale=false "is judged by what it built"

start_case "a run that built this same commit and reports a newer one"
runs 1:this:success:newer; relation newer ahead; distribution 1 success
expect stale=false "is not a newer build"

start_case "a run that built a newer commit and reports one newer still"
runs 1:newer:success:newest; relation newer ahead; distribution 1 success
expect stale=true "is found by the commit it built"

start_case "a run whose title records no built commit"
runs 1::success:newer; relation newer ahead; distribution 1 success
expect stale=false "is ignored"

start_case "the run title the script reads"
# shellcheck disable=SC2016 # the ${{ }} is GitHub's, not the shell's
if grep -qxF 'run-name: App CD ${{ github.event.workflow_run.head_sha || github.sha }}' \
  "${TESTS_DIR}/../../../.github/workflows/cd-app.yml"; then
  ok "is the one cd-app.yml gives its runs"
else
  bad "cd-app.yml does not put the built commit in the run title"
fi

start_case "this commit's date cannot be read"
runs 1:newer:success; relation newer ahead; distribution 1 success; rm "${WORK}/api/commit"
expect failure "fails the script"

start_case "no runs at all"
runs
expect stale=false "nothing shipped"

start_case "the run list cannot be read"
expect failure "fails the script"

start_case "a comparison cannot be read"
runs 1:newer:success
expect failure "fails the script"

start_case "a newer run's jobs cannot be read"
runs 1:newer:success; relation newer ahead
expect failure "fails the script"

echo
if [ "${FAILURES}" -eq 0 ]; then
  echo "All checks passed."
  exit 0
fi
echo "${FAILURES} check(s) failed."
exit 1
