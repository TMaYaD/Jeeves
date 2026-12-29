#!/usr/bin/env bash
# Decide whether the commit checked out here needs a Mac development build.
#
# It compares with the builds already published, not with the previous commit,
# so a Mac build that failed is made up by the next run. When in doubt, build.
#
# Run it in a checkout with the full history.
#
# Usage: infra/ci/macos-dev-build-scope.sh <source-owner/repo> <builds-owner/repo>
#
# Prints build=true|false, previous_commit=<the nearest published ancestor, or
# nothing> and reason=<text>. Exits non-zero when GitHub cannot be asked, and 2
# when called wrongly.
#
# Written for the bash 3.2 that macOS ships.
set -euo pipefail

if [ "$#" -ne 2 ]; then
  echo "usage: $0 <source-owner/repo> <builds-owner/repo>" >&2
  exit 2
fi
source_repository="$1"
builds_repository="$2"

work_dir="$(mktemp -d)"
trap 'rm -rf "$work_dir"' EXIT

# The first line of the text of every published release that holds a Mac build.
# GitHub gives releases of one commit the same date, so nothing here relies on
# their order.
if ! gh api --paginate "repos/${builds_repository}/releases?per_page=100" \
  --jq '.[] | select(.draft | not) | select(any(.assets[]; .name | startswith("jeeves-macos-"))) | (.body // "") | split("\n") | .[0] // ""' \
  >"$work_dir/lines" 2>"$work_dir/error"; then
  # No repository yet is no builds yet. Anything else is not an answer.
  if ! grep -q 'HTTP 404' "$work_dir/error"; then
    cat "$work_dir/error" >&2
    exit 1
  fi
  : >"$work_dir/lines"
fi

head_commit="$(git rev-parse HEAD)"
prefix="Commit: ${source_repository}@"
this_is_published=""
newer_commit=""
previous_commit=""
previous_distance=""
while IFS= read -r line; do
  line="${line%$'\r'}"
  commit="${line#"$prefix"}"
  if [ "$commit" = "$line" ] || ! [[ "$commit" =~ ^[0-9a-f]{40}$ ]]; then
    echo "::warning::Ignoring a Mac build whose text does not start with the commit it was made from" >&2
    continue
  fi
  if ! git cat-file -e "${commit}^{commit}" 2>/dev/null; then
    echo "::warning::Ignoring a Mac build of ${commit}, which is not in this repository" >&2
    continue
  fi
  if [ "$commit" = "$head_commit" ]; then
    this_is_published=yes
    previous_commit="$commit"
    previous_distance=0
  elif git merge-base --is-ancestor "$head_commit" "$commit"; then
    newer_commit="$commit"
  elif git merge-base --is-ancestor "$commit" "$head_commit"; then
    distance="$(git rev-list --count "${commit}..${head_commit}")"
    if [ -z "$previous_distance" ] || [ "$distance" -lt "$previous_distance" ]; then
      previous_commit="$commit"
      previous_distance="$distance"
    fi
  fi
done <"$work_dir/lines"

decide() { # decide <true|false> <reason>
  printf 'build=%s\nprevious_commit=%s\nreason=%s\n' "$1" "$previous_commit" "$2"
  exit 0
}

[ -z "$this_is_published" ] || decide false "${head_commit} is already published"
[ -z "$newer_commit" ] || decide false "${newer_commit}, which is newer, is already published"
[ -n "$previous_commit" ] || decide true "no published build comes before ${head_commit}"

# Renames are listed as a removal and an addition, so that a file moved out of
# the app's code still counts.
git -c core.quotePath=false diff --name-only --no-renames "$previous_commit" "$head_commit" >"$work_dir/files"
while IFS= read -r file; do
  case "$file" in
    infra/ci/macos-* | .github/workflows/cd-app.yml) ;;
    app/android/* | app/web/* | app/test/* | app/integration_test/*) continue ;;
    backend/* | docs/* | spec/* | tools/* | infra/* | .github/* | .githooks/*) continue ;;
    */*) ;;
    *.md) continue ;;
    *) ;;
  esac
  decide true "${file} changed since ${previous_commit}"
done <"$work_dir/files"
decide false "nothing that can affect the Mac app changed since ${previous_commit}"
