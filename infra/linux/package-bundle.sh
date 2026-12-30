#!/usr/bin/env bash
# Package a Flutter Linux release bundle as the tarball a user downloads: the
# bundle under one jeeves/ folder, with the app icon, the launcher entry and
# the script that registers that entry with their desktop.
#
# The build folder is only read, so a later build can reuse it.
#
# Usage: package-bundle.sh <bundle-dir> <output-dir>
set -euo pipefail

if [ "$#" -ne 2 ]; then
  echo "usage: $0 <bundle-dir> <output-dir>" >&2
  exit 2
fi

bundle_dir="$1"
output_dir="$2"
script_dir=$(cd -- "$(dirname -- "$0")" && pwd -P)
repo_root=$(cd -- "${script_dir}/../.." && pwd -P)

case "$(uname -m)" in
  x86_64)  arch="x64" ;;
  aarch64) arch="arm64" ;;
  *)
    echo "Jeeves is packaged for x86_64 and aarch64, not $(uname -m)." >&2
    exit 2
    ;;
esac

# libapp.so exists in a release build only, so a bundle without it is a debug
# build: refuse it rather than ship something that is not what it claims.
for required in "jeeves" "lib/libapp.so"; do
  if [ ! -f "${bundle_dir}/${required}" ]; then
    echo "No ${required} in ${bundle_dir}: not a Flutter release bundle." >&2
    exit 1
  fi
done

work_dir=$(mktemp -d)
trap 'rm -rf "${work_dir}"' EXIT

stage_dir="${work_dir}/jeeves"
mkdir -p "${stage_dir}"
cp -a "${bundle_dir}/." "${stage_dir}/"

install -m 644 "${repo_root}/app/web/icons/Icon-512.png" "${stage_dir}/jeeves.png"
install -m 644 "${script_dir}/loonyb.in.jeeves.desktop" "${stage_dir}/loonyb.in.jeeves.desktop"
install -m 755 "${script_dir}/add-to-launcher.sh" "${stage_dir}/add-to-launcher.sh"

# Root owns every entry, whoever unpacked it: the tarball is the same from
# every build machine.
mkdir -p "${output_dir}"
tarball_name="jeeves-linux-${arch}.tar.gz"
tar --owner=0 --group=0 --numeric-owner \
  -czf "${work_dir}/${tarball_name}" -C "${work_dir}" jeeves
mv -f "${work_dir}/${tarball_name}" "${output_dir}/${tarball_name}"

echo "Wrote ${output_dir}/${tarball_name}."
