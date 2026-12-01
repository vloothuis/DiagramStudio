#!/bin/bash
# Checks Assistant > Diagram Actions through the debug control server, with a
# fake local model server. It runs Simplify on a Mermaid file's whole
# diagram and on a selected line, checks that a candidate that does not
# render is left out, that choosing a candidate is one undo step, and that
# Cancel changes nothing. The app stays in the background. Run it from the
# repository root.
set -euo pipefail
cd "$(dirname "$0")/.."
./build-app.sh --debug >/dev/null 2>&1 || ./build-app.sh --debug

work="$(cd "$(mktemp -d)" && pwd -P)"
export DIAGRAMSTUDIO_DEBUG_PORT=0 DIAGRAMSTUDIO_DEBUG_PORT_FILE="$work/port"
pid="" server=""
cleanup() {
  if [[ -n "$pid" ]] && kill -0 "$pid" 2>/dev/null; then
    Scripts/debug-client.sh quit >/dev/null 2>&1 || true
    sleep 1
    kill "$pid" 2>/dev/null || true
  fi
  [[ -n "$server" ]] && kill "$server" 2>/dev/null || true
  rm -rf "$work"
}
trap cleanup EXIT
client() { Scripts/debug-client.sh "$@"; }
fail() {
  echo "FAIL: $1" >&2
  exit 1
}
json() { /usr/bin/python3 -I -c "import json,sys; d = json.load(sys.stdin); print($1)"; }

# The fake server answers like an OpenAI-compatible local server. Requests
# for candidates get two that render and one that does not; fix requests
# get code that still does not render, so that candidate is left out.
mkdir "$work/server"
cat >"$work/server/fake.py" <<'PY'
import json, sys
from http.server import BaseHTTPRequestHandler, HTTPServer

def answer(body):
    messages = body.get("messages", [])
    system = " ".join(m.get("content", "") for m in messages if m.get("role") == "system")
    user = " ".join(m.get("content", "") for m in messages if m.get("role") == "user")
    if "You fix" in system:
        return "```mermaid\nstill not a diagram\n```"
    if "The selected lines" in user:
        return "### Shorter\n```mermaid\n  A --> C\n```\n### Broken\n```mermaid\n  A -->\n```\n### Renamed\n```mermaid\n  Start --> B\n```"
    return ("### Left to right\n```mermaid\nflowchart LR\n  A --> C\n```\n"
            "### Broken\n```mermaid\nnot a diagram\n```\n"
            "### One step\n```mermaid\nflowchart TD\n  A --> C\n```")

class Handler(BaseHTTPRequestHandler):
    def log_message(self, *args): pass
    def reply(self, value):
        data = json.dumps(value).encode()
        self.send_response(200)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(data)))
        self.end_headers()
        self.wfile.write(data)
    def do_GET(self):
        self.reply({"data": [{"id": "fake"}]})
    def do_POST(self):
        body = json.loads(self.rfile.read(int(self.headers.get("Content-Length", 0))) or b"{}")
        self.reply({"choices": [{"message": {"role": "assistant", "content": answer(body)}, "finish_reason": "stop"}],
                    "usage": {"prompt_tokens": 1, "completion_tokens": 1}})

server = HTTPServer(("127.0.0.1", 0), Handler)
with open(sys.argv[1], "w") as f: f.write(str(server.server_port))
server.serve_forever()
PY
/usr/bin/python3 -I "$work/server/fake.py" "$work/fake-port" &
server=$!
for _ in $(seq 50); do [[ -s "$work/fake-port" ]] && break; sleep 0.1; done
fake_port="$(cat "$work/fake-port")"

"Diagram Studio Debug.app/Contents/MacOS/DiagramStudio" -ApplePersistenceIgnoreState YES -assistantProvider local \
  -assistantLocalURL "http://127.0.0.1:$fake_port/v1" -assistantLocalModel fake -assistantDiagramActions "" 2>"$work/log" &
pid=$!
for _ in $(seq 100); do [[ -s "$work/port" ]] && break; sleep 0.1; done
[[ -s "$work/port" ]] || { cat "$work/log" >&2; fail "the server did not start"; }

original=$'flowchart TD\n  A --> B\n  B --> C\n'
printf '%s' "$original" >"$work/flow.mmd"
window="$(client open "{\"path\": \"$work/flow.mmd\"}" | json 'd["id"]')"
text() { client document "{\"window\": $window}" | json 'd["text"]'; }
sleep 2

# The whole diagram: the broken candidate is left out.
reply="$(client diagram-action "{\"window\": $window, \"action\": \"simplify\"}")"
[[ "$(echo "$reply" | json 'd["result"]')" == candidates ]] || fail "simplify gave $reply"
[[ "$(echo "$reply" | json 'len(d["candidates"])')" == 2 ]] || fail "expected 2 candidates: $reply"
[[ "$(echo "$reply" | json 'd["dropped"]')" == 1 ]] || fail "expected 1 dropped: $reply"
[[ "$(text)" == "${original%$'\n'}" ]] || fail "the action changed the document before a choice"

# Cancel changes nothing.
client choose-diagram-candidate "{\"window\": $window, \"cancel\": true}" >/dev/null
[[ "$(text)" == "${original%$'\n'}" ]] || fail "Cancel changed the document"

# Choosing replaces the diagram as one undo step.
client diagram-action "{\"window\": $window, \"action\": \"simplify\"}" >/dev/null
client choose-diagram-candidate "{\"window\": $window, \"index\": 0}" >/dev/null
[[ "$(text)" == $'flowchart LR\n  A --> C' ]] || fail "the choice gave $(text)"
client perform-menu "{\"window\": $window, \"path\": [\"Edit\", \"Undo\"]}" >/dev/null
sleep 0.5
[[ "$(text)" == "${original%$'\n'}" ]] || fail "Undo gave $(text)"

# A selected line: only that line changes.
client eval "{\"window\": $window, \"editor\": \"source\", \"script\": \"return window.diagramStudio.revealLine(2)\"}" >/dev/null
reply="$(client diagram-action "{\"window\": $window, \"action\": \"simplify\"}")"
[[ "$(echo "$reply" | json 'd["isSelection"]')" == True ]] || fail "the action did not use the selection: $reply"
client choose-diagram-candidate "{\"window\": $window, \"index\": 0}" >/dev/null
[[ "$(text)" == $'flowchart TD\n  A --> C\n  B --> C' ]] || fail "the selection choice gave $(text)"

client close "{\"window\": $window, \"discard\": true}" >/dev/null
echo "Diagram actions: OK"
