#!/usr/bin/env bash
# Check how the Mac Share extension reads a shared item and queues it (#1458).
#
# Compiles the extension's Swift with a small check program and runs it over
# real item providers, in a temporary folder. It needs no Xcode, no Flutter and
# no sandbox, only `swiftc` on a Mac.
#
# Usage: infra/ci/macos-share-queue-check.sh
#
# Exit status: 0 when every check passed, non-zero when one failed or the
# sources did not compile.
#
# Written for the bash 3.2 that macOS ships.
set -euo pipefail

root="$(cd "$(dirname "$0")/../.." && pwd)"
extension="${root}/app/macos/ShareExtension"
work_dir="$(mktemp -d)"
trap 'rm -rf "$work_dir"' EXIT

# Compiled for the oldest macOS the app runs on, so that anything newer is a
# build error here.
#
# AppKit is named: the reader and the check use only its methods on Foundation's
# attributed strings, and a newer linker drops a framework that is imported but
# has none of its symbols referenced. The extension links it for its view.
swiftc -target "$(uname -m)-apple-macosx12.0" -framework AppKit -o "${work_dir}/check" \
  "${extension}/SharedItemsFolder.swift" \
  "${extension}/SharedItemQueue.swift" \
  "${extension}/SharedItemReader.swift" \
  "${root}/app/macos/ShareExtensionCheck/main.swift"

"${work_dir}/check" "${root}/app/test/fixtures/share_inbox" "${work_dir}/run"
