#!/usr/bin/env bash
# Tests for publish-app-release.sh, against a stub `gh` that records its calls.
#
# Usage: ./test-publish-app-release.sh
set -uo pipefail

TESTS_DIR=$(cd -- "$(dirname -- "$0")" && pwd)
SCRIPT="${TESTS_DIR}/../publish-app-release.sh"

WORK=$(mktemp -d) || { echo "could not create a work directory" >&2; exit 1; }
trap 'rm -rf "${WORK}"' EXIT
FAILURES=0

start_case() { printf '\n%s\n' "$1"; : > "${WORK}/calls"; }
ok()  { printf '  ok   — %s\n' "$1"; }
bad() { printf '  FAIL — %s\n' "$1"; FAILURES=$((FAILURES + 1)); }

# STUB_RELEASE is what exists for the tag: published, draft or none.
mkdir -p "${WORK}/bin" || exit 1
cat > "${WORK}/bin/gh" <<'STUB' || exit 1
#!/usr/bin/env bash
set -euo pipefail
printf '%s\n' "$*" >> "${STUB_CALLS}"
case "$1 $2" in
  "release view")
    case "${STUB_RELEASE}" in
      published) echo false ;;
      draft) echo true ;;
      *) echo "release not found" >&2; exit 1 ;;
    esac
    ;;
  "release delete") ;;
  "release create")
    if [ -n "${STUB_CREATE_FAILS:-}" ]; then
      echo "HTTP 403: Resource not accessible by personal access token" >&2
      exit 1
    fi
    ;;
  *) echo "unexpected call: $*" >&2; exit 2 ;;
esac
STUB
chmod +x "${WORK}/bin/gh" || exit 1

publish() { # publish <existing release> [<create fails>]
  status=0
  PATH="${WORK}/bin:${PATH}" STUB_CALLS="${WORK}/calls" STUB_RELEASE="$1" STUB_CREATE_FAILS="${2:-}" \
    "${SCRIPT}" owner/repo v1.0.0 --title 'Jeeves 1.0.0 (5)' app.zip >"${WORK}/output" 2>&1 || status=$?
}

expect_calls() { # expect_calls <description> <call>...
  local description="$1" expected
  shift
  expected=$(printf '%s\n' "$@")
  if [ "${status}" -eq 0 ] && [ "$(cat "${WORK}/calls")" = "${expected}" ]; then ok "${description}"
  else bad "${description} (status ${status}): $(cat "${WORK}/calls" "${WORK}/output")"; fi
}

view='release view v1.0.0 --repo owner/repo --json isDraft --jq .isDraft'
delete='release delete v1.0.0 --repo owner/repo --yes'
create='release create v1.0.0 --repo owner/repo --title Jeeves 1.0.0 (5) app.zip'

start_case "a published release"
publish published
expect_calls "is left alone" "${view}"

start_case "a draft left by an interrupted publish"
publish draft
expect_calls "is deleted and made again" "${view}" "${delete}" "${create}"

start_case "no release"
publish none
expect_calls "is created" "${view}" "${create}"

start_case "GitHub refuses to create it"
publish none yes
if [ "${status}" -ne 0 ] && grep -q 'HTTP 403' "${WORK}/output"; then
  ok "the script fails and shows what gh said"
else bad "status ${status}: $(cat "${WORK}/output")"; fi

echo
if [ "${FAILURES}" -eq 0 ]; then
  echo "All checks passed."
  exit 0
fi
echo "${FAILURES} check(s) failed."
exit 1
