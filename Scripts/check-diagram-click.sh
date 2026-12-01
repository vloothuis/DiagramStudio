#!/bin/bash
# Checks that a click on a diagram element selects its source line, through
# the debug control server. It builds the debug app and clicks elements of a
# PlantUML file's preview, with the native engine and with the browser
# engine, of Mermaid files, and of the diagram cards of a Markdown file,
# whose inspector opens at the element. The clicks are DOM events on the
# diagram image, so the app stays in the background. It also checks that
# the preview keeps the keyboard focus and its zoom, that the page keeps no
# copy of the SVG, and the accessibility audit. It saves screenshots in
# .ignored/diagram-click-source. Run it from the repository root.
set -euo pipefail
cd "$(dirname "$0")/.."
./build-app.sh --debug >/dev/null 2>&1 || ./build-app.sh --debug

work="$(cd "$(mktemp -d)" && pwd -P)"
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
launch() {
  rm -f "$work/port"
  "Diagram Studio Debug.app/Contents/MacOS/DiagramStudio" -ApplePersistenceIgnoreState YES -plantUMLEngine "$1" 2>"$work/log" &
  pid=$!
  for _ in $(seq 100); do
    [[ -s "$work/port" ]] && break
    sleep 0.1
  done
  [[ -s "$work/port" ]] || { cat "$work/log" >&2; fail "the server did not start"; }
}
# Runs a script in one of the window's web views and prints its value as JSON.
js() {
  /usr/bin/python3 -c 'import json,sys; print(json.dumps({"window": int(sys.argv[1]), "editor": sys.argv[2], "script": sys.argv[3]}))' "$1" "$2" "$3" >"$work/body"
  client eval "$(cat "$work/body")" | /usr/bin/python3 -c 'import json,sys; r = json.load(sys.stdin)["results"]; print(json.dumps(r[0].get("value") if r else None))'
}
# The text that the window's source editor, or its inspector, selects.
selection() {
  js "$1" source 'const v = window.diagramStudio?.viewState?.(); const t = window.diagramStudio?.checkText?.()?.text; if (!v || t == null) return null; return t.slice(Math.min(v.anchor, v.head), Math.max(v.anchor, v.head))'
}
# Waits until the preview shows a diagram.
rendered() {
  for _ in $(seq 150); do
    [[ "$(client document "{\"window\": $1}" | /usr/bin/python3 -c 'import json,sys; d = json.load(sys.stdin); p = d.get("preview") or {}; print(d.get("svgLength", 0) > 0 and p.get("imageWidth", 0) > 0)')" == True ]] && return 0
    sleep 0.1
  done
  fail "window $1 did not show its diagram"
}
# Clicks an element and checks the selected text. Extra JSON fields, such
# as "diagram": 1, go into the request.
click() {
  local window="$1" element="$2" expected="$3" extra="${4:-}" body value=""
  body="$(/usr/bin/python3 -c 'import json,sys; b = {"window": int(sys.argv[1]), "element": sys.argv[2]}; b.update(json.loads(sys.argv[3] or "{}")); print(json.dumps(b))' "$window" "$element" "$extra")"
  client click-diagram "$body" >/dev/null || fail "could not click $element"
  for _ in $(seq 30); do
    value="$(selection "$window")"
    /usr/bin/python3 -c 'import json,sys; sys.exit(0 if json.loads(sys.argv[1]) == sys.argv[2] else 1)' "$value" "$expected" && return 0
    sleep 0.1
  done
  fail "a click on $element selected $value, not \"$expected\""
}
# The source editor's text.
source_text() { js "$1" source 'return window.diagramStudio?.checkText?.()?.text ?? null'; }
# Renames an element and checks that the source has the text; then one
# undo restores the source.
rename() {
  local window="$1" element="$2" name="$3" expected="$4" before reply
  before="$(source_text "$window")"
  reply="$(client rename-diagram-element "$(/usr/bin/python3 -c 'import json,sys; print(json.dumps({"window": int(sys.argv[1]), "element": sys.argv[2], "name": sys.argv[3]}))' "$window" "$element" "$name")")"
  [[ "$(echo "$reply" | field renamed)" == true ]] || fail "could not rename $element: $reply"
  /usr/bin/python3 -c 'import json,sys; sys.exit(0 if sys.argv[2] in json.loads(sys.argv[1]) else 1)' "$(source_text "$window")" "$expected" || fail "renaming $element did not give \"$expected\""
  js "$window" source 'window.diagramStudio.undo(); return true' >/dev/null
  [[ "$(source_text "$window")" == "$before" ]] || fail "one undo did not restore the source after renaming $element"
}
shot() {
  client screenshot "{\"window\": $1, \"path\": \"$work/$2.png\", \"drawn\": true}" >/dev/null
  mkdir -p .ignored/diagram-click-source && cp "$work/$2.png" ".ignored/diagram-click-source/$2.png"
}

printf '@startuml\nclass Animal {\n  +age: int\n}\nclass "Long Duck" as Duck\nAnimal <|-- Duck\npackage shop {\n  class Order\n}\nDuck --> Order\n@enduml\n' >"$work/classes.puml"
printf 'flowchart TD\n    A[Start] --> B{Is it?}\n    B -->|Yes| C[OK]\n    B -->|No| D[End]\n' >"$work/flow.mmd"
printf 'sequenceDiagram\n    participant Alice\n    actor Bob\n    Alice->>Bob: Hello\n    Bob-->>Alice: Hi\n' >"$work/sequence.mmd"
printf '# Diagrams\n\n```plantuml\n@startuml\nAlice -> Bob: Hello\n@enduml\n```\n\nText.\n\n```mermaid\nclassDiagram\n    Animal <|-- Duck\n    class Duck {\n        +swim()\n    }\n```\n' >"$work/notes.md"

for engine in native builtIn; do
  launch "$engine"
  doc="$(client open "{\"path\": \"$work/classes.puml\"}" | field id)"
  rendered "$doc"
  client focus "{\"window\": $doc, \"editor\": \"preview\"}" >/dev/null
  zoom="$(client document "{\"window\": $doc}" | field previewZoom)"
  click "$doc" '[data-qualified-name="Duck"]' 'class "Long Duck" as Duck'
  click "$doc" '[data-qualified-name="shop.Order"]' 'class Order'
  click "$doc" 'g.link[data-entity-1="ent0001"]' 'Animal <|-- Duck'
  # The preview keeps the keyboard focus and the zoom, and no copy of the SVG.
  [[ "$(client windows | /usr/bin/python3 -c 'import json,sys; w = [w for w in json.load(sys.stdin)["windows"] if w["id"] == int(sys.argv[1])][0]; print(w["firstResponder"])' "$doc")" == PreviewWebView ]] || fail "the click moved the keyboard focus out of the preview"
  [[ "$(client document "{\"window\": $doc}" | field previewZoom)" == "$zoom" ]] || fail "the click changed the zoom"
  [[ "$(js "$doc" preview 'return document.documentElement.children.length')" == 2 ]] || fail "the page kept a copy of the diagram"
  [[ "$(client accessibility-audit "{\"window\": $doc}" | field problemCount)" == 0 ]] || fail "the accessibility audit found problems"
  rename "$doc" '[data-qualified-name="Animal"]' Beast 'Beast <|-- Duck'
  shot "$doc" "plantuml-$engine"
  echo "PlantUML ($engine engine): entities and a link select their lines"
  if [[ "$engine" == builtIn ]]; then break; fi
  stop_app
done

doc="$(client open "{\"path\": \"$work/flow.mmd\"}" | field id)"
rendered "$doc"
click "$doc" '[id$="-flowchart-A-0"]' 'A[Start] --> B{Is it?}'
click "$doc" '[id$="-flowchart-D-5"]' 'B -->|No| D[End]'
click "$doc" 'g.label[data-id="L_B_C_0"]' 'B -->|Yes| C[OK]'
rename "$doc" '[id$="-flowchart-A-0"]' Begin 'A[Begin] --> B{Is it?}'
shot "$doc" mermaid-flowchart
doc="$(client open "{\"path\": \"$work/sequence.mmd\"}" | field id)"
rendered "$doc"
click "$doc" '[data-et="participant"][data-id="Bob"]' 'actor Bob'
click "$doc" '[data-et="message"][data-id="i1"]' 'Bob-->>Alice: Hi'
rename "$doc" '[data-et="participant"][data-id="Bob"]' Robert 'Robert-->>Alice: Hi'
[[ "$(client rename-diagram-element "{\"window\": $doc, \"element\": \"[data-et=message][data-id=i1]\", \"name\": \"X\"}" | field renamed)" == false ]] || fail "a message was renamed"
echo "Mermaid: flowchart nodes and edges, sequence participants and messages select their lines; nodes and participants rename"

# A click on a card opens the inspector at the element, which takes the focus.
doc="$(client open "{\"path\": \"$work/notes.md\"}" | field id)"
for _ in $(seq 100); do
  [[ "$(js "$doc" markdown 'return [...document.querySelectorAll(".plantuml-card img")].filter(i => i.complete && i.naturalWidth > 0).length')" == 2 ]] && break
  sleep 0.1
done
click "$doc" '.participant-head[data-qualified-name="Bob"]' 'Alice -> Bob: Hello' '{"diagram": 0}'
[[ "$(client document "{\"window\": $doc}" | field inspectedDiagram)" == 0 ]] || fail "the inspector does not show diagram 0"
click "$doc" '[id$="-classId-Duck-1"]' 'class Duck {' '{"diagram": 1}'
[[ "$(client document "{\"window\": $doc}" | field inspectedDiagram)" == 1 ]] || fail "the inspector does not show diagram 1"
[[ "$(client windows | /usr/bin/python3 -c 'import json,sys; w = [w for w in json.load(sys.stdin)["windows"] if w["id"] == int(sys.argv[1])][0]; print(w["firstResponder"])' "$doc")" == SourceEditorWebView ]] || fail "the inspector did not take the keyboard focus"
shot "$doc" markdown-inspector
echo "Markdown: a click on a card opens the inspector at the element"

[[ "$(client windows | field active)" == false ]] || fail "the app became active"
echo "PASS"
