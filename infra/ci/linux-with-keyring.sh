#!/usr/bin/env bash
# Run a command with an unlocked keyring serving the Secret Service, as on a
# signed-in Linux desktop. The keyring is a throwaway one on a CI runner, kept
# from one call to the next.
#
# Needs gnome-keyring, and a D-Bus session around it:
#
# Usage: dbus-run-session -- infra/ci/linux-with-keyring.sh <command> [args...]
#
# Exit status: the command's, or 2 when called wrongly or outside CI.
set -euo pipefail

if [ "$#" -lt 1 ]; then
  echo "usage: $0 <command> [args...]" >&2
  exit 2
fi
if [ "${CI:-}" != "true" ]; then
  echo "This creates a keyring in the home folder: it runs only where CI=true." >&2
  exit 2
fi

# The daemon ends with the D-Bus session. Its output is closed off, or a step
# would wait on it.
printf 'throwaway' |
  gnome-keyring-daemon --unlock --components=secrets >/dev/null 2>&1

"$@"
