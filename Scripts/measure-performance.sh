#!/bin/bash
# Measures the performance budgets of docs/mac-app-quality.md, task 17, and
# prints each figure next to its target:
#
#   - launch: from the start of the process until its first window shows;
#   - first diagram: from the start of the process, launched with a PlantUML
#     file, until the preview has the rendered diagram; and the first
#     Mermaid diagram, from opening a file until its preview has it;
#   - typing latency in a large Markdown document and in a large PlantUML
#     file: from each key event until the editor has handled it and laid
#     out the page;
#   - memory with ten windows open: the footprint of the app and of its web
#     content, GPU and networking processes, as Activity Monitor shows it.
#
# It builds the debug app and drives it through the debug control server, so
# the app stays in the background. The figures are those of a debug build,
# which is slower than a release build. Launch and first diagram are
# measured over several launches; the script reports the best and the
# median, because other work on the machine slows single runs. It quits only
# the copies of the app that it launched. Run it from the repository root:
#
#   Scripts/measure-performance.sh [--runs N] [--no-build] [--engine native|builtIn]
#
# --engine sets the PlantUML engine for these launches only, as a launch
# argument; the setting in Settings stays as it is. The native engine
# renders only when it is downloaded, so download it once in Settings of
# the debug app first.
#
# It exits with status 1 when a step fails, not when a figure misses its
# target, so a busy machine does not fail it.
set -euo pipefail
cd "$(dirname "$0")/.."
runs=3
build=true
engine=()
while [[ $# -gt 0 ]]; do
  case "$1" in
    --runs) runs="$2"; shift ;;
    --no-build) build=false ;;
    --engine) engine=(-plantUMLEngine "$2"); shift ;;
    *) echo "Usage: $0 [--runs N] [--no-build] [--engine native|builtIn]" >&2; exit 2 ;;
  esac
  shift
done
if $build; then ./build-app.sh --debug >/dev/null 2>&1 || ./build-app.sh --debug; fi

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
  for _ in $(seq 100); do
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
# Reads one value from a JSON reply on standard input; fails on null.
field() { /usr/bin/plutil -extract "$1" raw -o - -- -; }
fail() {
  echo "FAIL: $1" >&2
  tail -20 "$work/log" >&2 2>/dev/null || true
  exit 1
}
# Runs a command until it prints something, for up to the given seconds,
# and prints that.
wait_for() {
  local seconds="$1" value
  shift
  local end=$((SECONDS + seconds))
  while ((SECONDS < end)); do
    if value="$("$@" 2>/dev/null)" && [[ -n "$value" ]]; then
      echo "$value"
      return 0
    fi
    sleep 0.05
  done
  return 1
}
# Prints "<best> <median> <worst>" of the numbers on standard input.
summary() {
  sort -n | awk '{ v[NR] = $1 } END { if (NR == 0) exit 1; printf "%.0f %.0f %.0f\n", v[1], v[int((NR + 1) / 2)], v[NR] }'
}
# Prints one figure with its target and whether it meets it.
report() {
  local name="$1" value="$2" unit="$3" target="$4" detail="${5:-}"
  local verdict=within
  awk -v v="$value" -v t="$target" 'BEGIN { exit !(v > t) }' && verdict=OVER
  printf '%-34s %8s %-3s target %6s %-3s %-6s %s\n' "$name" "$value" "$unit" "$target" "$unit" "$verdict" "$detail"
}

# Launches the executable directly, so the app does not become active and
# the keyboard stays with the app in use. -ApplePersistenceIgnoreState YES
# keeps windows from earlier runs closed. Files given open at launch.
launch() {
  rm -f "$work/port"
  "$executable" -ApplePersistenceIgnoreState YES ${engine[@]+"${engine[@]}"} "$@" 2>>"$work/log" &
  pid=$!
  disown
  wait_for 60 sh -c "test -s '$work/port' && echo started" >/dev/null || fail "the server did not start"
}
# The id of the window that shows a file.
window_for() {
  local list index
  list="$(client windows)"
  for index in $(seq 0 30); do
    [[ "$(field "windows.$index.file" <<<"$list" 2>/dev/null)" == "$1" ]] && { field "windows.$index.id" <<<"$list"; return 0; }
    field "windows.$index.id" <<<"$list" >/dev/null 2>&1 || return 1
  done
  return 1
}
# A milestone of a window from the `performance` command, such as opened or
# rendered, in milliseconds since the process started. Fails while it is
# null.
milestone() {
  local reply index value
  reply="$(client performance)"
  for index in $(seq 0 30); do
    local id
    id="$(field "windows.$index.id" <<<"$reply" 2>/dev/null)" || return 1
    if [[ "$id" == "$1" ]]; then
      value="$(field "windows.$index.$2" <<<"$reply" 2>/dev/null)" || return 1
      printf '%.0f\n' "$value"
      return
    fi
  done
  return 1
}
first_window() {
  local value
  value="$(client performance | field firstWindow 2>/dev/null)" || return 1
  printf '%.0f\n' "$value"
}
check_background() {
  [[ "$(client windows | field active)" == false ]] || fail "the app became active and could have taken the keyboard"
}

# The documents. A PlantUML and a Mermaid diagram of a common size, a large
# Markdown document of about 250 KB with 20 diagrams, and a large PlantUML
# file of 400 messages, near the largest that PlantUML draws in a browser.
# The app keeps renders on disk, so each diagram gets a mark of its own;
# otherwise a run would find an earlier render.
mark="$$-$RANDOM"
cat >"$work/sequence.puml" <<'EOF'
@startuml
title Order flow MARK
actor Customer
participant Shop
participant Payment
database Stock
Customer -> Shop: Place order
Shop -> Stock: Reserve items
Stock --> Shop: Reserved
Shop -> Payment: Charge card
Payment --> Shop: Paid
Shop --> Customer: Confirm order
@enduml
EOF
cat >"$work/flow.mmd" <<'EOF'
flowchart TD
  Start([Order placed MARK]) --> Check{In stock?}
  Check -->|Yes| Pay[Charge card]
  Check -->|No| Wait[Back order]
  Pay --> Ship[Ship order]
  Wait --> Check
  Ship --> Done([Delivered])
EOF
awk -v mark="$mark" 'BEGIN {
  print "# Large document\n"
  for (section = 1; section <= 400; section++) {
    printf "## Section %d\n\n", section
    printf "Paragraph %d tells how the parts of the system work together. Each service keeps its own data, sends events to the others and answers requests. The text is long enough to wrap over several lines in a window of a normal width, as in a real design document.\n\n", section
    printf "- First point of section %d\n- Second point with **bold** and *italic* text\n- Third point with `inline code`\n\n", section
    if (section % 40 == 0) printf "```plantuml\n@startuml\nAlice -> Bob: Request %d %s\nBob --> Alice: Response %d\n@enduml\n```\n\n", section, mark, section
    if (section % 40 == 20) printf "```mermaid\nflowchart LR\n  A%d[Start %s] --> B%d[Finish]\n```\n\n", section, mark, section
  }
}' >"$work/large.md"
awk -v mark="$mark" 'BEGIN {
  print "@startuml"
  print "title Large diagram " mark
  for (i = 1; i <= 400; i++) printf "Participant%d -> Participant%d: Message %d\n", i % 8, (i + 3) % 8, i
  print "@enduml"
}' >"$work/large.puml"
# Copies with a mark of their own: a pair for each launch, then three of
# each kind for the ten windows.
copy() { sed "s/MARK/$mark-$2/" "$work/$1" >"$work/$2-$1"; }
for index in $(seq $((runs + 3))); do
  copy sequence.puml "$index"
  copy flow.mmd "$index"
done
for index in 1 2; do
  sed -e "s/# Diagram Studio sample/# Sample $index/" -e "s/Client -> Service: Submit request/&, $mark-$index/" \
    -e "s/Queued --> Processing: worker picks up/&, $mark-$index/" "Examples/Getting Started.md" >"$work/notes-$index.md"
done

swiftc -O Scripts/process-memory.swift -o "$work/process-memory" 2>>"$work/log" || fail "could not build the memory helper"
# Prints "<total> <app> <web content> <other helpers>" in MB for the app.
memory() {
  "$work/process-memory" "$pid" | awk -v app="$pid" '
    { mb = $2 / 1048576; total += mb
      if ($1 == app) own += mb; else if ($3 ~ /WebContent/) web += mb; else other += mb; count++ }
    END { printf "%.0f %.0f %.0f %.0f %d\n", total, own, web, other, count - 1 }'
}

echo "Load average: $(sysctl -n vm.loadavg)"
echo

# Launch and first diagram, over several launches.
launches=() plantuml=() plantumlOpen=() mermaid=()
for run in $(seq "$runs"); do
  launch "$work/$run-sequence.puml"
  first="$(wait_for 60 first_window)" || fail "no window appeared"
  window="$(wait_for 30 window_for "$work/$run-sequence.puml")" || fail "the PlantUML file did not open"
  rendered="$(wait_for 60 milestone "$window" rendered)" || fail "the PlantUML diagram did not render"
  opened="$(milestone "$window" opened)"
  window="$(client open "{\"path\": \"$work/$run-flow.mmd\"}" | field id)"
  mermaidRendered="$(wait_for 60 milestone "$window" rendered)" || fail "the Mermaid diagram did not render"
  mermaidOpened="$(milestone "$window" opened)"
  check_background
  launches+=("$first") plantuml+=("$rendered") plantumlOpen+=($((rendered - opened))) mermaid+=($((mermaidRendered - mermaidOpened)))
  echo "Run $run: window at $first ms, PlantUML diagram at $rendered ms ($((rendered - opened)) ms after its window), Mermaid diagram $((mermaidRendered - mermaidOpened)) ms after its window"
  stop_app
done
echo

# Typing, then memory with ten windows, in one more launch.
launch
wait_for 60 first_window >/dev/null || fail "no window appeared"
sleep 2
read -r idleTotal idleApp idleWeb idleOther idleCount <<<"$(memory)"

# Records, for each key, the time from the key event until the editor has
# handled it and laid out the page again. WebKit stamps a key event with the
# time of the native event, so the figure includes the way through the app.
# A window in the background is hidden to its page, which then draws no
# frames, so the figure ends with a forced layout instead of a frame.
# The script goes on one line in a JSON string, so it has semicolons and no
# double quotes.
install_latency="$(tr '\n' ' ' <<'EOF'
  window.measuredKeys = [];
  if (!window.measuringKeys) {
    window.measuringKeys = true;
    addEventListener('keydown', (event) => {
      const start = event.timeStamp;
      setTimeout(() => {
        document.documentElement.getBoundingClientRect();
        if (getSelection().rangeCount) getSelection().getRangeAt(0).getBoundingClientRect();
        window.measuredKeys.push(performance.now() - start);
      }, 0);
    }, true);
  }
  return true;
EOF
)"
# Types 40 letters, one every 150 ms, as a fast typist does, and prints the
# latencies in milliseconds, one per line.
type_and_measure() {
  local window="$1" editor="$2"
  client eval "{\"window\": $window, \"editor\": \"$editor\", \"script\": \"$install_latency\"}" | field results.0.value >/dev/null ||
    fail "could not measure keys in the $editor editor"
  for letter in $(echo "measuredtypinglatencyinalargedocumentxyz" | fold -w1); do
    client key "{\"window\": $window, \"key\": \"$letter\"}" >/dev/null
    sleep 0.15
  done
  sleep 1
  client eval "{\"window\": $window, \"editor\": \"$editor\", \"script\": \"return window.measuredKeys.join(' ')\"}" | field results.0.value | tr ' ' '\n'
}
# Prints "<median> <95th percentile> <worst>" of the numbers on standard input.
percentiles() {
  sort -n | awk '{ v[NR] = $1 } END { if (NR == 0) exit 1; p = int(NR * 0.95 + 0.5); if (p < 1) p = 1; printf "%.0f %.0f %.0f %d\n", v[int((NR + 1) / 2)], v[p], v[NR], NR }'
}

large="$(client open "{\"path\": \"$work/large.md\"}" | field id)"
ready() {
  [[ "$(client eval "{\"window\": $large, \"editor\": \"markdown\", \"script\": \"return window.diagramStudio?.ready === true && document.querySelector('.ProseMirror')?.textContent.includes('Section 400')\"}" | field results.0.value)" == true ]] && echo true
}
wait_for 120 ready >/dev/null || fail "the large Markdown document did not load"
largeOpened="$(milestone "$large" opened)"
largeReady="$(client performance | field now)"
client focus "{\"window\": $large, \"editor\": \"markdown\"}" >/dev/null
# The cursor goes to the end of a paragraph in the middle of the document.
client eval "{\"window\": $large, \"editor\": \"markdown\", \"script\": \"const root = document.querySelector('.ProseMirror'); root.focus(); const text = root.querySelectorAll('p')[200].firstChild; getSelection().collapse(text, text.length)\"}" >/dev/null
latencies="$(type_and_measure "$large" markdown)"
[[ -n "$latencies" ]] || fail "no Markdown key latencies"
read -r markdownMedian markdownP95 markdownWorst markdownCount <<<"$(percentiles <<<"$latencies")"
wait_for 10 sh -c "Scripts/debug-client.sh document '{\"window\": $large}' | grep -q measuredtypinglatency && echo true" >/dev/null ||
  fail "the typed text did not reach the Markdown document"

source="$(client open "{\"path\": \"$work/large.puml\"}" | field id)"
wait_for 120 milestone "$source" rendered >/dev/null || fail "the large PlantUML file did not render"
client focus "{\"window\": $source, \"editor\": \"source\"}" >/dev/null
client key "{\"window\": $source, \"key\": \"down\", \"modifiers\": [\"cmd\"]}" >/dev/null
client key "{\"window\": $source, \"key\": \"up\"}" >/dev/null
client key "{\"window\": $source, \"key\": \"end\"}" >/dev/null
latencies="$(type_and_measure "$source" source)"
[[ -n "$latencies" ]] || fail "no source key latencies"
read -r sourceMedian sourceP95 sourceWorst sourceCount <<<"$(percentiles <<<"$latencies")"
wait_for 10 sh -c "Scripts/debug-client.sh document '{\"window\": $source}' | grep -q measuredtyping && echo true" >/dev/null ||
  fail "the typed text did not reach the PlantUML file"

# Ten windows: the two large documents, three PlantUML and three Mermaid
# diagrams, and two Markdown documents with two diagrams each.
diagrams=()
for index in $(seq $((runs + 1)) $((runs + 3))); do
  for file in "$index-sequence.puml" "$index-flow.mmd"; do
    diagrams+=("$(client open "{\"path\": \"$work/$file\"}" | field id)")
  done
done
for file in notes-1.md notes-2.md; do client open "{\"path\": \"$work/$file\"}" >/dev/null; done
for window in "${diagrams[@]}"; do
  wait_for 60 milestone "$window" rendered >/dev/null || fail "window $window did not render"
done
# Close the untitled document that the app opened at launch.
list="$(client windows)"
for index in $(seq 0 20); do
  file="$(field "windows.$index.file" <<<"$list" 2>/dev/null)" && continue
  id="$(field "windows.$index.id" <<<"$list" 2>/dev/null)" || break
  client close "{\"window\": $id, \"discard\": true}" >/dev/null
done
count="$(client windows | plutil -extract windows raw -o - -- -)"
[[ "$count" == 10 ]] || fail "$count windows are open instead of 10"
# Give the Markdown diagrams time to render and the memory time to settle.
sleep 5
check_background
read -r tenTotal tenApp tenWeb tenOther tenCount <<<"$(memory)"
stop_app

read -r launchBest launchMedian launchWorst <<<"$(printf '%s\n' "${launches[@]}" | summary)"
read -r plantumlBest plantumlMedian plantumlWorst <<<"$(printf '%s\n' "${plantuml[@]}" | summary)"
read -r openBest openMedian openWorst <<<"$(printf '%s\n' "${plantumlOpen[@]}" | summary)"
read -r mermaidBest mermaidMedian mermaidWorst <<<"$(printf '%s\n' "${mermaid[@]}" | summary)"

echo "Figures (best of $runs launches for launch and first diagram; median and worst in brackets)"
report "Launch to first window" "$launchBest" ms 1000 "(median $launchMedian, worst $launchWorst)"
report "Launch to first PlantUML diagram" "$plantumlBest" ms 2000 "(median $plantumlMedian, worst $plantumlWorst)"
report "  of which after its window" "$openBest" ms 1000 "(median $openMedian, worst $openWorst)"
report "First Mermaid diagram" "$mermaidBest" ms 1000 "(median $mermaidMedian, worst $mermaidWorst), from opening its window"
report "Open 250 KB Markdown document" "$((largeReady - largeOpened))" ms 3000 "until the editor shows the whole text"
report "Typing, 250 KB Markdown, median" "$markdownMedian" ms 16 "($markdownCount keys)"
report "Typing, 250 KB Markdown, 95th" "$markdownP95" ms 50 "(worst $markdownWorst)"
report "Typing, 400-line PlantUML, median" "$sourceMedian" ms 16 "($sourceCount keys)"
report "Typing, 400-line PlantUML, 95th" "$sourceP95" ms 50 "(worst $sourceWorst)"
report "Memory, one empty window" "$idleTotal" MB 400 "(app $idleApp, web content $idleWeb, other $idleOther; $idleCount helpers)"
report "Memory, ten windows" "$tenTotal" MB 1500 "(app $tenApp, web content $tenWeb, other $tenOther; $tenCount helpers)"
