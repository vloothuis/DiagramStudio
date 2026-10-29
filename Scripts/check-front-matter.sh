#!/bin/bash
# Checks YAML and TOML front matter in the Markdown editor through the debug
# control server. It builds the debug app, opens documents with front
# matter, and checks that saving keeps each file byte for byte, that an edit
# in the body keeps the front matter's text, that an edit in the front
# matter is saved and undone, that Backspace removes empty front matter,
# that a script gets the whole file, and that HTML and Word export leave the
# front matter out of the text. It saves screenshots in
# .ignored/front-matter, or in $SCREENSHOTS. The app stays in the
# background throughout. Run it from the repository root.
set -euo pipefail
cd "$(dirname "$0")/.."
./build-app.sh --debug >/dev/null 2>&1 || ./build-app.sh --debug

app="Diagram Studio Debug.app"
work="$(cd "$(mktemp -d)" && pwd -P)"
screenshots="${SCREENSHOTS:-$PWD/.ignored/front-matter}"
mkdir -p "$screenshots"
export DIAGRAMSTUDIO_DEBUG_PORT=0 DIAGRAMSTUDIO_DEBUG_PORT_FILE="$work/port"
pid=""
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
field() { /usr/bin/plutil -extract "$1" raw -o - -- -; }
fail() {
  echo "FAIL: $1" >&2
  exit 1
}
js() { client eval "{\"window\": $1, \"editor\": \"markdown\", \"script\": \"$2\"}" | field results.0.value; }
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
edited() { client document "{\"window\": $1}" | field edited; }
save() {
  client perform-menu "{\"window\": $1, \"path\": [\"File\", \"Save\"]}" >/dev/null
  expect false "the document was not saved" edited "$1"
}
key() { client key "{\"window\": $1, \"key\": \"$2\"}" >/dev/null; }
# Puts the cursor at the end of the last paragraph, or at the start of the
# front matter, and gives the editor the focus.
caret_at_end() { js "$1" "const root = document.querySelector('.ProseMirror'); root.focus(); const text = [...root.querySelectorAll('p')].pop().firstChild; getSelection().collapse(text, text.length); return true" >/dev/null; }
caret_in_front_matter() { js "$1" "const root = document.querySelector('.ProseMirror'); root.focus(); getSelection().collapse(root.querySelector('.front-matter code').firstChild, 0); return true" >/dev/null; }
# Whether the file at $1 starts with the bytes of the file at $2's first $3 bytes.
same_start() { [[ "$(head -c "$3" "$1" | xxd)" == "$(head -c "$3" "$2" | xxd)" ]] && echo true || echo false; }
open_document() {
  local id
  id="$(client open "{\"path\": \"$1\"}" | field id)"
  expect true "the Markdown editor did not load $1" js "$id" "return window.diagramStudio?.ready === true && document.querySelector('.ProseMirror')?.textContent.includes('$2')"
  client focus "{\"window\": $id, \"editor\": \"markdown\"}" >/dev/null
  echo "$id"
}

# A fence with spaces after it and a body without a blank line before it
# are not as Milkdown writes them, so they test that the file's text stays.
printf -- '---  \ntitle: "Front Matter Check"\ntags: [a, b]\nlist:\n  - one\n---\n\n# Heading\n\nBody text.\n\n## Part\n' >"$work/yaml.md"
printf -- '+++\ntitle = "TOML Check"\n+++\n\n# Heading\n\nBody text.\n' >"$work/toml.md"
cp "$work/yaml.md" "$work/yaml.original"
cp "$work/toml.md" "$work/toml.original"
front_bytes="$(head -6 "$work/yaml.original" | wc -c | tr -d ' ')"

"$app/Contents/MacOS/DiagramStudio" -ApplePersistenceIgnoreState YES 2>"$work/log" &
pid=$!
for _ in $(seq 100); do
  [[ -s "$work/port" ]] && break
  sleep 0.1
done
[[ -s "$work/port" ]] || { cat "$work/log" >&2; fail "the server did not start"; }

# The editor shows the front matter as its own first block, with its label,
# and the outline has only the heading.
doc="$(open_document "$work/yaml.md" "Body text")"
expect "front-matter|Front Matter|title: \"Front Matter Check\"" "the front matter block is wrong" js "$doc" "const block = document.querySelector('.ProseMirror > :not([contenteditable=false])'); return (block.classList.contains('front-matter') ? 'front-matter' : block.tagName) + '|' + block.dataset.label + '|' + block.textContent.split(String.fromCharCode(10))[0]"
[[ "$(js "$doc" "return [...document.querySelectorAll('.ProseMirror hr, .ProseMirror h2')].map(node => node.textContent).join('|')")" == Part ]] || fail "the front matter shows as a rule or a heading"
client screenshot "{\"window\": $doc, \"path\": \"$screenshots/yaml.png\", \"drawn\": true}" >/dev/null
echo "The editor shows YAML front matter as a block"

# Opening and saving keeps the file.
save "$doc"
cmp -s "$work/yaml.md" "$work/yaml.original" || fail "saving changed the file: $(cat "$work/yaml.md")"
echo "Opening and saving keeps the file byte for byte"

# Typing at the end of the body keeps the front matter's text.
caret_at_end "$doc"
client type "{\"window\": $doc, \"text\": \" More.\"}" >/dev/null
expect true "the edit did not reach the document" eval 'text "$doc" | grep -q "Body text. More." && echo true'
save "$doc"
[[ "$(same_start "$work/yaml.md" "$work/yaml.original" "$front_bytes")" == true ]] || fail "an edit in the body changed the front matter: $(cat "$work/yaml.md")"
grep -q '^Body text. More.$' "$work/yaml.md" || fail "the edit was not saved: $(cat "$work/yaml.md")"
# Undo gives the file's text back.
client perform-menu "{\"window\": $doc, \"path\": [\"Edit\", \"Undo\"]}" >/dev/null
expect "$(cat "$work/yaml.original")" "Undo did not give the file's text back" text "$doc"
echo "An edit in the body keeps the front matter's text"

# A script on the whole document gets the front matter and changes it
# only when its output does. Number Headings leaves it alone.
[[ "$(client run-script "{\"window\": $doc, \"name\": \"Number Headings\"}" | field result)" == changed ]] || fail "Number Headings did not change the document"
expect true "Number Headings did not number the heading" eval 'text "$doc" | grep -q "^## 1 Part$" && echo true'
expect true "Number Headings changed the front matter" eval '[[ "$(text "$doc" | head -c "$front_bytes" | xxd)" == "$(head -c "$front_bytes" "$work/yaml.original" | xxd)" ]] && echo true'
client perform-menu "{\"window\": $doc, \"path\": [\"Edit\", \"Undo\"]}" >/dev/null
expect "$(cat "$work/yaml.original")" "Undo did not give the file's text back" text "$doc"
echo "A script reads and keeps the front matter"

# Typing in the front matter changes it; the fences stay.
caret_in_front_matter "$doc"
client type "{\"window\": $doc, \"text\": \"draft: true\"}" >/dev/null
key "$doc" return
expect true "the edit in the front matter is wrong" eval 'text "$doc" | head -3 | tr "\n" "|" | grep -qxF -- "---|draft: true|title: \"Front Matter Check\"|" && echo true'
[[ "$(js "$doc" "return document.querySelectorAll('.ProseMirror .front-matter').length")" == 1 ]] || fail "typing in the front matter made another block"
save "$doc"
head -3 "$work/yaml.md" | tr '\n' '|' | grep -qxF -- '---|draft: true|title: "Front Matter Check"|' || fail "the front matter edit was not saved: $(cat "$work/yaml.md")"
grep -q '^# Heading$' "$work/yaml.md" || fail "the body changed: $(cat "$work/yaml.md")"
client screenshot "{\"window\": $doc, \"path\": \"$screenshots/yaml-edited.png\", \"drawn\": true}" >/dev/null
# The paragraph style commands leave the front matter alone.
# The toolbar sends the same command.
caret_in_front_matter "$doc"
js "$doc" "window.diagramStudio.command('heading', '1'); return true" >/dev/null
[[ "$(js "$doc" "return document.querySelector('.ProseMirror > :not([contenteditable=false])').classList.contains('front-matter')")" == true ]] || fail "Heading 1 changed the front matter"
echo "An edit in the front matter is saved"

# Deleting the text of the front matter and Backspace remove the block.
js "$doc" "document.querySelector('.ProseMirror').focus(); const code = document.querySelector('.front-matter code'); getSelection().setBaseAndExtent(code, 0, code, code.childNodes.length); return true" >/dev/null
expect true "the selection did not reach the front matter" js "$doc" "const state = window.diagramStudio.viewState(); return Math.abs(state.head - state.anchor) > 20"
key "$doc" delete
key "$doc" delete
expect 0 "Backspace did not remove the empty front matter" js "$doc" "return document.querySelectorAll('.ProseMirror .front-matter').length"
expect "# Heading" "the document still has front matter" eval 'text "$doc" | head -1'
save "$doc"
[[ "$(head -1 "$work/yaml.md")" == "# Heading" ]] || fail "the file still starts with front matter: $(cat "$work/yaml.md")"
client close "{\"window\": $doc, \"discard\": true}" >/dev/null
echo "Backspace removes empty front matter"

# TOML front matter, and an edit in the body.
doc="$(open_document "$work/toml.md" "Body text")"
[[ "$(js "$doc" "return document.querySelector('.ProseMirror .front-matter')?.dataset.kind")" == toml ]] || fail "TOML front matter does not show as a block"
save "$doc"
cmp -s "$work/toml.md" "$work/toml.original" || fail "saving changed the TOML file: $(cat "$work/toml.md")"
caret_at_end "$doc"
client type "{\"window\": $doc, \"text\": \" More.\"}" >/dev/null
expect true "the edit did not reach the document" eval 'text "$doc" | grep -q "Body text. More." && echo true'
save "$doc"
[[ "$(head -4 "$work/toml.md")" == "$(head -4 "$work/toml.original")" ]] || fail "an edit in the body changed the TOML front matter: $(cat "$work/toml.md")"
client screenshot "{\"window\": $doc, \"path\": \"$screenshots/toml.png\", \"drawn\": true}" >/dev/null
client close "{\"window\": $doc, \"discard\": true}" >/dev/null
echo "TOML front matter stays"

# HTML export takes the title and leaves the front matter out of the text.
mkdir -p "$work/export"
cp "$work/yaml.original" "$work/export.md"
html="$(client intent "{\"name\": \"export\", \"path\": \"$work/export.md\", \"format\": \"html\", \"directory\": \"$work/export\"}" | field file)"
grep -q '<title>Front Matter Check</title>' "$html" || fail "the HTML export has the wrong title: $(grep -o "<title>.*</title>" "$html")"
! grep -q 'tags' "$html" || fail "the HTML export shows the front matter"
grep -q '<h1>Heading</h1>' "$html" || fail "the HTML export has no heading"
echo "HTML export leaves out the front matter and takes its title"

# Word export makes the title the document's title.
if [[ "$(client pandoc | field bundled)" == true ]]; then
  docx="$(client intent "{\"name\": \"export\", \"path\": \"$work/toml.original\", \"format\": \"docx\", \"directory\": \"$work/export\"}" | field file)"
  ! unzip -p "$docx" word/document.xml | grep -q '+++' || fail "the Word export shows the TOML front matter"
  cp "$work/yaml.original" "$work/yaml-export.md"
  docx="$(client intent "{\"name\": \"export\", \"path\": \"$work/yaml-export.md\", \"format\": \"docx\", \"directory\": \"$work/export\"}" | field file)"
  unzip -p "$docx" word/document.xml | grep -q 'w:val="Title"' || fail "the Word export has no title"
  ! unzip -p "$docx" word/document.xml | grep -q 'tags' || fail "the Word export shows the front matter"
  echo "Word export makes the front matter the document's metadata"
fi

echo "Front matter checks passed. Screenshots: $screenshots"
