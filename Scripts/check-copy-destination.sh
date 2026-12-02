#!/bin/bash
# Checks Edit > Copy for <destination> through the debug control server. It
# copies a Markdown document and a PlantUML file for each destination to a
# private pasteboard, checks what each destination gets, that the
# destination is remembered for the file, and that GitHub mode marks the
# PlantUML diagram with a badge. The app stays in the background. Run it
# from the repository root.
set -euo pipefail
cd "$(dirname "$0")/.."
./build-app.sh --debug >/dev/null 2>&1 || ./build-app.sh --debug

work="$(cd "$(mktemp -d)" && pwd -P)"
export DIAGRAMSTUDIO_DEBUG_PORT=0 DIAGRAMSTUDIO_DEBUG_PORT_FILE="$work/port"
pid=""
cleanup() {
  if [[ -n "$pid" ]] && kill -0 "$pid" 2>/dev/null; then
    Scripts/debug-client.sh quit >/dev/null 2>&1 || true
    sleep 1
    kill "$pid" 2>/dev/null || true
  fi
  rm -rf "$work"
}
trap cleanup EXIT
client() { Scripts/debug-client.sh "$@"; }
fail() {
  echo "FAIL: $1" >&2
  exit 1
}
json() { /usr/bin/python3 -I -c "import json,sys; d = json.load(sys.stdin); print($1)"; }

"Diagram Studio Debug.app/Contents/MacOS/DiagramStudio" -ApplePersistenceIgnoreState YES 2>"$work/log" &
pid=$!
for _ in $(seq 100); do [[ -s "$work/port" ]] && break; sleep 0.1; done
[[ -s "$work/port" ]] || { cat "$work/log" >&2; fail "the server did not start"; }

printf '# Notes\n\nSome **bold** text.\n\n```mermaid\nflowchart TD\n  A --> B\n```\n\n```plantuml\n@startuml\nAlice -> Bob\n@enduml\n```\n' >"$work/notes.md"
printf '@startuml\nAlice -> Bob\n@enduml\n' >"$work/seq.puml"
board="DiagramStudioDebug.copyfor"
copy() { client copy-for "{\"window\": $1, \"destination\": \"$2\", \"pasteboard\": \"$board\"}"; }

markdown="$(client open "{\"path\": \"$work/notes.md\"}" | json 'd["id"]')"
sleep 4

reply="$(copy "$markdown" github)"
echo "$reply" | json '"```mermaid" in d["string"] and "<details>" in d["string"] and "Alice -> Bob" in d["string"]' | grep -q True || fail "GitHub gave $reply"
badge="$(client eval "{\"window\": $markdown, \"editor\": \"markdown\", \"script\": \"const b = document.querySelector('.diagram-block[data-language=plantuml]'); return document.documentElement.dataset.destination + ' ' + getComputedStyle(b, '::before').content\"}" | json 'd["results"][0].get("value", d)')"
[[ "$badge" == github*Not\ rendered\ on\ GitHub* ]] || fail "no GitHub badge: $badge"

for destination in slack confluence; do
  reply="$(copy "$markdown" $destination)"
  echo "$reply" | json 'd["html"].count("data:image/png;base64,") == 2 and "<strong>bold</strong>" in d["html"]' | grep -q True || fail "$destination gave $(echo "$reply" | cut -c1-300)"
done
reply="$(copy "$markdown" png)"
echo "$reply" | json '"Select a diagram" in d.get("error", "")' | grep -q True || fail "PNG without a selected diagram gave $reply"

diagram="$(client open "{\"path\": \"$work/seq.puml\"}" | json 'd["id"]')"
sleep 3
reply="$(copy "$diagram" png)"
echo "$reply" | json 'd["png"] > 1000' | grep -q True || fail "PNG gave $reply"
reply="$(copy "$diagram" svg)"
echo "$reply" | json 'd["svg"] > 100 and "<svg" in d["string"]' | grep -q True || fail "SVG gave $reply"
reply="$(copy "$diagram" slack)"
echo "$reply" | json 'd["types"] == ["public.png"]' | grep -q True || fail "Slack gave $reply"
reply="$(copy "$diagram" confluence)"
echo "$reply" | json '"<img src=\"data:image/png;base64," in d["html"]' | grep -q True || fail "Confluence gave $(echo "$reply" | cut -c1-300)"

# The destination stays with the file.
client close "{\"window\": $diagram, \"discard\": true}" >/dev/null
diagram="$(client open "{\"path\": \"$work/seq.puml\"}" | json 'd["id"]')"
[[ "$(client copy-for "{\"window\": $diagram}" | json 'd["destination"]')" == confluence ]] || fail "the destination was not remembered"

client close "{\"window\": $diagram, \"discard\": true}" >/dev/null
client close "{\"window\": $markdown, \"discard\": true}" >/dev/null
echo "Copy for destination: OK"
