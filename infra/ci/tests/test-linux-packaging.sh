#!/usr/bin/env bash
# Tests for the Linux packaging: package-bundle.sh, the launcher entry it
# ships and add-to-launcher.sh. They run against a small stand-in for a
# Flutter release bundle. The real bundle is packaged, unpacked on a machine
# without Flutter and started by the "Linux App" job.
#
# Usage: ./test-linux-packaging.sh
set -uo pipefail

TESTS_DIR=$(cd -- "$(dirname -- "$0")" && pwd)
REPO_ROOT=$(cd -- "${TESTS_DIR}/../../.." && pwd)
PACKAGE_SCRIPT="${REPO_ROOT}/infra/linux/package-bundle.sh"
ENTRY_TEMPLATE="${REPO_ROOT}/infra/linux/loonyb.in.jeeves.desktop"
APP_ICON="${REPO_ROOT}/app/web/icons/Icon-512.png"

WORK=$(mktemp -d) || { echo "could not create a work directory" >&2; exit 1; }
trap 'rm -rf "${WORK}"' EXIT
FAILURES=0

start_case() { printf '\n%s\n' "$1"; }
ok()  { printf '  ok   — %s\n' "$1"; }
bad() { printf '  FAIL — %s\n' "$1"; FAILURES=$((FAILURES + 1)); }

# Setup must fail loudly: without these, the checks below would pass or fail
# for a reason other than the scripts under test.
command -v desktop-file-validate >/dev/null 2>&1 ||
  { echo "desktop-file-validate is missing; install desktop-file-utils" >&2; exit 1; }
[ -x "${PACKAGE_SCRIPT}" ] ||
  { echo "${PACKAGE_SCRIPT} is missing or not executable" >&2; exit 1; }
[ -f "${ENTRY_TEMPLATE}" ] ||
  { echo "${ENTRY_TEMPLATE} is missing" >&2; exit 1; }
[ -f "${APP_ICON}" ] ||
  { echo "${APP_ICON} is missing" >&2; exit 1; }

case "$(uname -m)" in
  x86_64)  arch="x64" ;;
  aarch64) arch="arm64" ;;
  *) echo "these tests run on x86_64 or aarch64" >&2; exit 1 ;;
esac
TARBALL_NAME="jeeves-linux-${arch}.tar.gz"

# A stand-in for what `flutter build linux --release` leaves in
# app/build/linux/<arch>/release/bundle.
make_bundle() { # make_bundle <dir>
  local dir="$1"
  mkdir -p "${dir}/lib" "${dir}/data/flutter_assets"
  printf '#!/bin/sh\nexit 0\n' > "${dir}/jeeves"
  chmod 755 "${dir}/jeeves"
  printf 'not an ELF file\n' > "${dir}/lib/libapp.so"
  printf 'not an ELF file\n' > "${dir}/lib/libflutter_linux.so"
  printf '{}\n' > "${dir}/data/flutter_assets/AssetManifest.json"
}

# Path, permission bits and content of every file: the same list before and
# after packaging means the build folder was left as it was.
snapshot() { # snapshot <dir>
  ( cd -- "$1" && find . -type f | LC_ALL=C sort | while IFS= read -r file; do
      printf '%s %s %s\n' "$file" "$(stat -c '%a' -- "$file")" "$(cksum < "$file")"
    done )
}

# Nothing was written: the folder does not exist, or holds no file.
wrote_nothing() { # wrote_nothing <dir>
  [ ! -e "$1" ] || [ -z "$(find "$1" -type f -print -quit)" ]
}

# The value of a key in a launcher entry, without the quotes Exec may carry.
entry_value() { # entry_value <entry> <key>
  local value
  value=$(grep "^$2=" "$1")
  value=${value#*=}
  value=${value% %U}
  value=${value#\"}
  value=${value%\"}
  printf '%s' "$value"
}

# Run the launcher script the way a user does: as themselves, with their home
# folder, and without XDG_DATA_HOME unless the case sets it.
run_launcher() { # run_launcher <script> <home> [<xdg-data-home>]
  if [ -n "${3-}" ]; then
    env HOME="$2" XDG_DATA_HOME="$3" "$1" > "${WORK}/launcher.log" 2>&1
  else
    env -u XDG_DATA_HOME HOME="$2" "$1" > "${WORK}/launcher.log" 2>&1
  fi
}

check_entry_paths() { # check_entry_paths <entry> <folder>
  local exec_path icon_path
  exec_path=$(entry_value "$1" Exec)
  icon_path=$(entry_value "$1" Icon)
  if [ "${exec_path}" = "$2/jeeves" ] && [ -x "${exec_path}" ]; then
    ok "Exec names the program in this folder, and it is executable"
  else
    bad "Exec names the program in this folder, and it is executable; got ${exec_path}"
  fi
  if [ "$(grep '^Icon=' "$1")" = "Icon=$2/jeeves.png" ] && [ -f "${icon_path}" ]; then
    ok "Icon names the icon in this folder, unquoted, and it exists"
  else
    bad "Icon names the icon in this folder, unquoted, and it exists; got ${icon_path}"
  fi
  if [ "$(grep '^Exec=' "$1")" = "Exec=\"$2/jeeves\" %U" ]; then
    ok "Exec is quoted, so a path with a space still works, and takes what is opened"
  else
    bad "Exec is quoted, so a path with a space still works, and takes what is opened"
  fi
  if desktop-file-validate "$1" > "${WORK}/validate.log" 2>&1; then
    ok "the entry passes desktop-file-validate"
  else
    bad "the entry passes desktop-file-validate: $(cat "${WORK}/validate.log")"
  fi
}

# -----------------------------------------------------------------------------
start_case "the tarball holds one jeeves folder with the bundle and the three added files"
# -----------------------------------------------------------------------------
BUNDLE="${WORK}/bundle"
OUTPUT="${WORK}/output"
make_bundle "${BUNDLE}"
before=$(snapshot "${BUNDLE}")
"${PACKAGE_SCRIPT}" "${BUNDLE}" "${OUTPUT}" > "${WORK}/package.log" 2>&1
package_status=$?
TARBALL="${OUTPUT}/${TARBALL_NAME}"

if [ "${package_status}" -eq 0 ] && [ -f "${TARBALL}" ]; then
  ok "wrote ${TARBALL_NAME}"
else
  bad "wrote ${TARBALL_NAME} (exit ${package_status}: $(cat "${WORK}/package.log"))"
fi

top_level=$(tar -tzf "${TARBALL}" 2>/dev/null | cut -d / -f 1 | LC_ALL=C sort -u)
if [ "${top_level}" = "jeeves" ]; then
  ok "unpacks into the single folder jeeves"
else
  bad "unpacks into the single folder jeeves; got ${top_level}"
fi

tar_files=$(tar -tzf "${TARBALL}" 2>/dev/null | grep -v '/$' | LC_ALL=C sort)
expected_files=$(printf '%s\n' \
  jeeves/jeeves \
  jeeves/lib/libapp.so \
  jeeves/lib/libflutter_linux.so \
  jeeves/data/flutter_assets/AssetManifest.json \
  jeeves/jeeves.png \
  jeeves/loonyb.in.jeeves.desktop \
  jeeves/add-to-launcher.sh | LC_ALL=C sort)
if [ "${tar_files}" = "${expected_files}" ]; then
  ok "holds the bundle's files, plus jeeves.png, the launcher entry and add-to-launcher.sh"
else
  bad "holds the bundle's files and the three added files, and nothing else; got ${tar_files}"
fi

owners=$(tar --numeric-owner -tvzf "${TARBALL}" 2>/dev/null | awk '{ print $2 }' | LC_ALL=C sort -u)
if [ "${owners}" = "0/0" ]; then
  ok "every entry is owned by root:root"
else
  bad "every entry is owned by root:root; got ${owners}"
fi

EXTRACTED="${WORK}/extracted"
mkdir -p "${EXTRACTED}"
tar -xzf "${TARBALL}" -C "${EXTRACTED}"

check_mode() { # check_mode <path> <mode> <what>
  local mode
  mode=$(stat -c '%a' -- "$1" 2>/dev/null)
  if [ "${mode}" = "$2" ]; then
    ok "$3 is $2"
  else
    bad "$3 is $2, not ${mode:-missing}"
  fi
}
check_mode "${EXTRACTED}/jeeves/jeeves" 755 "the program"
check_mode "${EXTRACTED}/jeeves/add-to-launcher.sh" 755 "add-to-launcher.sh"
check_mode "${EXTRACTED}/jeeves/loonyb.in.jeeves.desktop" 644 "the launcher entry"
check_mode "${EXTRACTED}/jeeves/jeeves.png" 644 "jeeves.png"
check_mode "${EXTRACTED}/jeeves/lib/libapp.so" \
  "$(stat -c '%a' -- "${BUNDLE}/lib/libapp.so")" "libapp.so, as the build left it"
if [ ! -x "${EXTRACTED}/jeeves/lib/libapp.so" ]; then
  ok "libapp.so is not executable"
else
  bad "libapp.so is not executable"
fi

if cmp -s "${EXTRACTED}/jeeves/jeeves.png" "${APP_ICON}"; then
  ok "jeeves.png is the app icon"
else
  bad "jeeves.png is the app icon"
fi
if cmp -s "${EXTRACTED}/jeeves/loonyb.in.jeeves.desktop" "${ENTRY_TEMPLATE}"; then
  ok "the launcher entry is the one in infra/linux"
else
  bad "the launcher entry is the one in infra/linux"
fi
if desktop-file-validate "${ENTRY_TEMPLATE}" > "${WORK}/validate.log" 2>&1; then
  ok "the shipped launcher entry passes desktop-file-validate"
else
  bad "the shipped launcher entry passes desktop-file-validate: $(cat "${WORK}/validate.log")"
fi

after=$(snapshot "${BUNDLE}")
if [ "${before}" = "${after}" ]; then
  ok "leaves the build folder unchanged"
else
  bad "leaves the build folder unchanged"
fi

# -----------------------------------------------------------------------------
start_case "a bundle that is not a release build is refused, and nothing is written"
# -----------------------------------------------------------------------------
DEBUG_BUNDLE="${WORK}/debug-bundle"
DEBUG_OUTPUT="${WORK}/debug-output"
make_bundle "${DEBUG_BUNDLE}"
rm "${DEBUG_BUNDLE}/lib/libapp.so"
"${PACKAGE_SCRIPT}" "${DEBUG_BUNDLE}" "${DEBUG_OUTPUT}" > "${WORK}/debug.log" 2>&1
debug_status=$?
if [ "${debug_status}" -ne 0 ] && wrote_nothing "${DEBUG_OUTPUT}"; then
  ok "without libapp.so: refused (exit ${debug_status}) and wrote nothing"
else
  bad "without libapp.so: refused and wrote nothing (exit ${debug_status})"
fi
if grep -q 'libapp.so' "${WORK}/debug.log"; then
  ok "without libapp.so: the message names the missing file"
else
  bad "without libapp.so: the message names the missing file; got $(cat "${WORK}/debug.log")"
fi

NO_PROGRAM_BUNDLE="${WORK}/no-program-bundle"
NO_PROGRAM_OUTPUT="${WORK}/no-program-output"
make_bundle "${NO_PROGRAM_BUNDLE}"
rm "${NO_PROGRAM_BUNDLE}/jeeves"
"${PACKAGE_SCRIPT}" "${NO_PROGRAM_BUNDLE}" "${NO_PROGRAM_OUTPUT}" > "${WORK}/no-program.log" 2>&1
no_program_status=$?
if [ "${no_program_status}" -ne 0 ] && wrote_nothing "${NO_PROGRAM_OUTPUT}"; then
  ok "without the program: refused (exit ${no_program_status}) and wrote nothing"
else
  bad "without the program: refused and wrote nothing (exit ${no_program_status})"
fi

# `uname` answers for a machine Jeeves is not packaged for.
STUB_BIN="${WORK}/stub-bin"
mkdir -p "${STUB_BIN}"
printf '#!/bin/sh\necho riscv64\n' > "${STUB_BIN}/uname"
chmod +x "${STUB_BIN}/uname"
OTHER_OUTPUT="${WORK}/other-output"
PATH="${STUB_BIN}:${PATH}" "${PACKAGE_SCRIPT}" "${BUNDLE}" "${OTHER_OUTPUT}" \
  > "${WORK}/other.log" 2>&1
other_status=$?
if [ "${other_status}" -ne 0 ] && wrote_nothing "${OTHER_OUTPUT}"; then
  ok "on another machine: refused (exit ${other_status}) and wrote nothing"
else
  bad "on another machine: refused and wrote nothing (exit ${other_status})"
fi

# -----------------------------------------------------------------------------
start_case "unpacked into a folder with a space in its name, the script writes a launcher entry for it"
# -----------------------------------------------------------------------------
UNPACKED="${WORK}/unpacked/My Apps"
mkdir -p "${UNPACKED}"
tar -xzf "${TARBALL}" -C "${UNPACKED}"
FOLDER="${UNPACKED}/jeeves"
HOME_DIR="${WORK}/home"
ENTRY="${HOME_DIR}/.local/share/applications/loonyb.in.jeeves.desktop"

run_launcher "${FOLDER}/add-to-launcher.sh" "${HOME_DIR}"
launcher_status=$?
if [ "${launcher_status}" -eq 0 ] && [ -f "${ENTRY}" ]; then
  ok "wrote ${ENTRY}"
else
  bad "wrote ${ENTRY} (exit ${launcher_status}: $(cat "${WORK}/launcher.log"))"
fi

check_entry_paths "${ENTRY}" "${FOLDER}"

expected_entry=$(sed \
  -e "s|^Exec=.*|Exec=\"${FOLDER}/jeeves\" %U|" \
  -e "s|^Icon=.*|Icon=${FOLDER}/jeeves.png|" \
  "${ENTRY_TEMPLATE}")
if [ "$(cat "${ENTRY}")" = "${expected_entry}" ]; then
  ok "the rest of the entry is the one shipped with the app"
else
  bad "the rest of the entry is the one shipped with the app"
fi

if grep -q '^image/png=.*loonyb\.in\.jeeves\.desktop' \
  "${HOME_DIR}/.local/share/applications/mimeinfo.cache" 2>/dev/null; then
  ok "Jeeves is listed as an app that opens PNG images"
else
  bad "Jeeves is listed as an app that opens PNG images"
fi

# -----------------------------------------------------------------------------
start_case "without update-desktop-database the entry is written and the script says what is missing"
# -----------------------------------------------------------------------------
# Only what the script itself runs.
BARE_BIN="${WORK}/bare-bin"
mkdir -p "${BARE_BIN}"
for tool in dirname mkdir mv rm; do
  ln -s "$(command -v "${tool}")" "${BARE_BIN}/${tool}"
done
BARE_HOME="${WORK}/bare-home"
env -u XDG_DATA_HOME HOME="${BARE_HOME}" PATH="${BARE_BIN}" \
  "${FOLDER}/add-to-launcher.sh" > "${WORK}/launcher.log" 2>&1
bare_status=$?
if [ "${bare_status}" -eq 0 ] &&
  [ -f "${BARE_HOME}/.local/share/applications/loonyb.in.jeeves.desktop" ] &&
  grep -q 'desktop-file-utils' "${WORK}/launcher.log"; then
  ok "succeeded, wrote the entry and named desktop-file-utils"
else
  bad "succeeded, wrote the entry and named desktop-file-utils (exit ${bare_status}: $(cat "${WORK}/launcher.log"))"
fi

# -----------------------------------------------------------------------------
start_case "a second run after moving the folder leaves one entry, with the new paths"
# -----------------------------------------------------------------------------
MOVED="${WORK}/unpacked/Moved Apps"
mv "${UNPACKED}" "${MOVED}"

run_launcher "${MOVED}/jeeves/add-to-launcher.sh" "${HOME_DIR}"
moved_status=$?
entry_count=$(find "${HOME_DIR}/.local/share/applications" -type f -name '*.desktop' 2>/dev/null | wc -l | tr -d ' ')
if [ "${moved_status}" -eq 0 ] && [ "${entry_count}" = "1" ]; then
  ok "there is still exactly one entry"
else
  bad "there is still exactly one entry (exit ${moved_status}, ${entry_count} entries: $(cat "${WORK}/launcher.log"))"
fi

check_entry_paths "${ENTRY}" "${MOVED}/jeeves"

# -----------------------------------------------------------------------------
start_case "XDG_DATA_HOME is used when it is set"
# -----------------------------------------------------------------------------
XDG_DATA="${WORK}/xdg-data"
XDG_HOME="${WORK}/xdg-home"
run_launcher "${MOVED}/jeeves/add-to-launcher.sh" "${XDG_HOME}" "${XDG_DATA}"
xdg_status=$?
XDG_ENTRY="${XDG_DATA}/applications/loonyb.in.jeeves.desktop"
if [ "${xdg_status}" -eq 0 ] && [ -f "${XDG_ENTRY}" ] && wrote_nothing "${XDG_HOME}"; then
  ok "wrote the entry under XDG_DATA_HOME, and nothing under the home folder"
else
  bad "wrote the entry under XDG_DATA_HOME, and nothing under the home folder (exit ${xdg_status}: $(cat "${WORK}/launcher.log"))"
fi
if desktop-file-validate "${XDG_ENTRY}" > "${WORK}/validate.log" 2>&1; then
  ok "the entry passes desktop-file-validate"
else
  bad "the entry passes desktop-file-validate: $(cat "${WORK}/validate.log")"
fi

# -----------------------------------------------------------------------------
start_case "a folder path a launcher entry cannot hold is refused, and nothing is written"
# -----------------------------------------------------------------------------
refused_labels=('a double quote' 'a backtick' 'a dollar sign' 'a backslash' 'a percent sign' 'a line break')
# Single quotes on purpose: each element is the character itself.
# shellcheck disable=SC2016
refused_paths=(
  'Price "5"'
  'Price `5`'
  'Price $5'
  'Price \5'
  'Price %5'
  'Price
5'
)
for index in "${!refused_paths[@]}"; do
  refused_root="${WORK}/refused-${index}"
  refused_home="${WORK}/refused-home-${index}"
  mkdir -p "${refused_root}"
  tar -xzf "${TARBALL}" -C "${refused_root}"
  mv "${refused_root}/jeeves" "${refused_root}/${refused_paths[$index]}"
  run_launcher "${refused_root}/${refused_paths[$index]}/add-to-launcher.sh" "${refused_home}"
  refused_status=$?
  # Exit 1 is the script's own refusal: any other failure (a missing script,
  # say) would prove nothing.
  if [ "${refused_status}" -eq 1 ] && [ -s "${WORK}/launcher.log" ] && wrote_nothing "${refused_home}"; then
    ok "${refused_labels[$index]} in the path: refused with a message, and wrote nothing"
  else
    bad "${refused_labels[$index]} in the path: refused with a message, and wrote nothing (exit ${refused_status}: $(cat "${WORK}/launcher.log"))"
  fi
done

printf '\n'
if [ "${FAILURES}" -eq 0 ]; then
  echo "All Linux packaging tests passed."
else
  echo "${FAILURES} Linux packaging test(s) failed."
  exit 1
fi
