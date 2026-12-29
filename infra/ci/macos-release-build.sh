#!/usr/bin/env bash
# Build the release Mac app under a given version, the one Android has.
#
# Flutter drops everything but digits and dots from a Mac version name, so
# 1.2.3-alpha.4 would show as 1.2.3.4. It hands any FLUTTER_XCODE_<SETTING>
# variable to xcodebuild as a build setting, which restores the full name in
# the app and its Share extension before they are signed. The App Store wants a
# digits-only version; a downloaded app does not.
#
# Usage: infra/ci/macos-release-build.sh <version> <build-number>
#
# Exit status: 0 when both bundles carry that version, 1 when the build or one
# of them does not, 2 when called wrongly.
#
# Written for the bash 3.2 that macOS ships.
set -euo pipefail

if [ "$#" -ne 2 ]; then
  echo "usage: $0 <version> <build-number>" >&2
  exit 2
fi

version="$1"
build_number="$2"
cd "$(dirname "$0")/../../app"
commit_sha="$(git rev-parse --short=7 HEAD)"

FLUTTER_XCODE_FLUTTER_BUILD_NAME="$version" flutter build macos --release \
  --build-name="$version" \
  --build-number="$build_number" \
  --dart-define=JEEVES_GIT_SHA="$commit_sha"

app="build/macos/Build/Products/Release/Jeeves.app"
for bundle in "$app" "$app/Contents/PlugIns/JeevesShare.appex"; do
  for expected in "CFBundleShortVersionString=${version}" "CFBundleVersion=${build_number}"; do
    key="${expected%%=*}"
    found="$(/usr/libexec/PlistBuddy -c "Print :${key}" "$bundle/Contents/Info.plist")" || {
      echo "::error::Could not read ${key} of ${bundle}."
      exit 1
    }
    if [ "$found" != "${expected#*=}" ]; then
      echo "::error::${key} of ${bundle} is ${found}, not ${expected#*=}."
      exit 1
    fi
  done
done
echo "OK: the app and its Share extension are ${version} (${build_number})"
