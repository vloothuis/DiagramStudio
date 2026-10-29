#!/bin/zsh
# Vale, an example checker for the Scripts menu of Diagram Studio.
#
# Runs the prose linter Vale (https://vale.sh) on a Markdown document.
# Install Vale with Homebrew: brew install vale. Apps started from Finder
# do not have Homebrew in their PATH, so the script looks in
# /opt/homebrew/bin and /usr/local/bin.
#
# Vale reads its settings and styles from a .vale.ini file. The script uses
# the first .vale.ini in the document's folder or a folder above it, then
# ~/.vale.ini. Without one, it uses Vale's own rules, which check English
# spelling, so it checks only English text then. Vale's styles, such as
# Microsoft or proselint, need a .vale.ini and `vale sync`; see vale.sh.
#
# Scripts > Copy Built-in Scripts to Folder copies this script to the
# Checkers folder. Turn it on in Scripts > Checkers.

vale=""
for candidate in /opt/homebrew/bin/vale /usr/local/bin/vale; do
  if [[ -x "$candidate" ]]; then vale="$candidate"; break; fi
done
if [[ -z "$vale" ]]; then
  print -u2 "Vale is not installed. Install it with: brew install vale"
  exit 1
fi

# Vale checks Markdown here, not diagram files.
[[ -n "$DIAGRAM_STUDIO_KIND" && "$DIAGRAM_STUDIO_KIND" != markdown ]] && exit 0

config=""
folder="$PWD"
[[ -n "$DIAGRAM_STUDIO_FILE" ]] && folder="${DIAGRAM_STUDIO_FILE:h}"
while true; do
  if [[ -f "$folder/.vale.ini" ]]; then config="$folder/.vale.ini"; break; fi
  [[ "$folder" == / || -z "$folder" ]] && break
  folder="${folder:h}"
done
[[ -z "$config" && -f "$HOME/.vale.ini" ]] && config="$HOME/.vale.ini"
if [[ -z "$config" ]]; then
  [[ "${DIAGRAM_STUDIO_LANGUAGE:-en}" != en ]] && exit 0
  config="${TMPDIR:-/tmp}/diagram-studio-vale.ini"
  print -r -- $'MinAlertLevel = suggestion\n\n[*]\nBasedOnStyles = Vale' >"$config"
fi

# One finding per line: path:line:column:rule:message.
exec "$vale" --output=line --ext=.md --no-exit --config="$config"
