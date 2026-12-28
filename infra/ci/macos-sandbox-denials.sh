#!/usr/bin/env bash
# Reads system log lines and prints each sandbox denial of Jeeves or its Share
# extension that is not allowed (#1458).
#
# Usage: infra/ci/macos-sandbox-denials.sh <log
#   stdout: the denials that are not allowed
#   stderr: the allowed ones, so what was let through can be read in a job's log
#
# Exit status: 0 when every denial is allowed or there is none, 1 otherwise.
#
# Written for the bash 3.2 that macOS ships.
set -euo pipefail

# Sandbox denials that are Apple's own frameworks probing for something neither
# program needs. Each entry is the whole operation and target of a denial, with
# a comment saying why it is harmless. A file or network denial caused by our
# own code is never added here.
allowed_denials=(
  # A probe of the machine's NVMe drive, seen once as the app started. It is a
  # device, not a file or the network: neither program has any code that opens
  # one, and every share still arrived exactly once.
  "iokit-open-user-client AppleNVMeEANUC"
)

any_denial='Sandbox: (Jeeves|JeevesShare)\([0-9]+\) deny'
# What follows this prefix is the operation and target.
denial_prefix="${any_denial}\\([0-9]+\\) (.*)\$"

is_allowed() {
  local allowed
  for allowed in ${allowed_denials[@]+"${allowed_denials[@]}"}; do
    [ "$1" != "$allowed" ] || return 0
  done
  return 1
}

status=0
while IFS= read -r line || [ -n "$line" ]; do
  [[ "$line" =~ $any_denial ]] || continue
  if [[ "$line" =~ $denial_prefix ]] && is_allowed "${BASH_REMATCH[2]}"; then
    printf 'Allowed: %s\n' "$line" >&2
  else
    printf '%s\n' "$line"
    status=1
  fi
done
exit "$status"
