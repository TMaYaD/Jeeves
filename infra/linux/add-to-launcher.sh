#!/bin/sh
# Add this copy of Jeeves to the desktop's application launcher.
#
# Run it from the unpacked jeeves folder. It writes one launcher entry into
# the user's own applications folder, pointing at the program and the icon
# next to this script, so no root and no change to PATH are needed. The entry
# names this folder: move the folder and the launcher looks in the old place,
# so run this script again from the new one.
set -eu

folder=$(CDPATH='' cd -- "$(dirname -- "$0")" && pwd -P)

# A launcher entry cannot hold these in a path: a double quote ends the
# quoted Exec, a backtick or a dollar sign is expanded by some launchers, a
# backslash escapes, a percent sign starts a field code, and a line break ends
# the value.
newline='
'
case "$folder" in
  *\"* | *\`* | *\$* | *\\* | *%* | *"$newline"*)
    printf '%s\n' \
      "This folder's path has a character a launcher entry cannot hold (one of \" \` \$ \\ % or a line break): ${folder}" \
      "Move the jeeves folder to a path without it, then run this script again." >&2
    exit 1
    ;;
esac

template="${folder}/loonyb.in.jeeves.desktop"
if [ ! -f "$template" ]; then
  printf '%s\n' \
    "The launcher entry ${template} is missing. Unpack the whole jeeves folder again, then run this script from inside it." >&2
  exit 1
fi

applications_dir="${XDG_DATA_HOME:-$HOME/.local/share}/applications"
entry="${applications_dir}/loonyb.in.jeeves.desktop"
mkdir -p "$applications_dir"

# Written beside the entry and moved into place, so a failed run never leaves
# half an entry behind.
temporary="${applications_dir}/.loonyb.in.jeeves.desktop.$$"
trap 'rm -f "$temporary"' EXIT

{
  while IFS= read -r line || [ -n "$line" ]; do
    case "$line" in
      Exec=*) printf 'Exec="%s/jeeves" %%U\n' "$folder" ;;
      Icon=*) printf 'Icon=%s/jeeves.png\n' "$folder" ;;
      *)      printf '%s\n' "$line" ;;
    esac
  done < "$template"
} > "$temporary"

mv -f "$temporary" "$entry"

printf '%s\n' \
  "Wrote ${entry}." \
  "Jeeves is in your application launcher." \
  "If you move the jeeves folder, run this script again so the launcher finds it."

# File managers list Jeeves under "Open With" from the cache this writes.
if ! command -v update-desktop-database >/dev/null 2>&1 ||
  ! update-desktop-database "$applications_dir" >/dev/null 2>&1; then
  printf '%s\n' \
    "\"Open With\" may not list Jeeves: that needs the desktop-file-utils package. Install it, then run this script again."
fi
