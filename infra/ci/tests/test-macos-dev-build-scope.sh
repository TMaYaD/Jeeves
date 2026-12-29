#!/usr/bin/env bash
# Tests for macos-dev-build-scope.sh, against a stub `gh` and scratch git
# repositories.
#
# The stub answers from JSON pages and applies the script's own --jq filter to
# each with jq, as `gh api --paginate` does. The release texts come from
# app-release-notes.sh, so what is written and what is read cannot drift apart.
#
# Usage: ./test-macos-dev-build-scope.sh
set -uo pipefail

TESTS_DIR=$(cd -- "$(dirname -- "$0")" && pwd)
SCRIPT="${TESTS_DIR}/../macos-dev-build-scope.sh"
NOTES="${TESTS_DIR}/../app-release-notes.sh"

WORK=$(mktemp -d) || { echo "could not create a work directory" >&2; exit 1; }
trap 'rm -rf "${WORK}"' EXIT
FAILURES=0

ok()  { printf '  ok   — %s\n' "$1"; }
bad() { printf '  FAIL — %s\n' "$1"; FAILURES=$((FAILURES + 1)); }

mkdir -p "${WORK}/bin" || exit 1
cat > "${WORK}/bin/gh" <<'STUB' || exit 1
#!/usr/bin/env bash
set -euo pipefail
[ "$1 $2 $3 $4" = "api --paginate repos/owner/builds/releases?per_page=100 --jq" ] ||
  { echo "unexpected call: $*" >&2; exit 2; }
if [ -n "${STUB_HTTP_ERROR:-}" ]; then
  echo "gh: Something went wrong (HTTP ${STUB_HTTP_ERROR})" >&2
  exit 1
fi
for page in "${STUB_PAGES}"/page-*; do
  [ -f "${page}" ] || continue
  jq -r "$5" "${page}"
done
STUB
chmod +x "${WORK}/bin/gh" || exit 1

REPO=""
PAGES=""
SEQ=0

git_in() { git -C "${REPO}" "$@"; }

new_repo() { # new_repo <description>
  printf '\n%s\n' "$1"
  SEQ=$((SEQ + 1))
  REPO="${WORK}/repo-${SEQ}"
  PAGES="${WORK}/pages-${SEQ}"
  mkdir -p "${PAGES}"
  git init -q -b main "${REPO}" || exit 1
  git_in config user.email tests@example.invalid
  git_in config user.name 'Scope Tests'
  git_in config commit.gpgsign false
  commit app/lib/main.dart
}

commit() { # commit <path>...
  local path
  for path in "$@"; do
    mkdir -p "${REPO}/$(dirname "${path}")"
    echo "change ${SEQ} ${RANDOM}" >> "${REPO}/${path}"
  done
  git_in add -A && git_in commit -q -m "change $*" || exit 1
}

head_sha() { git_in rev-parse HEAD; }

# A release as GitHub lists it. <page> <commit> [<asset>] [<draft>] [<body>]
release() {
  local page="$1" commit="$2" asset="${3:-jeeves-macos-1.0.0-1.zip}" draft="${4:-false}" body
  if [ "$#" -ge 5 ]; then
    body="$5"
  else
    local here
    here=$(git_in symbolic-ref --short HEAD)
    git_in checkout -q "${commit}" || exit 1
    body=$(cd "${REPO}" && "${NOTES}" owner/source 1.0.0 1) || exit 1
    git_in checkout -q "${here}" || exit 1
  fi
  local file="${PAGES}/page-${page}"
  [ -f "${file}" ] || echo '[]' > "${file}"
  jq --arg body "${body}" --arg asset "${asset}" --argjson draft "${draft}" \
    '. + [{draft: $draft, body: $body, assets: [{name: $asset}]}]' "${file}" > "${file}.new" &&
    mv "${file}.new" "${file}" || exit 1
}

run_scope() {
  status=0
  output=$(cd "${REPO}" && PATH="${WORK}/bin:${PATH}" STUB_PAGES="${PAGES}" \
    STUB_HTTP_ERROR="${HTTP_ERROR:-}" "${SCRIPT}" owner/source owner/builds 2>"${WORK}/stderr") || status=$?
}

expect() { # expect <true|false> <previous-commit> <description>
  run_scope
  local build previous
  build=$(printf '%s\n' "${output}" | sed -n 's/^build=//p')
  previous=$(printf '%s\n' "${output}" | sed -n 's/^previous_commit=//p')
  if [ "${status}" -eq 0 ] && [ "${build}" = "$1" ] && [ "${previous}" = "$2" ]; then ok "$3"
  else bad "$3 (status ${status}, output '${output}'): $(cat "${WORK}/stderr")"; fi
}

# ----- Reading the releases ---------------------------------------------------

new_repo "no development repository yet"
HTTP_ERROR=404 expect true "" "build"

new_repo "GitHub cannot be asked"
HTTP_ERROR=500 run_scope
if [ "${status}" -ne 0 ] && [ -z "${output}" ]; then ok "the script fails"
else bad "status ${status}, output '${output}'"; fi

new_repo "a newer build on the second page"
base=$(head_sha); release 1 "${base}"
commit app/lib/a.dart; middle=$(head_sha)
commit app/lib/b.dart; release 2 "$(head_sha)"
git_in checkout -q "${middle}"
expect false "${base}" "is found"

new_repo "releases that are not Mac builds of this commit"
base=$(head_sha)
release 1 "${base}" jeeves-macos-1.zip true
release 1 "${base}" jeeves-linux-1.tar.gz
release 1 "${base}" jeeves-macos-1.zip false ""
release 1 "${base}" jeeves-macos-1.zip false "Notes
Commit: owner/source@${base}"
release 1 "${base}" jeeves-macos-1.zip false "Commit: owner/other@${base}"
release 1 "${base}" jeeves-macos-1.zip false "Commit: owner/source@0000000000000000000000000000000000000000"
expect true "" "a draft, no Mac file, no text, a commit line lower down, another repository and an unknown commit are ignored"

new_repo "a release text edited in the browser"
base=$(head_sha)
release 1 "${base}" jeeves-macos-1.zip false "Commit: owner/source@${base}"$'\r\n'"Notes"
expect false "${base}" "still names its commit"

# ----- Deciding ---------------------------------------------------------------

new_repo "nothing published"
expect true "" "build"

new_repo "this commit is published"
base=$(head_sha); release 1 "${base}"
expect false "${base}" "skip"

new_repo "a newer build is published"
base=$(head_sha); commit app/lib/a.dart; release 1 "$(head_sha)"
git_in checkout -q "${base}"
expect false "" "skip"

# changed <true|false> <description> <path>...
changed() {
  local build="$1" description="$2" base
  shift 2
  new_repo "${description}"
  base=$(head_sha); release 1 "${base}"
  commit "$@"
  expect "${build}" "${base}" "build=${build}"
}

changed false "Android only" app/android/app/build.gradle
changed false "docs, backend and repository files only" docs/a.md backend/app/a.py README.md \
  app/test/a_test.dart app/integration_test/a_test.dart app/web/index.html spec/a tools/a \
  infra/ci/publish-app-release.sh .github/workflows/flutter-ci.yml .githooks/pre-commit
changed true "shared Dart" app/lib/a.dart
changed true "Android and shared Dart" app/android/a app/lib/a.dart
changed true "a path the list does not name" something/new
changed true "a file at the root that is not Markdown" Makefile
changed true "Markdown inside the app" app/README.md
changed true "a Mac script" infra/ci/macos-release-build.sh
changed true "the App CD workflow" .github/workflows/cd-app.yml

new_repo "a file moved out of the app's code"
commit app/lib/moved.dart; base=$(head_sha); release 1 "${base}"
mkdir -p "${REPO}/app/test"
git_in mv app/lib/moved.dart app/test/moved.dart
git_in commit -q -m move
expect true "${base}" "build"

new_repo "a Mac change and then an Android one, with no build between"
base=$(head_sha); release 1 "${base}"
commit app/lib/a.dart
commit app/android/a
expect true "${base}" "build"

new_repo "several published builds"
release 1 "$(head_sha)"
commit app/lib/a.dart; nearest=$(head_sha); release 1 "${nearest}"
commit app/android/a
expect false "${nearest}" "the nearest one is compared with"

echo
if [ "${FAILURES}" -eq 0 ]; then
  echo "All checks passed."
  exit 0
fi
echo "${FAILURES} check(s) failed."
exit 1
