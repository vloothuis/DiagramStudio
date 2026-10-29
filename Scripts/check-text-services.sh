#!/bin/bash
# Checks the macOS text services of the three editors through the debug
# control server: the Markdown editor, the source editor of a diagram file
# and the inspector's source editor. It builds the debug app and checks
#
# - the `spellcheck` and `lang` that WebKit sees in each editor, and the
#   Writing Tools behaviour of each web view;
# - that the Edit menu's Spelling and Grammar, Substitutions, Transformations
#   and Speech items are enabled in each editor;
# - that Check Document Now finds the misspelt words in Dutch and English
#   text, without changing the spelling language;
# - that Make Upper Case changes the text in both kinds of editor.
#
# Menu items are validated for the window that the server names, not only
# for the key window, so this works with the app in the background. It does
# not choose Start Speaking, which would speak aloud, and it does not learn
# or ignore words, which would change the user's dictionary. Run it from the
# repository root. Screenshots go to .ignored/text-services.
set -euo pipefail
cd "$(dirname "$0")/.."
./build-app.sh --debug >/dev/null 2>&1 || ./build-app.sh --debug

work="$(cd "$(mktemp -d)" && pwd -P)"
shots=".ignored/text-services"
mkdir -p "$shots"
export DIAGRAMSTUDIO_DEBUG_PORT=0 DIAGRAMSTUDIO_DEBUG_PORT_FILE="$work/port"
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
  exit 1
}
# Runs a script in an editor of a window and prints its value. The script
# may not contain double quotes or backslashes.
js() { client eval "{\"window\": $1, \"editor\": \"$2\", \"script\": \"$3\"}" | field results.0.value; }
# The Writing Tools behaviour of an editor's web view.
writing_tools() { client eval "{\"window\": $1, \"editor\": \"$2\", \"script\": \"return 0\"}" | field results.0.writingTools; }
menu() { client menu "{\"window\": $1, \"path\": $2}"; }
# Waits up to 10 seconds until a command prints the expected text.
expect() {
  local expected="$1" message="$2" value=""
  shift 2
  local end=$((SECONDS + 10))
  while ((SECONDS < end)); do
    value="$("$@" 2>/dev/null || true)"
    [[ "$value" == "$expected" ]] && return 0
    sleep 0.2
  done
  fail "$message: expected '$expected', got '$value'"
}
# The spellcheck and lang that apply to the first element that matches.
attributes() { js "$1" "$2" "const element = document.querySelector('$3'); return element.spellcheck + ' ' + JSON.stringify(element.closest('[lang]')?.getAttribute('lang') ?? null)"; }
text() { client document "{\"window\": $1}" | field text; }

printf '# Notities\n\nDit is een zin met een fout: de kat zit op de mat en loopt wegg.\n\nThis is an English sentence with a mistke in it.\n\nInline `codde` here.\n\n```plantuml\n@startuml\nAlice -> Bob: helo wrold\n@enduml\n```\n' >"$work/notes.md"
printf '@startuml\nAlice -> Bob: helo wrold\n@enduml\n' >"$work/diagram.puml"

"Diagram Studio Debug.app/Contents/MacOS/DiagramStudio" -ApplePersistenceIgnoreState YES 2>"$work/log" &
pid=$!
for _ in $(seq 100); do
  [[ -s "$work/port" ]] && break
  sleep 0.1
done
[[ -s "$work/port" ]] || { cat "$work/log" >&2; fail "the server did not start"; }

notes="$(client open "{\"path\": \"$work/notes.md\"}" | field id)"
diagram="$(client open "{\"path\": \"$work/diagram.puml\"}" | field id)"
expect true "the Markdown editor did not load" js "$notes" markdown "return window.diagramStudio?.ready === true && document.querySelector('.ProseMirror')?.textContent.includes('mistke')"
expect true "the source editor did not load" js "$diagram" source "return document.querySelector('.cm-content')?.textContent.includes('wrold') === true"

# Spelling and language as WebKit sees them.
expect 'true ""' "Markdown text is not checked, or has a language" attributes "$notes" markdown ".ProseMirror p"
expect 'false ""' "inline code is checked" attributes "$notes" markdown ".ProseMirror p code"
expect en "the page is not in the app's language" js "$notes" markdown "return document.documentElement.lang"
expect 'false "en"' "the source editor is checked" attributes "$diagram" source ".cm-content"
expect off "the source editor corrects spelling" js "$diagram" source "return document.querySelector('.cm-content').getAttribute('autocorrect')"
echo "Markdown text is checked and its language is unknown; code and the source editor are not checked"

# Writing Tools: complete in the Markdown editor, none for diagram code.
if [[ "$(sw_vers -productVersion | cut -d. -f1)" -ge 15 ]]; then
  expect complete "the Markdown editor's Writing Tools" writing_tools "$notes" markdown
  expect none "the source editor's Writing Tools" writing_tools "$diagram" source
fi

# The Edit menu's text items are enabled in each editor. Transformations
# need a selection, so each editor selects a word first.
items=(
  '"Spelling and Grammar", "Show Spelling and Grammar"' '"Spelling and Grammar", "Check Document Now"'
  '"Spelling and Grammar", "Check Spelling While Typing"' '"Spelling and Grammar", "Check Grammar With Spelling"'
  '"Substitutions", "Show Substitutions"' '"Substitutions", "Smart Quotes"' '"Substitutions", "Smart Dashes"'
  '"Substitutions", "Smart Links"' '"Substitutions", "Text Replacement"'
  '"Transformations", "Make Upper Case"' '"Transformations", "Make Lower Case"' '"Transformations", "Capitalize"'
  '"Speech", "Start Speaking"'
)
check_items() {
  local window="$1" editor="$2" item
  client focus "{\"window\": $window, \"editor\": \"$editor\"}" >/dev/null
  for item in "${items[@]}"; do
    expect true "Edit > ${item//\"/} is disabled in the $3" sh -c "Scripts/debug-client.sh menu '{\"window\": $window, \"path\": [\"Edit\", $item]}' | /usr/bin/plutil -extract enabled raw -o - -- -"
  done
  echo "The Edit menu's text items are enabled in the $3"
}
select_in_code() { js "$1" source "const view = document.querySelector('.cm-content').cmTile.root.view; view.focus(); const from = view.state.doc.toString().indexOf('$2'); view.dispatch({ selection: { anchor: from, head: from + '$2'.length } }); return true" >/dev/null; }
select_in_markdown() { js "$1" markdown "const root = document.querySelector('.ProseMirror'); root.focus(); const walker = document.createTreeWalker(root, NodeFilter.SHOW_TEXT); let node; while ((node = walker.nextNode()) && !node.data.includes('$2')) {} const at = node.data.indexOf('$2'); getSelection().setBaseAndExtent(node, at, node, at + '$2'.length); return true" >/dev/null; }

select_in_code "$diagram" Alice
check_items "$diagram" source "source editor"

# The inspector's source editor.
client eval "{\"window\": $notes, \"editor\": \"markdown\", \"script\": \"window.diagramStudio.revealOutlineItem({ kind: 'diagram', index: 0 })\"}" >/dev/null
expect true "the inspector did not open" js "$notes" source "return document.querySelector('.cm-content')?.textContent.includes('wrold') === true"
expect 'false "en"' "the inspector is checked" attributes "$notes" source ".cm-content"
if [[ "$(sw_vers -productVersion | cut -d. -f1)" -ge 15 ]]; then
  expect none "the inspector's Writing Tools" writing_tools "$notes" source
fi
echo "Writing Tools: complete in the Markdown editor, none in the source editor and the inspector"
# The inspector closes when the Markdown editor takes the selection, so it
# comes first.
select_in_code "$notes" Alice
check_items "$notes" source "inspector"

select_in_markdown "$notes" mistke
check_items "$notes" markdown "Markdown editor"

# Check Document Now selects the next misspelt word. The spelling checker
# finds the language of each sentence, so Dutch and English words pass.
client focus "{\"window\": $notes, \"editor\": \"markdown\"}" >/dev/null
js "$notes" markdown "const root = document.querySelector('.ProseMirror'); root.focus(); getSelection().collapse(root.querySelector('h1').firstChild, 0); return true" >/dev/null
for word in wegg mistke; do
  client perform-menu "{\"window\": $notes, \"path\": [\"Edit\", \"Spelling and Grammar\", \"Check Document Now\"]}" >/dev/null
  expect "$word" "Check Document Now did not find '$word'" js "$notes" markdown "return getSelection().toString()"
done
echo "Check Document Now finds 'wegg' in Dutch text and 'mistke' in English text"
client screenshot "{\"window\": $notes, \"path\": \"$PWD/$shots/markdown-spelling.png\", \"drawn\": true}" >/dev/null

# Make Upper Case changes the selected word in both kinds of editor.
select_in_markdown "$notes" mistke
client perform-menu "{\"window\": $notes, \"path\": [\"Edit\", \"Transformations\", \"Make Upper Case\"]}" >/dev/null
expect true "Make Upper Case did not change the Markdown text" sh -c "Scripts/debug-client.sh document '{\"window\": $notes}' | /usr/bin/plutil -extract text raw -o - -- - | grep -q 'a MISTKE in' && echo true"
select_in_code "$diagram" Alice
client focus "{\"window\": $diagram, \"editor\": \"source\"}" >/dev/null
client perform-menu "{\"window\": $diagram, \"path\": [\"Edit\", \"Transformations\", \"Make Upper Case\"]}" >/dev/null
expect true "Make Upper Case did not change the diagram source" sh -c "Scripts/debug-client.sh document '{\"window\": $diagram}' | /usr/bin/plutil -extract text raw -o - -- - | grep -q '^ALICE ->' && echo true"
echo "Make Upper Case works in the Markdown editor and the source editor"

[[ "$(client windows | field active)" == false ]] || fail "the app became active"
client close "{\"window\": $notes, \"discard\": true}" >/dev/null
client close "{\"window\": $diagram, \"discard\": true}" >/dev/null
echo "All text service checks passed."
