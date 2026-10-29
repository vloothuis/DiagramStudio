#!/bin/bash
# Checks the app's windows for problems that VoiceOver users would meet. It
# builds the debug app and runs the debug server's accessibility-audit
# command on a PlantUML window, on a Markdown window with its outline and a
# diagram in the inspector, on Settings and on Acknowledgements. The audit
# reports elements without a role, controls without a label and images
# without a description, both in the native views and in the web pages. The
# check also reads the descriptions of rendered diagrams and the
# announcement of a diagram that fails. It fails on any problem. The app
# stays in the background throughout. Run it from the repository root.
set -euo pipefail
cd "$(dirname "$0")/.."
./build-app.sh --debug >/dev/null 2>&1 || ./build-app.sh --debug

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
  exit 1
}
# Waits up to 30 seconds until a command prints "true".
wait_for() {
  local end=$((SECONDS + 30))
  while ((SECONDS < end)); do
    [[ "$("$@" 2>/dev/null || true)" == true ]] && return 0
    sleep 0.2
  done
  return 1
}
# Runs a script in a web editor of a window and prints its result.
page() { client eval "{\"window\": $1, \"editor\": \"$2\", \"script\": \"$3\"}" | field results.0.value; }
ready() { page "$1" "$2" "return window.diagramStudio?.ready === true && $3"; }
# The id of the window with a title.
window_titled() {
  local windows index id
  windows="$(client windows)"
  for index in $(seq 0 19); do
    id="$(field "windows.$index.id" <<<"$windows" 2>/dev/null)" || break
    [[ "$(field "windows.$index.title" <<<"$windows")" == "$1" ]] && { echo "$id"; return; }
  done
  return 1
}
# Audits a window and fails on any problem.
audit() {
  local reply count
  reply="$(client accessibility-audit "{\"window\": $1}")"
  count="$(field problemCount <<<"$reply")"
  if [[ "$count" != 0 ]]; then
    echo "$reply" >&2
    fail "$2: $count accessibility problems"
  fi
  echo "$2: $(field elements <<<"$reply") elements, no problems"
}

cat >"$work/checkout.puml" <<'EOF'
@startuml
title Checkout
actor Customer
participant Shop
Customer -> Shop: order
Shop -> Bank: charge
@enduml
EOF
cat >"$work/notes.md" <<'EOF'
# Notes

Some text.

## Flow

```mermaid
flowchart LR
  A[Start] --> B[End]
```

## Broken

```plantuml
@startuml
this is not a diagram
@enduml
```
EOF

"$executable" -ApplePersistenceIgnoreState YES 2>>"$work/log" &
pid=$!
disown
for _ in $(seq 100); do
  [[ -s "$work/port" ]] && break
  sleep 0.1
done
[[ -s "$work/port" ]] || { cat "$work/log" >&2; fail "the server did not start"; }

# A diagram window: the preview image is described by the diagram.
diagram="$(client open "{\"path\": \"$work/checkout.puml\"}" | field id)"
wait_for page "$diagram" preview "return (document.querySelector('img')?.alt ?? '').includes('sequence diagram')" \
  || fail "the preview image has no description: $(page "$diagram" preview "return document.querySelector('img')?.alt ?? null")"
echo "checkout.puml: preview reads \"$(page "$diagram" preview "return document.querySelector('img').alt")\""
audit "$diagram" checkout.puml

# A Markdown window: diagram cards are named after their diagram, and a
# diagram that fails is announced.
notes="$(client open "{\"path\": \"$work/notes.md\"}" | field id)"
cards="document.querySelectorAll('.plantuml-card')"
wait_for ready "$notes" markdown "$cards.length === 2 && $cards[0].getAttribute('aria-label').includes('Mermaid flowchart') && $cards[1].getAttribute('aria-label').includes('could not be rendered')" \
  || fail "the diagram cards are not described: $(page "$notes" markdown "return [...$cards].map(card => card.getAttribute('aria-label')).join(' | ')")"
echo "notes.md: cards read $(page "$notes" markdown "return [...$cards].map(card => card.getAttribute('aria-label')).join(' | ')")"
wait_for sh -c "Scripts/debug-client.sh announcements | grep -q 'Diagram 2 could not be rendered' && echo true" \
  || fail "the failed diagram was not announced: $(client announcements)"
echo "notes.md: the failed diagram was announced"
client eval "{\"window\": $notes, \"editor\": \"markdown\", \"script\": \"window.diagramStudio.revealOutlineItem({ kind: 'diagram', index: 0 })\"}" >/dev/null
wait_for sh -c "Scripts/debug-client.sh document '{\"window\": $notes}' | /usr/bin/plutil -extract inspectedDiagram raw -o - -- - | sed 's/^0$/true/'" \
  || fail "the inspector did not open"
wait_for ready "$notes" source "document.querySelector('.cm-content') !== null" || fail "the inspector's editor did not load"
audit "$notes" "notes.md with the inspector"

# Each tab of Settings. The window takes the title of its tab. The check
# puts back the tab that the debug build had.
tab_before="$(client settings | field tab)"
for tab in general diagrams checks; do
  settings="$(client settings "{\"tab\": \"$tab\"}" | field id)"
  [[ -n "$settings" ]] || fail "Settings did not open at $tab"
  audit "$settings" "Settings, $tab"
done
client settings "{\"tab\": \"$tab_before\"}" >/dev/null
client perform-menu '{"path": ["Diagram Studio", "Acknowledgements…"]}' >/dev/null
acknowledgements=""
for _ in $(seq 50); do
  acknowledgements="$(window_titled Acknowledgements || true)"
  [[ -n "$acknowledgements" ]] && break
  sleep 0.2
done
[[ -n "$acknowledgements" ]] || fail "Acknowledgements did not open"
audit "$acknowledgements" Acknowledgements

[[ "$(client windows | field active)" == false ]] || fail "the app became active"
echo "Accessibility check passed."
