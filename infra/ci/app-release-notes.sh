#!/usr/bin/env bash
# Write the text of an app release for the commit checked out here.
#
# The first line records the commit, and macos-dev-build-scope.sh reads it back
# from the development builds: it reads that line only, so nothing a commit
# message says further down can be taken for it.
#
# The commit message is indented as a code block, so that names and numbers in
# it notify nobody and link to nothing.
#
# Usage: infra/ci/app-release-notes.sh <owner/repo> <version> <build-number> [<previous-ref>]
#   <owner/repo>    where the commit is
#   <previous-ref>  the previous build's tag or commit, to link the changes since
#
# Exit status: 0, or 2 when called wrongly.
#
# Written for the bash 3.2 that macOS ships.
set -euo pipefail

if [ "$#" -lt 3 ] || [ "$#" -gt 4 ]; then
  echo "usage: $0 <owner/repo> <version> <build-number> [<previous-ref>]" >&2
  exit 2
fi
repository="$1"
version="$2"
build_number="$3"
previous_ref="${4:-}"
commit="$(git rev-parse HEAD)"
message="$(git log -1 --format=%B HEAD)"

printf 'Commit: %s@%s\n\n' "$repository" "$commit"
printf 'Version %s, build %s.\n\n' "$version" "$build_number"
printf '%s\n' "$message" | sed 's/^/    /'
if [ -n "$previous_ref" ]; then
  printf '\n[Changes since the previous build](https://github.com/%s/compare/%s...%s)\n' \
    "$repository" "$previous_ref" "$commit"
fi
cat <<'TEXT'

## Installing on a Mac

You need macOS 12.0 or later. Unzip the `jeeves-macos-` file and move Jeeves to
Applications **before** opening it.

The app is not signed with an Apple certificate, so macOS blocks the first
opening. On macOS 12 to 14, right-click the app and choose Open. On macOS 15 or
later, try to open it, then choose System Settings → Privacy & Security → Open
Anyway.

To update, quit Jeeves and replace the app in Applications. If macOS then asks
for your login password to let Jeeves read its saved items, choose
"Always Allow".
TEXT
