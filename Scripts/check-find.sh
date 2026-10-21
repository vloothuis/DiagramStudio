#!/bin/bash
# Checks Edit > Find in both editors through the debug control server. It
# builds the debug app, opens a Markdown file and a PlantUML file, and uses
# the Find commands with their keys: ⌘F, ⌥⌘F, ⌘G, ⇧⌘G, ⌘E and ⌘J. It checks
# the find bar, the highlighted matches, the selection, Replace and Replace
# All with their undo steps, and that diagram fences in the Markdown editor
# are not searched. The app stays in the background throughout. The check
# keeps the find pasteboard, which Find shares with other apps, and puts it
# back at the end. Run it from the repository root.
set -euo pipefail
cd "$(dirname "$0")/.."
./build-app.sh --debug >/dev/null 2>&1 || ./build-app.sh --debug

work="$(cd "$(mktemp -d)" && pwd -P)"
export DIAGRAMSTUDIO_DEBUG_PORT=0 DIAGRAMSTUDIO_DEBUG_PORT_FILE="$work/port"
pid=""
saved_find="$(pbpaste -pboard find 2>/dev/null || true)"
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
  printf '%s' "$saved_find" | pbcopy -pboard find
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
key() { client key "{\"window\": $1, \"key\": \"$2\", \"modifiers\": $3}" >/dev/null; }
menu() { client menu "{\"window\": $1, \"path\": $2}"; }
# Waits up to 10 seconds until a command prints the expected text.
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

# The bar's state in an editor: whether it is open, its status and whether
# the replace row shows.
bar() { js "$1" "$2" "const bar = document.querySelector('.find-bar'); return bar?.isConnected ? [bar.querySelector('.find-bar-status').textContent, bar.querySelectorAll('.find-bar-row')[1].hidden ? 'find' : 'replace'].join(' / ') : 'closed'"; }
# Sets a field of the bar, as typing does.
set_field() { js "$1" "$2" "const input = document.querySelector('.find-bar input[placeholder=$3]'); input.value = '$4'; input.dispatchEvent(new Event('input')); return true" >/dev/null; }
click() { js "$1" "$2" "[...document.querySelectorAll('.find-bar button')].find(button => button.getAttribute('aria-label') === '$3').click(); return true" >/dev/null; }
text() { client document "{\"window\": $1}" | field text; }
# Whether the document's text matches a pattern, such as "*pear pie*".
contains() {
  local value
  value="$(text "$1")"
  # shellcheck disable=SC2053
  [[ "$value" == $2 ]] && echo true || echo false
}
undo_title() { client document "{\"window\": $1}" | field undo.title; }

{
  printf '# Find check\n\nApple pie and apple tart. Pineapple.\n\n'
  printf '```plantuml\n@startuml\nApple -> Bob\n@enduml\n```\n\n'
  for line in $(seq 60); do printf 'Filler paragraph %s.\n\n' "$line"; done
  printf 'Last apple.\n'
} >"$work/find.md"
printf '@startuml\nAlice -> Bob: apple\nBob -> Alice: Apple pie\n@enduml\n' >"$work/find.puml"
printf '' | pbcopy -pboard find

"Diagram Studio Debug.app/Contents/MacOS/DiagramStudio" -ApplePersistenceIgnoreState YES 2>"$work/log" &
pid=$!
for _ in $(seq 100); do
  [[ -s "$work/port" ]] && break
  sleep 0.1
done
[[ -s "$work/port" ]] || { cat "$work/log" >&2; fail "the server did not start"; }

doc="$(client open "{\"path\": \"$work/find.md\"}" | field id)"
expect true "the Markdown editor did not load" js "$doc" markdown "return window.diagramStudio?.ready === true && document.querySelector('.ProseMirror')?.textContent.includes('Last apple')"
client focus "{\"window\": $doc, \"editor\": \"markdown\"}" >/dev/null
js "$doc" markdown "const root = document.querySelector('.ProseMirror'); root.focus(); getSelection().collapse(root.querySelector('h1').firstChild, 0); return true" >/dev/null

# The Find items are enabled in the Markdown editor, with their keys.
for item in "Find…:f" "Find and Replace…:f" "Find Next:g" "Find Previous:g" "Use Selection for Find:e" "Jump to Selection:j"; do
  reply="$(menu "$doc" "[\"Edit\", \"Find\", \"${item%:*}\"]")"
  [[ "$(field enabled <<<"$reply")" == true ]] || fail "Edit > Find > ${item%:*} is disabled in the Markdown editor"
  [[ "$(field keyEquivalent <<<"$reply")" == "${item#*:}" ]] || fail "${item%:*} has the key $(field keyEquivalent <<<"$reply")"
done
echo "The Find items are enabled in the Markdown editor"

# ⌘F shows the bar with the focus in its search field, and typing finds as
# you type, ignoring case. The diagram fence is not searched.
key "$doc" f '["cmd"]'
expect " / find" "⌘F did not show the find bar" bar "$doc" markdown
expect true "the search field does not have the focus" js "$doc" markdown "return document.activeElement === document.querySelector('.find-bar input[type=search]')"
client type "{\"window\": $doc, \"text\": \"apple\"}" >/dev/null
expect "1 of 4 / find" "typing did not find the first match" bar "$doc" markdown
expect 4 "the matches are not highlighted" js "$doc" markdown "return document.querySelectorAll('.ProseMirror-search-match, .ProseMirror-active-search-match').length"
[[ "$(pbpaste -pboard find)" == apple ]] || fail "the search string is not on the find pasteboard"
key "$doc" g '["cmd"]'
expect "2 of 4 / find" "⌘G did not find the next match" bar "$doc" markdown
key "$doc" g '["cmd", "shift"]'
expect "1 of 4 / find" "⇧⌘G did not find the previous match" bar "$doc" markdown
key "$doc" return '["shift"]'
expect "4 of 4 / find" "⇧Return did not wrap to the last match" bar "$doc" markdown
expect true "the last match is not scrolled into view" js "$doc" markdown "const top = document.querySelector('.ProseMirror-active-search-match').getBoundingClientRect().top; return top > document.querySelector('.find-bar').offsetHeight && top < innerHeight"
js "$doc" markdown "document.querySelectorAll('.find-bar input[type=checkbox]')[1].click(); return true" >/dev/null
expect "3 of 3 / find" "Whole Words still finds Pineapple" bar "$doc" markdown
js "$doc" markdown "document.querySelectorAll('.find-bar input[type=checkbox]')[1].click(); document.querySelectorAll('.find-bar input[type=checkbox]')[0].click(); return true" >/dev/null
expect "3 of 3 / find" "turning off Ignore Case still finds Apple" bar "$doc" markdown
js "$doc" markdown "document.querySelectorAll('.find-bar input[type=checkbox]')[0].click(); return true" >/dev/null
echo "⌘F, typing, ⌘G, ⇧⌘G, Return and the options find and highlight the matches"

# Escape closes the bar and gives the editor its selection back.
key "$doc" escape '[]'
expect closed "Escape did not close the bar" bar "$doc" markdown
expect 0 "the highlights stayed" js "$doc" markdown "return document.querySelectorAll('.ProseMirror-search-match, .ProseMirror-active-search-match').length"
expect true "the editor did not get the focus back" js "$doc" markdown "return document.activeElement === document.querySelector('.ProseMirror')"

# ⌘E puts the selection on the find pasteboard, ⌘G then finds it with the
# bar closed, and ⌘J scrolls the selection back into view.
js "$doc" markdown "const text = [...document.querySelectorAll('.ProseMirror p')].find(item => item.textContent.startsWith('Apple pie')).firstChild; getSelection().setBaseAndExtent(text, 20, text, 24); return true" >/dev/null
expect tart "the selection is not tart" js "$doc" markdown "return getSelection().toString()"
key "$doc" e '["cmd"]'
expect tart "⌘E did not put the selection on the find pasteboard" pbpaste -pboard find
expect 0 "⌘E made inline code" js "$doc" markdown "return document.querySelectorAll('.ProseMirror code').length"
printf 'Last' | pbcopy -pboard find
key "$doc" g '["cmd"]'
expect Last "⌘G did not find the search string of the find pasteboard" js "$doc" markdown "return getSelection().toString()"
js "$doc" markdown "document.scrollingElement.scrollTop = 0; return true" >/dev/null
key "$doc" j '["cmd"]'
expect true "⌘J did not scroll to the selection" js "$doc" markdown "const top = getSelection().getRangeAt(0).getBoundingClientRect().top; return top > 0 && top < innerHeight"
expect closed "⌘G or ⌘E opened the bar" bar "$doc" markdown
echo "⌘E, ⌘G with the find pasteboard and ⌘J work"

# Replace changes one match per step, and each step is one undo step.
js "$doc" markdown "const root = document.querySelector('.ProseMirror'); getSelection().collapse(root.querySelector('h1').firstChild, 0); return true" >/dev/null
key "$doc" f '["cmd", "option"]'
expect "1 match / replace" "⌥⌘F did not show the replace field with the shared search string" bar "$doc" markdown
set_field "$doc" markdown Find apple
set_field "$doc" markdown Replace pear
# Typing the search string selected the first match, so Replace replaces it
# and selects the next one.
expect "1 of 4 / replace" "the search string did not select the first match" bar "$doc" markdown
click "$doc" markdown Replace
expect "1 of 3 / replace" "Replace did not select the next match" bar "$doc" markdown
click "$doc" markdown Replace
expect "1 of 2 / replace" "two Replaces did not leave two matches" bar "$doc" markdown
expect true "Replace did not change the document" contains "$doc" "*pear pie and pear tart. Pineapple.*"
expect "Undo Replace" "the Edit menu does not name the replace" undo_title "$doc"
client perform-menu "{\"window\": $doc, \"path\": [\"Edit\", \"Undo\"]}" >/dev/null
expect true "Undo did not take back one Replace" js "$doc" markdown "return document.querySelector('.ProseMirror').textContent.includes('pear pie and apple tart')"
click "$doc" markdown "Replace All"
expect "Not found / replace" "Replace All left matches" bar "$doc" markdown
expect true "Replace All did not replace every match outside the diagram" contains "$doc" "*Pinepear.*Apple -> Bob*Last pear.*"
expect "Undo Replace All" "the Edit menu does not name Replace All" undo_title "$doc"
client perform-menu "{\"window\": $doc, \"path\": [\"Edit\", \"Undo\"]}" >/dev/null
expect true "one Undo did not take back Replace All" js "$doc" markdown "const text = document.querySelector('.ProseMirror').textContent; return text.includes('pear pie and apple tart. Pineapple.') && text.includes('Last apple.')"
client perform-menu "{\"window\": $doc, \"path\": [\"Edit\", \"Undo\"]}" >/dev/null
expect false "the document is edited after undoing every replace" sh -c "Scripts/debug-client.sh document '{\"window\": $doc}' | /usr/bin/plutil -extract edited raw -o - -- -"
click "$doc" markdown Done
expect closed "Done did not close the bar" bar "$doc" markdown
echo "Replace and Replace All are one undo step each and skip the diagram"

# The source editor has the same bar and commands.
source="$(client open "{\"path\": \"$work/find.puml\"}" | field id)"
expect true "the source editor did not load" js "$source" source "return document.querySelector('.cm-content')?.textContent.includes('Alice') === true"
client focus "{\"window\": $source, \"editor\": \"source\"}" >/dev/null
key "$source" f '["cmd"]'
expect "2 matches / find" "⌘F did not show the find bar with the shared search string in the source editor" bar "$source" source
client type "{\"window\": $source, \"text\": \"apple\"}" >/dev/null
expect "1 of 2 / find" "typing did not find the first match in the source editor" bar "$source" source
key "$source" g '["cmd"]'
expect "2 of 2 / find" "⌘G did not find the next match in the source editor" bar "$source" source
key "$source" f '["cmd", "option"]'
set_field "$source" source Replace pear
click "$source" source "Replace All"
expect "Not found / replace" "Replace All left matches in the source editor" bar "$source" source
expect true "Replace All did not change the source" contains "$source" "*Bob: pear*Alice: pear pie*"
expect "Undo Replace All" "the Edit menu does not name Replace All in the source editor" undo_title "$source"
client perform-menu "{\"window\": $source, \"path\": [\"Edit\", \"Undo\"]}" >/dev/null
expect true "one Undo did not take back Replace All in the source editor" sh -c "Scripts/debug-client.sh document '{\"window\": $source}' | /usr/bin/plutil -extract text raw -o - -- - | grep -q 'Bob: apple' && echo true"
key "$source" escape '[]'
expect closed "Escape did not close the bar in the source editor" bar "$source" source
# Find selects Bob, then ⌘E puts the selection on the find pasteboard.
key "$source" f '["cmd"]'
client type "{\"window\": $source, \"text\": \"Bob\"}" >/dev/null
expect "1 of 2 / find" "typing did not find Bob in the source editor" bar "$source" source
key "$source" escape '[]'
printf 'other' | pbcopy -pboard find
key "$source" e '["cmd"]'
expect Bob "⌘E did not use the source editor's selection" pbpaste -pboard find
echo "The source editor finds, replaces and uses the selection the same way"

[[ "$(client windows | field active)" == false ]] || fail "the app became active and could have taken the keyboard"
client quit >/dev/null
for _ in $(seq 50); do
  kill -0 "$pid" 2>/dev/null || break
  sleep 0.1
done
echo "Find check passed."
