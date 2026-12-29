#!/usr/bin/env bash
# Check the release Mac app as another Mac receives it (#1444): zipped,
# unzipped into /Applications and no longer beside the build, its signature
# holds, every program in it runs on Intel and Apple silicon, and it loads
# nothing that only the Mac that built it has.
#
# The build folder's copy is removed, so the checks that follow, which drive the
# installed app, cannot reach the one they were not given.
#
# It installs into /Applications and deletes the built app, so it runs in CI
# only.
#
# Usage: infra/ci/macos-install-check.sh <app-path> [<zip-path>]
#   <app-path>  the built Jeeves.app, relative to the current directory
#   <zip-path>  where to keep the zip that was installed from, to publish it
#
# Exit status: 0 when every check passed, 1 when one failed, 2 when called
# wrongly or outside CI.
#
# Written for the bash 3.2 that macOS ships.
set -euo pipefail

if [ "$#" -lt 1 ] || [ "$#" -gt 2 ]; then
  echo "usage: $0 <app-path> [<zip-path>]" >&2
  exit 2
fi
if [ "${CI:-}" != "true" ]; then
  echo "This installs into /Applications and deletes the built app: it runs only where CI=true." >&2
  exit 2
fi

built_app="$1"
installed_app="/Applications/$(basename "$built_app")"
work_dir="$(mktemp -d)"
trap 'rm -rf "$work_dir"' EXIT

fail() {
  echo "::error::$1"
  exit 1
}

echo "CHECK: the app survives being zipped and installed"
[ -d "$built_app" ] || fail "No app at ${built_app}."
[ ! -e "$installed_app" ] || fail "There is already an app at ${installed_app}."
zip="${2:-${work_dir}/app.zip}"
ditto -c -k --keepParent "$built_app" "$zip" || fail "Could not zip ${built_app}."
ditto -x -k "$zip" /Applications || fail "Could not unzip into /Applications."
rm -rf "$built_app"
codesign --verify --deep --strict "$installed_app" ||
  fail "The signature of ${installed_app} does not hold."
echo "OK: installed at ${installed_app}, signature intact"

# Whether the library $1 is part of macOS or is looked for beside the program.
is_portable() {
  case "$1" in
    /usr/lib/* | /System/Library/*) return 0 ;;
    @rpath/* | @loader_path/* | @executable_path/*) return 0 ;;
    *) return 1 ;;
  esac
}

echo "CHECK: every program runs on any Mac and loads nothing left behind"
find "$installed_app" -type f -print0 >"${work_dir}/files" ||
  fail "Could not list what is in ${installed_app}."
program_count=0
while IFS= read -r -d '' file; do
  description="$(file -b "$file")" || fail "Could not tell what ${file} is."
  case "$description" in
    *Mach-O*) ;;
    *) continue ;;
  esac
  program_count=$((program_count + 1))

  # Where @executable_path points: beside the program of the bundle holding this
  # file, which for the Share extension is its own, not the app's.
  case "$file" in
    *.appex/*) executable_dir="${file%.appex/*}.appex/Contents/MacOS" ;;
    *) executable_dir="${installed_app}/Contents/MacOS" ;;
  esac

  architectures="$(lipo -archs "$file")" || fail "Could not read ${file}."
  for architecture in x86_64 arm64; do
    case " ${architectures} " in
      *" ${architecture} "*) ;;
      *) fail "${file} is not built for ${architecture}, only for ${architectures}." ;;
    esac
  done

  # A library names itself first; that is not something it loads. Lines that do
  # not begin with a tab name the file and the architecture.
  own_names="$(otool -arch all -D "$file")" || fail "Could not read ${file}."
  listed="$(otool -arch all -L "$file")" || fail "Could not read ${file}."
  libraries="$(printf '%s\n' "$listed" | sed -n 's/^	\(.*\) (compatibility version.*$/\1/p' | sort -u)"
  [ -n "$libraries" ] || fail "${file} lists no library, so nothing was checked."
  while IFS= read -r library; do
    if printf '%s\n' "$own_names" | grep -q -x -F -e "$library"; then
      continue
    fi
    is_portable "$library" ||
      fail "${file} loads ${library}, which another Mac does not have."
    case "$library" in
      @rpath/*) expected="${installed_app}/Contents/Frameworks/${library#@rpath/}" ;;
      @loader_path/*) expected="$(dirname "$file")/${library#@loader_path/}" ;;
      @executable_path/*) expected="${executable_dir}/${library#@executable_path/}" ;;
      *) continue ;;
    esac
    [ -e "$expected" ] ||
      fail "${file} loads ${library}, which is not at ${expected}."
  done <<<"$libraries"
done <"${work_dir}/files"
[ "$program_count" -gt 0 ] || fail "No program found in ${installed_app}."
echo "OK: ${program_count} programs, each for Intel and Apple silicon, self-contained"
