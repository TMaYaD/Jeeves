#!/usr/bin/env bash
# Tests for app-release-notes.sh, in a scratch git repository.
#
# Usage: ./test-app-release-notes.sh
set -uo pipefail

TESTS_DIR=$(cd -- "$(dirname -- "$0")" && pwd)
SCRIPT="${TESTS_DIR}/../app-release-notes.sh"

WORK=$(mktemp -d) || { echo "could not create a work directory" >&2; exit 1; }
trap 'rm -rf "${WORK}"' EXIT
FAILURES=0

start_case() { printf '\n%s\n' "$1"; }
ok()  { printf '  ok   — %s\n' "$1"; }
bad() { printf '  FAIL — %s\n' "$1"; FAILURES=$((FAILURES + 1)); }

# Text with everything a shell or GitHub would act on, and a commit line of its
# own that must not be taken for the release's.
# shellcheck disable=SC2016 # nothing in it is to expand.
MESSAGE='fix: keep `backticks`, $(echo run) and "quotes" (#123)

Thanks @someone
Commit: other/repo@0000000000000000000000000000000000000000'

REPO="${WORK}/repo"
git init -q -b main "${REPO}" || exit 1
git -C "${REPO}" -c user.name=t -c user.email=t@example.invalid -c commit.gpgsign=false \
  commit -q --allow-empty -m "${MESSAGE}" || exit 1
SHA=$(git -C "${REPO}" rev-parse HEAD) || exit 1

notes() { (cd "${REPO}" && "${SCRIPT}" "$@"); }

start_case "the text for a commit"
output=$(notes owner/repo 1.0.0-alpha.7 593 v1.0.0-alpha.6) || bad "the script failed"
if [ "$(printf '%s\n' "${output}" | head -1)" = "Commit: owner/repo@${SHA}" ]; then
  ok "the first line names the commit"
else bad "the first line is: $(printf '%s\n' "${output}" | head -1)"; fi
indented=$(printf '%s\n' "${MESSAGE}" | sed 's/^/    /')
if [[ "${output}" == *"${indented}"* ]]; then ok "the message is indented and otherwise unchanged"
else bad "the message is not there as written: ${output}"; fi
if [[ "${output}" == *"Version 1.0.0-alpha.7, build 593"* ]]; then ok "it states the version and build"
else bad "no version and build"; fi
if [[ "${output}" == *"https://github.com/owner/repo/compare/v1.0.0-alpha.6...${SHA}"* ]]; then
  ok "it links the changes since the previous build"
else bad "no compare link"; fi
if [[ "${output}" == *"Open Anyway"* && "${output}" == *"Always Allow"* ]]; then
  ok "it says how to open and update the Mac app"
else bad "no Mac steps"; fi

start_case "with no previous build"
for previous in "" none; do
  if [ "${previous}" = "none" ]; then output=$(notes owner/repo 1.0.0 1) || bad "the script failed (${previous})"
  else output=$(notes owner/repo 1.0.0 1 "") || bad "the script failed (empty)"; fi
  if [[ "${output}" != *"/compare/"* ]]; then ok "there is no compare link (${previous:-empty})"
  else bad "a compare link appeared (${previous:-empty})"; fi
done

start_case "called wrongly"
if notes owner/repo 1.0.0 >/dev/null 2>&1; then bad "too few arguments were accepted"
else ok "too few arguments are refused"; fi

echo
if [ "${FAILURES}" -eq 0 ]; then
  echo "All checks passed."
  exit 0
fi
echo "${FAILURES} check(s) failed."
exit 1
