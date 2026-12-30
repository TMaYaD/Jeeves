#!/usr/bin/env bash
# Say whether a newer main commit's Android build has already reached testers,
# so that an App CD run finishing late does not send them an older one.
#
# A run counts by its distribution job, not by how the whole run ended: another
# job can fail a run whose Android build shipped.
#
# Usage: infra/ci/newer-android-build-shipped.sh <owner/repo> <sha>
# Prints stale=true or stale=false. Exits non-zero when GitHub cannot be asked,
# and 2 when called wrongly.
set -euo pipefail

if [ "$#" -ne 2 ]; then
  echo "usage: $0 <owner/repo> <sha>" >&2
  exit 2
fi
repository="$1"
this_sha="$2"

# A run for a newer commit cannot be older than this commit, so only the runs
# since then are listed, and all of them: failed and skipped ones would
# otherwise push a shipped build off the first page.
# A run's head_sha is main's head when it was triggered, not what it built, so
# the built commit is read from the title cd-app.yml gives the run. A run whose
# title has none is ignored.
since="$(gh api "repos/${repository}/commits/${this_sha}" --jq .commit.committer.date)"
runs="$(gh api --paginate "repos/${repository}/actions/workflows/cd-app.yml/runs?event=workflow_run&branch=main&per_page=100&created=%3E%3D${since}" \
  --jq '.workflow_runs[] | select(.conclusion != "skipped") | select(.display_title | startswith("App CD ")) | "\(.id) \(.display_title | ltrimstr("App CD "))"')"

while read -r run_id built_sha; do
  [ -n "$run_id" ] || continue
  [ "$built_sha" != "$this_sha" ] || continue
  relation="$(gh api "repos/${repository}/compare/${this_sha}...${built_sha}" --jq .status)"
  [ "$relation" = "ahead" ] || continue
  distributed="$(gh api "repos/${repository}/actions/runs/${run_id}/jobs?per_page=100" \
    --jq '[.jobs[] | select(.name == "Distribute Android (Firebase)" and .conclusion == "success")] | length')"
  if [ "$distributed" != "0" ]; then
    echo "::notice::Skipping distribution: ${built_sha} is newer than ${this_sha} and already shipped" >&2
    echo "stale=true"
    exit 0
  fi
done <<<"$runs"
echo "stale=false"
