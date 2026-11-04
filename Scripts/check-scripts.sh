#!/bin/bash
# Checks the Scripts menu through the debug control server. It builds the
# debug app and puts test scripts in a folder of their own in the debug
# build's scripts folder, ~/Library/Application Scripts/<debug bundle id>,
# which it removes at the end. It checks the menu, the built-in Number
# Headings with its undo step, a script on a selection in the Markdown
# editor and in the source editor of a diagram file, the environment
# variables, a failing script, a script whose output is the same, the
# progress sheet with Stop, and the Run Script action of Shortcuts. The app
# stays in the background throughout. Run it from the repository root.
set -euo pipefail
cd "$(dirname "$0")/.."
./build-app.sh --debug >/dev/null 2>&1 || ./build-app.sh --debug

app="Diagram Studio Debug.app"
identifier="$(/usr/libexec/PlistBuddy -c "Print :CFBundleIdentifier" "$app/Contents/Info.plist")"
work="$(cd "$(mktemp -d)" && pwd -P)"
export DIAGRAMSTUDIO_DEBUG_PORT=0 DIAGRAMSTUDIO_DEBUG_PORT_FILE="$work/port"
folder_name="Check $$"
scripts="$HOME/Library/Application Scripts/$identifier/$folder_name"
pid=""
check_document_before=""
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
  if [[ -n "$check_document_before" && -s "$work/port" ]]; then
    Scripts/debug-client.sh set-check-document "{\"enabled\": $check_document_before}" >/dev/null 2>&1 || true
  fi
  stop_app
  rm -rf "$work" "$scripts"
}
trap cleanup EXIT

client() { Scripts/debug-client.sh "$@"; }
field() { /usr/bin/plutil -extract "$1" raw -o - -- -; }
fail() {
  echo "FAIL: $1" >&2
  exit 1
}
js() { client eval "{\"window\": $1, \"editor\": \"$2\", \"script\": \"$3\"}" | field results.0.value; }
expect() {
  local expected="$1" message="$2" value=""
  shift 2
  local end=$((SECONDS + 10))
  while ((SECONDS < end)); do
    value="$("$@" 2>/dev/null || true)"
    [[ "$value" == "$expected" ]] && return 0
    sleep 0.1
  done
  fail "$message: expected '$expected', got '$value'"
}
text() { client document "{\"window\": $1}" | field text; }
# The text without backslashes: Milkdown escapes the "_" in a temporary
# folder's path when it writes the output as Markdown.
plain_text() { text "$1" | tr -d '\\'; }
undo_title() { client document "{\"window\": $1}" | field undo.title; }
# Runs a script by name and prints the reply.
run() { client run-script "{\"window\": $1, \"name\": \"$2\"}"; }

mkdir -p "$scripts"
printf '#!/bin/sh\ntr a-z A-Z\n' >"$scripts/10 Upper.sh"
printf '#!/bin/sh\nprintf "%%s|%%s|%%s|%%s|%%s\\n" "$DIAGRAM_STUDIO_FILE" "$DIAGRAM_STUDIO_KIND" "$DIAGRAM_STUDIO_INPUT" "$DIAGRAM_STUDIO_FIRST_LINE" "$DIAGRAM_STUDIO_LAST_LINE"\n' >"$scripts/20 Show Context.sh"
printf '#!/bin/sh\necho "Something went wrong" >&2\necho "on line 2" >&2\nexit 3\n' >"$scripts/30 Fail.sh"
printf '#!/bin/sh\ncat\n' >"$scripts/40 Same.sh"
printf '#!/bin/sh\nsleep 30\ncat\n' >"$scripts/50 Slow.sh"
chmod +x "$scripts"/*.sh

printf '# Script Check\n\nIntro text here.\n\n## 3 Goals\n\n```plantuml\n## Not a heading\n```\n\n## Risks\n' >"$work/check.md"
printf '@startuml\nAlice -> Bob\nBob -> Alice\n@enduml\n' >"$work/check.puml"

"$app/Contents/MacOS/DiagramStudio" -ApplePersistenceIgnoreState YES 2>"$work/log" &
pid=$!
for _ in $(seq 100); do
  [[ -s "$work/port" ]] && break
  sleep 0.1
done
[[ -s "$work/port" ]] || { cat "$work/log" >&2; fail "the server did not start"; }
# The underlines of the writing checks split the text into more nodes than
# the selections below expect, so the checks are off while this runs.
check_document_before="$(client checkers | field checkDocument)"
client set-check-document '{"enabled": false}' >/dev/null

doc="$(client open "{\"path\": \"$work/check.md\"}" | field id)"
expect true "the Markdown editor did not load" js "$doc" markdown "return window.diagramStudio?.ready === true && document.querySelector('.ProseMirror')?.textContent.includes('Risks')"

client focus "{\"window\": $doc, \"editor\": \"markdown\"}" >/dev/null

# The menu comes after the Table menu, with the folder as a submenu, the
# built-in scripts and the folder commands.
menus="$(client menus)"
titles="$(/usr/bin/plutil -extract menus json -o - -- - <<<"$menus" | /usr/bin/python3 -c 'import json,sys; print(" ".join(m["title"] for m in json.load(sys.stdin)))')"
[[ "$titles" == *"Table Scripts"* ]] || fail "the Scripts menu does not follow the Table menu: $titles"
items="$(/usr/bin/plutil -extract menus json -o - -- - <<<"$menus" | /usr/bin/python3 -c 'import json,sys
def walk(items, prefix=""):
    for item in items:
        print(prefix + item["title"])
        walk(item.get("items", []), prefix + item["title"] + "/")
menu = next(m for m in json.load(sys.stdin) if m["title"] == "Scripts")
walk(menu["items"])')"
for item in "$folder_name/Upper" "$folder_name/Slow" "Number Headings" "Remove Heading Numbers" "Table of Contents" "Demote Headings" "Promote Headings" "Open Scripts Folder" "Copy Built-in Scripts to Folder"; do
  grep -qxF "$item" <<<"$items" || fail "the Scripts menu has no item $item: $items"
done
# Whether the items are enabled is not checked: SwiftUI enables them for the
# key window only, and the app stays in the background.
echo "The Scripts menu follows Table and lists the folder and the built-in scripts"

# Number Headings numbers the headings in one undo step, without the title
# and the diagram fence.
[[ "$(run "$doc" "Number Headings" | field result)" == changed ]] || fail "Number Headings did not change the document"
expect "$(printf '# Script Check\n\nIntro text here.\n\n## 1 Goals\n\n```plantuml\n## Not a heading\n```\n\n## 2 Risks\n')" "Number Headings gave the wrong text" text "$doc"
expect "Undo Number Headings" "the undo step has the wrong name" undo_title "$doc"
client perform-menu "{\"window\": $doc, \"path\": [\"Edit\", \"Undo\"]}" >/dev/null
expect "$(cat "$work/check.md")" "Undo did not restore the text" text "$doc"
echo "Number Headings numbers the headings as one undo step"

# A script whose output is the same changes nothing and adds no undo step.
before="$(undo_title "$doc")"
[[ "$(run "$doc" "Same" | field result)" == unchanged ]] || fail "the same output changed the document"
[[ "$(undo_title "$doc")" == "$before" ]] || fail "the same output added an undo step"
# A failing script changes nothing and reports standard error.
reply="$(run "$doc" "Fail")"
[[ "$(field result <<<"$reply")" == failed ]] || fail "the failing script did not fail"
[[ "$(field message <<<"$reply")" == "$(printf 'Something went wrong\non line 2')" ]] || fail "the failure message is $(field message <<<"$reply")"
[[ "$(text "$doc")" == "$(cat "$work/check.md")" ]] || fail "the failing script changed the text"
echo "The same output and a failing script change nothing"

# Without a selection the script gets the whole document and its file.
[[ "$(run "$doc" "Show Context" | field result)" == changed ]] || fail "Show Context did not change the document"
expect "$work/check.md|markdown|document|1|11" "the environment of the whole document is wrong" plain_text "$doc"
client perform-menu "{\"window\": $doc, \"path\": [\"Edit\", \"Undo\"]}" >/dev/null
expect "$(cat "$work/check.md")" "Undo did not restore the text" text "$doc"

# A selection in a paragraph: only the selection changes.
client focus "{\"window\": $doc, \"editor\": \"markdown\"}" >/dev/null
js "$doc" markdown "const node = [...document.querySelectorAll('.ProseMirror p')].find(p => p.textContent.startsWith('Intro')).firstChild; getSelection().setBaseAndExtent(node, 6, node, 10); return true" >/dev/null
expect true "the selection did not reach the editor" js "$doc" markdown "const state = window.diagramStudio.viewState(); return state.head - state.anchor === 4"
[[ "$(run "$doc" "Upper" | field result)" == changed ]] || fail "Upper did not change the selection"
expect "$(sed 's/Intro text here/Intro TEXT here/' "$work/check.md")" "Upper changed more than the selection" text "$doc"
expect "Undo Upper" "the undo step has the wrong name" undo_title "$doc"
echo "A script changes the selection in the Markdown editor"

# A selection in the source editor of a diagram file: the lines and the kind.
diagram="$(client open "{\"path\": \"$work/check.puml\"}" | field id)"
expect true "the source editor did not load" js "$diagram" source "return document.querySelector('.cm-content')?.textContent.includes('Bob -> Alice')"
client focus "{\"window\": $diagram, \"editor\": \"source\"}" >/dev/null
# CodeMirror ignores the page's selection while the app is in the
# background, so the check selects through the editor's view.
js "$diagram" source "document.querySelector('.cm-content').cmTile.root.view.dispatch({selection: {anchor: 10, head: 36}}); return true" >/dev/null
expect true "the selection did not reach the source editor" js "$diagram" source "const state = window.diagramStudio.viewState(); return state.anchor === 10 && state.head === 36"
[[ "$(run "$diagram" "Show Context" | field result)" == changed ]] || fail "Show Context did not change the diagram"
expect "$(printf '@startuml\n%s|plantuml|selection|2|3\n@enduml\n' "$work/check.puml")" "the environment of the selection is wrong" text "$diagram"
expect "Undo Show Context" "the undo step has the wrong name" undo_title "$diagram"
echo "A script gets the lines of the selection in the source editor"

# An untitled document has no file.
untitled="$(client new '{"kind": "markdown"}' | field id)"
expect true "the untitled editor did not load" js "$untitled" markdown "return window.diagramStudio?.ready === true"
[[ "$(run "$untitled" "Show Context" | field result)" == changed ]] || fail "Show Context did not change the untitled document"
expect "|markdown|document|1|1" "the environment of an untitled document is wrong" text "$untitled"
client close "{\"window\": $untitled, \"discard\": true}" >/dev/null

# A slow script shows the progress sheet after 10 seconds. The document
# cannot be edited meanwhile, and Stop leaves it as it was.
client focus "{\"window\": $doc, \"editor\": \"markdown\"}" >/dev/null
before="$(text "$doc")"
run "$doc" "Slow" >"$work/slow" 2>&1 &
slow=$!
sleep 2
client type "{\"window\": $doc, \"text\": \"xyz\"}" >/dev/null
[[ "$(text "$doc")" == "$before" ]] || fail "the document changed while a script ran"
[[ "$(run "$doc" "Upper" | field message)" == "Another script is running in this window." ]] || fail "a second script ran while one ran"
sheet() { client toolbar "{\"window\": $doc}" | /usr/bin/plutil -extract sheet json -o - -- - 2>/dev/null | /usr/bin/python3 -c 'import json,sys; print("none" if json.load(sys.stdin) is None else "sheet")' 2>/dev/null || echo none; }
[[ "$(sheet)" == none ]] || fail "the progress sheet showed before 10 seconds"
end=$((SECONDS + 15))
while ((SECONDS < end)) && [[ "$(sheet)" == none ]]; do sleep 0.5; done
[[ "$(sheet)" == sheet ]] || fail "the progress sheet did not show"
client screenshot "{\"window\": $doc, \"path\": \"$work/progress.png\", \"drawn\": true}" >/dev/null
mkdir -p .ignored/scripts && cp "$work/progress.png" .ignored/scripts/window-while-script-runs.png
client stop-script "{\"window\": $doc}" >/dev/null
wait "$slow" || true
[[ "$(field result <"$work/slow")" == stopped ]] || fail "Stop did not stop the script: $(cat "$work/slow")"
expect none "the progress sheet stayed" sheet
[[ "$(text "$doc")" == "$before" ]] || fail "the stopped script changed the document"
echo "A slow script shows the progress sheet, and Stop ends it"

# The Shortcuts action runs a script on the selection of the frontmost
# document. The step before left "TEXT" selected, which Upper does not
# change, so the action gets the lowercase "here" instead.
client close "{\"window\": $diagram, \"discard\": true}" >/dev/null
client focus "{\"window\": $doc, \"editor\": \"markdown\"}" >/dev/null
js "$doc" markdown "const node = [...document.querySelectorAll('.ProseMirror p')].find(p => p.textContent.startsWith('Intro')).firstChild; getSelection().setBaseAndExtent(node, 11, node, 15); return true" >/dev/null
expect true "the selection did not reach the editor" js "$doc" markdown "const state = window.diagramStudio.viewState(); return state.head - state.anchor === 4"
reply="$(client intent "{\"name\": \"script\", \"script\": \"$folder_name/Upper\"}")"
[[ "$(field changed <<<"$reply")" == true ]] || fail "the Run Script action did not change the document: $reply"
expect "$(sed 's/Intro TEXT here/Intro TEXT HERE/' <<<"$before")" "the Run Script action gave the wrong text" text "$doc"
client intent '{"name": "script", "script": "No Such Script"}' >"$work/missing" 2>&1 && fail "the Run Script action found a missing script"
grep -q "no script named" "$work/missing" || fail "the Run Script action gave the wrong error: $(cat "$work/missing")"
echo "The Run Script action runs a script by name"

[[ "$(client windows | field active)" == false ]] || fail "the app became active"
client close "{\"window\": $doc, \"discard\": true}" >/dev/null
echo "All script checks passed"
