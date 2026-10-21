#!/bin/bash
# Checks the debug control server end to end. It builds the debug app,
# launches it with a temporary Markdown file, types text through the server,
# undoes it with Edit > Undo, checks the text and the edited state, takes a
# screenshot and quits. It also checks that the server rejects requests
# without the token, from web pages, for other hosts and with a bad
# Content-Length. The app stays in the background throughout, so you
# can keep typing in other apps. Run it from the repository root. The check
# quits only the copy of the app that it launched.
set -euo pipefail
cd "$(dirname "$0")/.."
./build-app.sh --debug >/dev/null 2>&1 || ./build-app.sh --debug

work="$(mktemp -d)"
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
printf '# Debug check\n\nFirst line\n' >"$work/check.md"

# Launching the executable directly does not activate the app, so it stays
# in the background and the keyboard stays with the app in use. The check
# fails if the app becomes active. -ApplePersistenceIgnoreState keeps
# windows from earlier runs closed.
"Diagram Studio Debug.app/Contents/MacOS/DiagramStudio" -ApplePersistenceIgnoreState YES 2>"$work/log" &
pid=$!
disown
for _ in $(seq 100); do
  [[ -s "$work/port" ]] && break
  sleep 0.1
done
[[ -s "$work/port" ]] || { cat "$work/log" >&2; echo "The server did not start." >&2; exit 1; }
{ read -r port; read -r token; } <"$work/port"
echo "Server on port $port"

client() { Scripts/debug-client.sh "$@"; }
# Reads one value from a JSON reply on standard input.
field() { /usr/bin/plutil -extract "$1" raw -o - -- -; }
fail() { echo "FAIL: $1" >&2; exit 1; }

# The port file holds the token, so only the user may read it.
[[ "$(/usr/bin/stat -f %Lp "$work/port")" == 600 ]] || fail "the port file is readable by others"
# The status of a request with the given curl options.
status() {
  curl --silent --output /dev/null --write-out '%{http_code}' --max-time 5 "$@" --data '{}' "http://127.0.0.1:$port/windows" || true
}
# The same, with the token.
authorized() { status -H @<(printf 'Authorization: Bearer %s\n' "$token") "$@"; }
[[ "$(authorized -H 'Content-Type: application/json')" == 200 ]] || fail "a request with the token was rejected"
[[ "$(status -H 'Content-Type: application/json')" == 401 ]] || fail "a request without the token was accepted"
[[ "$(status -H 'Authorization: Bearer wrong' -H 'Content-Type: application/json')" == 401 ]] || fail "a wrong token was accepted"
[[ "$(authorized -H 'Content-Type: application/json' -H 'Origin: http://example.com')" == 403 ]] || fail "a request with an Origin was accepted"
[[ "$(authorized -H 'Content-Type: application/json' -H "Host: attacker.example:$port")" == 403 ]] || fail "a request for another host was accepted"
[[ "$(authorized -H 'Content-Type: text/plain')" == 415 ]] || fail "a request without JSON was accepted"
# A malformed request closes the connection without an answer, and the
# server keeps running.
printf 'POST /windows HTTP/1.1\r\nHost: 127.0.0.1:%s\r\nContent-Length: -5\r\n\r\n' "$port" | nc -w 2 127.0.0.1 "$port" >"$work/raw" || true
[[ ! -s "$work/raw" ]] || fail "the server answered a negative Content-Length: $(cat "$work/raw")"
client windows >/dev/null || fail "the server stopped after a malformed request"
echo "Requests without the token, from a web page, for another host or with a bad Content-Length are rejected"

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
stop_app
echo "Debug server check passed."
