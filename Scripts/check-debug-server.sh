#!/bin/bash
# Checks the debug control server end to end. It builds the debug app,
# launches it with a temporary Markdown file, types text through the server,
# undoes it with Edit > Undo, checks the text and the edited state, takes a
# screenshot and quits. The app stays in the background throughout, so you
# can keep typing in other apps. Run it from the repository root. Quit
# Diagram Studio first: the check quits every running copy when it ends.
set -euo pipefail
cd "$(dirname "$0")/.."
./build-app.sh --debug >/dev/null 2>&1 || ./build-app.sh --debug

work="$(mktemp -d)"
export DIAGRAMSTUDIO_DEBUG_PORT=0 DIAGRAMSTUDIO_DEBUG_PORT_FILE="$work/port"
cleanup() {
  killall DiagramStudio 2>/dev/null || true
  rm -rf "$work"
}
trap cleanup EXIT
printf '# Debug check\n\nFirst line\n' >"$work/check.md"

# Launching the executable directly does not activate the app, so it stays
# in the background and the keyboard stays with the app in use. The check
# fails if the app becomes active. -ApplePersistenceIgnoreState keeps
# windows from earlier runs closed.
"Diagram Studio Debug.app/Contents/MacOS/DiagramStudio" -ApplePersistenceIgnoreState YES 2>"$work/log" &
disown
for _ in $(seq 100); do
  [[ -s "$work/port" ]] && break
  sleep 0.1
done
[[ -s "$work/port" ]] || { cat "$work/log" >&2; echo "The server did not start." >&2; exit 1; }
echo "Server on port $(cat "$work/port")"

client() { Scripts/debug-client.sh "$@"; }
# Reads one value from a JSON reply on standard input.
field() { /usr/bin/plutil -extract "$1" raw -o - -- -; }
fail() { echo "FAIL: $1" >&2; exit 1; }

window="$(client open "{\"path\": \"$work/check.md\"}" | field id)"
echo "Opened window $window"
# Close the untitled document that the app opens at launch.
windows="$(client windows)"
for index in $(seq 0 9); do
  other="$(field "windows.$index.id" <<<"$windows" 2>/dev/null)" || break
  [[ "$other" == "$window" ]] || client close "{\"window\": $other, \"discard\": true}" >/dev/null
done
# Wait for the Markdown editor to load the text.
for _ in $(seq 100); do
  ready="$(client eval "{\"window\": $window, \"editor\": \"markdown\", \"script\": \"return window.diagramStudio?.ready === true && document.querySelector('.ProseMirror')?.textContent.includes('First line')\"}" | field results.0.value || true)"
  [[ "$ready" == true ]] && break
  sleep 0.1
done
[[ "$ready" == true ]] || fail "the Markdown editor did not load"

# Give the Markdown editor the focus within the window, put the cursor at
# the end of the text, then type.
client focus "{\"window\": $window, \"editor\": \"markdown\"}" >/dev/null
client eval "{\"window\": $window, \"editor\": \"markdown\", \"script\": \"const root = document.querySelector('.ProseMirror'); root.focus(); const text = root.querySelector('p').firstChild; getSelection().collapse(text, text.length)\"}" >/dev/null
client type "{\"window\": $window, \"text\": \" typed\"}" >/dev/null
state=""
for _ in $(seq 50); do
  state="$(client document "{\"window\": $window}")"
  [[ "$(field text <<<"$state")" == *"First line typed"* && "$(field undo.enabled <<<"$state")" == true ]] && break
  sleep 0.1
done
[[ "$(field text <<<"$state")" == *"First line typed"* ]] || fail "typing did not reach the document: $state"
[[ "$(field edited <<<"$state")" == true ]] || fail "the document is not edited after typing"
[[ "$(field undo.enabled <<<"$state")" == true ]] || fail "Edit > Undo is not enabled after typing: $state"
echo "Typed; Edit menu shows $(field undo.title <<<"$state")"

client perform-menu "{\"window\": $window, \"path\": [\"Edit\", \"Undo\"]}" >/dev/null
for _ in $(seq 50); do
  state="$(client document "{\"window\": $window}")"
  [[ "$(field text <<<"$state")" != *typed* && "$(field edited <<<"$state")" == false ]] && break
  sleep 0.1
done
[[ "$(field text <<<"$state")" != *typed* ]] || fail "Edit > Undo did not remove the text: $state"
[[ "$(field edited <<<"$state")" == false ]] || fail "the document is still edited after the undo"
echo "Undone; redo item is $(field redo.title <<<"$state")"

client screenshot "{\"window\": $window, \"path\": \"$work/window.png\"}" >/dev/null
[[ "$(file -b "$work/window.png")" == "PNG image data"* ]] || fail "the screenshot is not a PNG"
echo "Screenshot: $(file -b "$work/window.png")"

[[ "$(client windows | field active)" == false ]] || fail "the app became active and could have taken the keyboard"
client close "{\"window\": $window, \"discard\": true}" >/dev/null
client quit >/dev/null
echo "Debug server check passed."
