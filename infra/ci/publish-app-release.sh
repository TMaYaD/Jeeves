#!/usr/bin/env bash
# Publish an app release once.
#
# Two runs can select the same tag, and a run can be repeated: the first to
# publish wins and the others do nothing. A draft is an interrupted publish (gh
# makes a draft before it uploads the files), so it is deleted, keeping the tag,
# and made again.
#
# Usage: infra/ci/publish-app-release.sh <owner/repo> <tag> [<argument of gh release create>...]
#
# Exit status: 0 when the release is published, now or before; gh's own when it
# could not be; 2 when called wrongly.
set -euo pipefail

if [ "$#" -lt 2 ]; then
  echo "usage: $0 <owner/repo> <tag> [<argument of gh release create>...]" >&2
  exit 2
fi
repository="$1"
tag="$2"
shift 2

# A release that cannot be looked up is treated as absent: creating it then
# fails with gh's own account of what is wrong.
if is_draft="$(gh release view "$tag" --repo "$repository" --json isDraft --jq .isDraft 2>/dev/null)"; then
  if [ "$is_draft" = "false" ]; then
    echo "::notice::Release ${tag} already published; skipping publish"
    exit 0
  fi
  echo "::warning::Release ${tag} is an incomplete draft; recreating it"
  gh release delete "$tag" --repo "$repository" --yes
fi
gh release create "$tag" --repo "$repository" "$@"
