#!/bin/bash
# Checks that windows come back as they were after a quit and relaunch. It
# builds the debug app and opens a Markdown file, a Markdown file with a
# diagram in the inspector, a Mermaid file and an untitled Markdown document.
# It scrolls the editors, selects text, zooms the preview, quits through the
# debug server and launches the app again. Then it compares the windows. The
# app stays in the background throughout. The debug app has its own bundle
# identifier, so the installed app's windows are not touched. Run it from
# the repository root.
set -euo pipefail
cd "$(dirname "$0")/.."
./build-app.sh --debug >/dev/null 2>&1 || ./build-app.sh --debug

# The real path, as the windows report it.
work="$(cd "$(mktemp -d)" && pwd -P)"
export DIAGRAMSTUDIO_DEBUG_PORT=0 DIAGRAMSTUDIO_DEBUG_PORT_FILE="$work/port"
executable="Diagram Studio Debug.app/Contents/MacOS/DiagramStudio"
pid=""
# Quits the app that this script launched: through the server, or by its
# PID when the server does not answer. Other copies of the app keep running.
stop_app() {
  [[ -n "$pid" ]] && kill -0 "$pid" 2>/dev/null || return 0
  Scripts/debug-client.sh quit >/dev/null 2>&1 || true
  for _ in $(seq 50); do
    kill -0 "$pid" 2>/dev/null || return 0
    sleep 0.1
  done
  kill "$pid" 2>/dev/null || true
}
cleanup() {
  stop_app
  rm -rf "$work"
}
trap cleanup EXIT

client() { Scripts/debug-client.sh "$@"; }
# Reads one value from a JSON reply on standard input.
field() { /usr/bin/plutil -extract "$1" raw -o - -- -; }
fail() {
  echo "FAIL: $1" >&2
  client windows >&2 2>/dev/null || true
  exit 1
}
# Waits up to 20 seconds until a command prints "true".
wait_for() {
  local end=$((SECONDS + 20))
  while ((SECONDS < end)); do
    [[ "$("$@" 2>/dev/null || true)" == true ]] && return 0
    sleep 0.1
  done
  return 1
}

# Launches the executable directly, so the app does not become active. The
# windows of the last run come back, as after a normal relaunch. macOS keeps
# the windows of an app that quits only when "Close windows when quitting an
# application" is off in System Settings > Desktop & Dock. The argument turns
# it off for this app only, and only while the check runs.
launch() {
  rm -f "$work/port"
  "$executable" -NSQuitAlwaysKeepsWindows YES 2>>"$work/log" &
  pid=$!
  disown
  for _ in $(seq 100); do
    [[ -s "$work/port" ]] && break
    sleep 0.1
  done
  [[ -s "$work/port" ]] || { cat "$work/log" >&2; fail "the server did not start"; }
}

quit() {
  client quit >/dev/null
  for _ in $(seq 100); do
    kill -0 "$pid" 2>/dev/null || return 0
    sleep 0.1
  done
  fail "the app did not quit"
}

# The id of the window that shows a file, or the untitled window.
window_for() {
  local windows index id file title
  windows="$(client windows)"
  for index in $(seq 0 19); do
    id="$(field "windows.$index.id" <<<"$windows" 2>/dev/null)" || break
    # An untitled window has no file.
    file="$(field "windows.$index.file" <<<"$windows" 2>/dev/null || true)"
    title="$(field "windows.$index.title" <<<"$windows")"
    if [[ "$file" == "$1" || ( "$1" == untitled && "$title" == Untitled* ) ]]; then
      echo "$id"
      return
    fi
  done
  return 1
}

# Waits for the window of a file, or of the untitled document, to come back.
wait_window() {
  for _ in $(seq 100); do
    window_for "$1" && return 0
    sleep 0.1
  done
  return 1
}

close_all() {
  local windows id
  windows="$(client windows)"
  for index in $(seq 0 19); do
    id="$(field "windows.$index.id" <<<"$windows" 2>/dev/null)" || break
    client close "{\"window\": $id, \"discard\": true}" >/dev/null || true
  done
}

editor_state() { client eval "{\"window\": $1, \"editor\": \"$2\", \"script\": \"return JSON.stringify(window.diagramStudio?.viewState?.() ?? null)\"}" | field results.0.value; }
ready() { client eval "{\"window\": $1, \"editor\": \"$2\", \"script\": \"return window.diagramStudio?.ready === true && $3\"}" | field results.0.value; }

# Test documents: long enough to scroll.
{
  echo "# Restore check"
  for section in $(seq 1 30); do
    printf '\n## Section %s\n\n' "$section"
    for line in 1 2 3; do echo "Paragraph $line of section $section with enough words to fill a line or two of the editor."; echo; done
  done
} >"$work/notes.md"
printf '# Inspector check\n\nText before the diagram.\n\n```mermaid\nflowchart LR\n  A --> B\n```\n' >"$work/inspect.md"
{
  echo "flowchart TD"
  for node in $(seq 1 120); do echo "  N$node --> N$((node + 1))"; done
} >"$work/flow.mmd"

launch
# Windows of an earlier check may come back; start without them.
close_all

notes="$(client open "{\"path\": \"$work/notes.md\"}" | field id)"
inspect="$(client open "{\"path\": \"$work/inspect.md\"}" | field id)"
flow="$(client open "{\"path\": \"$work/flow.mmd\"}" | field id)"
untitled="$(client new '{"kind": "markdown"}' | field id)"
# Close the untitled diagram that the app opens at launch, if any.
windows="$(client windows)"
for index in $(seq 0 19); do
  other="$(field "windows.$index.id" <<<"$windows" 2>/dev/null)" || break
  [[ " $notes $inspect $flow $untitled " == *" $other "* ]] || client close "{\"window\": $other, \"discard\": true}" >/dev/null
done

wait_for ready "$notes" markdown "document.querySelector('.ProseMirror')?.textContent.includes('Section 30')" || fail "notes.md did not load"
wait_for ready "$inspect" markdown "document.querySelector('.plantuml-card') !== null" || fail "inspect.md did not load"
wait_for ready "$flow" source "document.querySelector('.cm-content')?.textContent.includes('N1 --> N2')" || fail "flow.mmd did not load"
wait_for ready "$untitled" markdown "true" || fail "the untitled document did not load"

# Markdown: select a word in section 12, then scroll.
client focus "{\"window\": $notes, \"editor\": \"markdown\"}" >/dev/null
client eval "{\"window\": $notes, \"editor\": \"markdown\", \"script\": \"const root = document.querySelector('.ProseMirror'); root.focus(); const paragraph = [...root.querySelectorAll('p')].find(item => item.textContent.startsWith('Paragraph 2 of section 12')); const text = paragraph.firstChild; getSelection().setBaseAndExtent(text, 10, text, 20)\"}" >/dev/null
sleep 0.3
client eval "{\"window\": $notes, \"editor\": \"markdown\", \"script\": \"document.scrollingElement.scrollTop = 900\"}" >/dev/null

# Inspector: open the diagram, as a click on it does.
client eval "{\"window\": $inspect, \"editor\": \"markdown\", \"script\": \"window.diagramStudio.revealOutlineItem({ kind: 'diagram', index: 0 })\"}" >/dev/null
wait_for sh -c "Scripts/debug-client.sh document '{\"window\": $inspect}' | /usr/bin/plutil -extract inspectedDiagram raw -o - -- - | sed 's/^0$/true/'" || fail "the inspector did not open"

# Mermaid: move the cursor down and select two lines, scroll, and zoom.
client focus "{\"window\": $flow, \"editor\": \"source\"}" >/dev/null
for _ in 1 2 3 4 5; do client key "{\"window\": $flow, \"key\": \"down\"}" >/dev/null; done
client key "{\"window\": $flow, \"key\": \"down\", \"modifiers\": [\"shift\"]}" >/dev/null
client key "{\"window\": $flow, \"key\": \"down\", \"modifiers\": [\"shift\"]}" >/dev/null
sleep 0.3
client eval "{\"window\": $flow, \"editor\": \"source\", \"script\": \"document.querySelector('.cm-scroller').scrollTop = 500\"}" >/dev/null
wait_for sh -c "Scripts/debug-client.sh document '{\"window\": $flow}' | /usr/bin/plutil -extract previewZoom raw -o - -- - >/dev/null && echo true" || fail "the Mermaid preview did not render"
client zoom "{\"window\": $flow, \"zoom\": 1.5}" >/dev/null

# Untitled: type some text.
client focus "{\"window\": $untitled, \"editor\": \"markdown\"}" >/dev/null
client eval "{\"window\": $untitled, \"editor\": \"markdown\", \"script\": \"document.querySelector('.ProseMirror').focus()\"}" >/dev/null
client type "{\"window\": $untitled, \"text\": \"Untitled restore text\"}" >/dev/null
wait_for sh -c "Scripts/debug-client.sh document '{\"window\": $untitled}' | /usr/bin/plutil -extract text raw -o - -- - | grep -q 'Untitled restore text' && echo true" || fail "typing did not reach the untitled document"

# Let the editors report their view state, then record it.
sleep 1
notes_state="$(editor_state "$notes" markdown)"
flow_state="$(editor_state "$flow" source)"
notes_frame="$(client document "{\"window\": $notes}" | field frame.0)"
echo "Before: notes $notes_state, flow $flow_state"
[[ "$notes_state" == *'"scrollTop":900'* ]] || fail "notes.md did not scroll: $notes_state"
[[ "$flow_state" != *'"anchor":0,'* ]] || fail "flow.mmd did not move the cursor: $flow_state"

[[ "$(client windows | field active)" == false ]] || fail "the app became active"
quit
launch

notes="$(wait_window "$work/notes.md")" || fail "notes.md did not come back"
inspect="$(wait_window "$work/inspect.md")" || fail "inspect.md did not come back"
flow="$(wait_window "$work/flow.mmd")" || fail "flow.mmd did not come back"
untitled="$(wait_window untitled)" || fail "the untitled document did not come back"
# The untitled diagram that SwiftUI opens at launch closes again.
sleep 0.5
client windows | field windows.3.id >/dev/null || fail "a window is missing"
! client windows | field windows.4.id >/dev/null 2>&1 || fail "the app opened a window that was not there before"
wait_for ready "$notes" markdown "document.querySelector('.ProseMirror')?.textContent.includes('Section 30')" || fail "notes.md did not load again"
wait_for ready "$flow" source "document.querySelector('.cm-content') !== null" || fail "flow.mmd did not load again"
sleep 1

after="$(editor_state "$notes" markdown)"
[[ "$after" == "$notes_state" ]] || fail "notes.md shows $after instead of $notes_state"
echo "notes.md: scroll position and selection restored"
after="$(editor_state "$flow" source)"
[[ "$after" == "$flow_state" ]] || fail "flow.mmd shows $after instead of $flow_state"
echo "flow.mmd: scroll position and selection restored"
zoom="$(client document "{\"window\": $flow}" | field previewZoom)"
[[ "$zoom" == 1.5 || "$zoom" == 1.500000 ]] || fail "the preview zoom is $zoom instead of 1.5"
echo "flow.mmd: preview zoom restored"
wait_for sh -c "Scripts/debug-client.sh document '{\"window\": $inspect}' | /usr/bin/plutil -extract inspectedDiagram raw -o - -- - | sed 's/^0$/true/'" || fail "the inspector did not open again"
echo "inspect.md: inspector restored"
text="$(client document "{\"window\": $untitled}" | field text)"
[[ "$text" == *"Untitled restore text"* ]] || fail "the untitled document has lost its text: $text"
echo "Untitled document restored"
frame="$(client document "{\"window\": $notes}" | field frame.0)"
[[ "$frame" == "$notes_frame" ]] || fail "the window moved from x $notes_frame to $frame"
[[ "$(client windows | field active)" == false ]] || fail "the app became active"

# At launch the system can restore a window and open its file again. The
# second document closes, so the file shows in one window.
count="$(client open "{\"path\": \"$work/notes.md\", \"duplicate\": true}" | field documents)"
[[ "$count" == 1 ]] || fail "notes.md is open in $count documents"
echo "notes.md: opened twice, shown in one window"

# Leave no windows for the next run.
close_all
quit
echo "Restore state check passed."
