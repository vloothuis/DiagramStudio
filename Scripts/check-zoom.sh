#!/bin/bash
# Checks the zoom of the preview and of an expanded diagram through the
# debug control server. It builds the debug app, opens a PlantUML file and a
# Markdown file, and checks Fit and centring, the zoom steps, scrolling in
# both directions, a pinch around a point, smart zoom, a drag that moves the
# diagram, the arrow keys, the zoom and scroll position after an edit and
# after an error, the VoiceOver announcements, and the zoom of an expanded
# Markdown diagram. A real pinch, a two-finger double tap and a real mouse
# drag cannot be sent to an app in the background: the check calls the same
# code that they call. The app stays in the background throughout. It saves
# screenshots in .ignored/zoom. Run it from the repository root.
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
# Runs a script in the window's preview and prints its value as JSON.
js() {
  /usr/bin/python3 -c 'import json,sys; print(json.dumps({"window": int(sys.argv[1]), "editor": sys.argv[2], "script": sys.argv[3]}))' "$1" "$2" "$3" >"$work/body"
  client eval "$(cat "$work/body")" | /usr/bin/python3 -c 'import json,sys; print(json.dumps(json.load(sys.stdin)["results"][0].get("value")))'
}
# Prints a Python expression over the window's `document` reply, such as
# 'd["previewPercent"]' or 'p["scrollY"]' for the preview page's state. The
# expressions come from this script only.
check() {
  client document "{\"window\": $1}" | /usr/bin/python3 -c 'import json,sys
d = json.load(sys.stdin); p = d.get("preview") or {}
print(eval(sys.argv[1]))' "$2"
}
# Waits up to 10 seconds until the expression is True.
expect() {
  local window="$1" expression="$2" message="$3" value=""
  local end=$((SECONDS + 10))
  while ((SECONDS < end)); do
    value="$(check "$window" "$expression" 2>/dev/null || true)"
    [[ "$value" == True ]] && return 0
    sleep 0.1
  done
  fail "$message: $(check "$window" '{k: d.get(k) for k in ("previewZoom", "previewPercent", "previewFitScale", "error")} | {"preview": p}' 2>&1)"
}
# The fraction of the diagram under a point of the pane, as "x y".
under() {
  check "$1" "'%.4f %.4f' % (($2 - p['imageX']) / p['imageWidth'], ($3 - p['imageY']) / p['imageHeight'])"
}
same_point() {
  /usr/bin/python3 -c 'import sys; a = list(map(float, sys.argv[1].split())); b = list(map(float, sys.argv[2].split())); sys.exit(0 if all(abs(x - y) < 0.003 for x, y in zip(a, b)) else 1)' "$1" "$2"
}
shot() {
  client screenshot "{\"window\": $1, \"path\": \"$work/$2.png\", \"drawn\": true}" >/dev/null
  mkdir -p .ignored/zoom && cp "$work/$2.png" ".ignored/zoom/$2.png"
}

printf '@startuml\nAlice -> Bob: Hello\nBob -> Carol: Pass it on\nCarol --> Alice: Done\n@enduml\n' >"$work/zoom.puml"
printf '# Zoom\n\nText.\n\n```plantuml\n@startuml\nAlice -> Bob: Hello\n@enduml\n```\n' >"$work/zoom.md"

"Diagram Studio Debug.app/Contents/MacOS/DiagramStudio" -ApplePersistenceIgnoreState YES 2>"$work/log" &
pid=$!
for _ in $(seq 100); do
  [[ -s "$work/port" ]] && break
  sleep 0.1
done
[[ -s "$work/port" ]] || { cat "$work/log" >&2; fail "the server did not start"; }

doc="$(client open "{\"path\": \"$work/zoom.puml\"}" | field id)"
expect "$doc" 'p.get("imageWidth", 0) > 0' "the preview did not show the diagram"

# Fit shows the whole diagram, centred, without scrolling.
expect "$doc" 'd["previewZoom"] == 0 and not p["canPan"] and p["maxScrollX"] == 0 and p["maxScrollY"] == 0' "Fit scrolls"
expect "$doc" 'abs(p["imageX"] - (p["viewportWidth"] - p["imageWidth"]) / 2) < 1' "the fitted diagram is not centred"
expect "$doc" 'd["previewPercent"] == int(d["previewFitScale"] * 100 + 0.5)' "the percentage does not show Fit's scale"
shot "$doc" fit
echo "Fit shows the whole diagram, centred"

# Actual size of a small diagram is centred too.
client zoom "{\"window\": $doc, \"zoom\": 1}" >/dev/null
expect "$doc" 'p["scale"] == 1 and not p["canPan"] and abs(p["imageX"] - (p["viewportWidth"] - p["imageWidth"]) / 2) < 1' "actual size is not centred"
# Zoom In and Zoom Out go to the next step.
client zoom "{\"window\": $doc, \"step\": 1}" >/dev/null
expect "$doc" 'd["previewPercent"] == 125' "Zoom In did not go to 125%"
client zoom "{\"window\": $doc, \"step\": -2}" >/dev/null
expect "$doc" 'd["previewPercent"] == 75' "Zoom Out did not go to 75%"
echo "Zoom In and Zoom Out go in steps"

# At 800% the diagram scrolls both ways, and the middle stayed in place.
client zoom "{\"window\": $doc, \"zoom\": 1}" >/dev/null
expect "$doc" 'p["scale"] == 1 and not p["animating"]' "actual size did not show"
middle="$(check "$doc" '"%d %d" % (p["viewportWidth"] / 2, p["viewportHeight"] / 2)')"
before="$(under "$doc" $middle)"
client zoom "{\"window\": $doc, \"zoom\": 8}" >/dev/null
expect "$doc" 'p["scale"] == 8 and not p["animating"] and p["maxScrollX"] > 0 and p["maxScrollY"] > 0 and p["canPan"]' "800% does not scroll both ways"
same_point "$before" "$(under "$doc" $middle)" || fail "the zoom moved the middle of the pane: $before, then $(under "$doc" $middle)"
expect "$doc" 'd["previewPercent"] == 800' "the percentage is not 800%"
shot "$doc" zoomed-800
echo "A zoomed diagram scrolls both ways and keeps its middle in place"

# Zoom In stops at 800%.
client zoom "{\"window\": $doc, \"step\": 1}" >/dev/null
expect "$doc" 'd["previewPercent"] == 800' "Zoom In went past 800%"

# A pinch keeps the point under the pointer, as the trackpad sends it. The
# diagram is larger than the pane before and after, so it is not centred.
client zoom "{\"window\": $doc, \"zoom\": 4}" >/dev/null
expect "$doc" 'p["scale"] == 4 and not p["animating"]' "400% did not show"
js "$doc" preview "document.getElementById('viewport').scrollTo(40, 30); return true" >/dev/null
point="$(check "$doc" '"%d %d" % (p["viewportWidth"] * 0.6, p["viewportHeight"] * 0.4)')"
before="$(under "$doc" $point)"
client magnify "{\"window\": $doc, \"magnification\": 0.5, \"x\": ${point% *}, \"y\": ${point#* }}" >/dev/null
expect "$doc" 'p["scale"] == 6 and d["previewZoom"] == 6' "the pinch did not zoom to 600%"
same_point "$before" "$(under "$doc" $point)" || fail "the pinch moved the point under the pointer: $before, then $(under "$doc" $point)"
echo "A pinch zooms around the pointer"

# Smart zoom: from any zoom to Fit, and from Fit to actual size.
client magnify "{\"window\": $doc, \"smart\": true, \"x\": ${point% *}, \"y\": ${point#* }}" >/dev/null
expect "$doc" 'd["previewZoom"] == 0 and p["fit"] and not p["animating"]' "smart zoom did not go to Fit"
client magnify "{\"window\": $doc, \"smart\": true, \"x\": ${point% *}, \"y\": ${point#* }}" >/dev/null
expect "$doc" 'd["previewZoom"] == 1 and p["scale"] == 1' "smart zoom did not go to actual size"
echo "Smart zoom switches between Fit and actual size"

# A drag on the empty space moves the diagram, and so does a drag on the
# diagram with Space held. The page gets the same events as from a mouse.
client zoom "{\"window\": $doc, \"zoom\": 4}" >/dev/null
expect "$doc" 'p["scale"] == 4 and not p["animating"]' "400% did not show"
js "$doc" preview "document.getElementById('viewport').scrollTo(100, 100); return true" >/dev/null
moved="$(js "$doc" preview "
  const viewport = document.getElementById('viewport'), image = document.getElementById('diagram'), stage = document.getElementById('stage')
  const send = (target, type, x, y) => target.dispatchEvent(new MouseEvent(type, { bubbles: true, cancelable: true, clientX: x, clientY: y, button: 0 }))
  send(stage, 'mousedown', 5, 5)
  const grabbing = viewport.classList.contains('panning')
  send(window, 'mousemove', 65, 45)
  send(window, 'mouseup', 65, 45)
  const empty = [viewport.scrollLeft, viewport.scrollTop]
  window.dispatchEvent(new KeyboardEvent('keydown', { key: ' ', bubbles: true }))
  const open = getComputedStyle(image).cursor
  const box = image.getBoundingClientRect()
  send(image, 'mousedown', box.left + 50, box.top + 50)
  send(window, 'mousemove', box.left + 20, box.top + 30)
  send(window, 'mouseup', box.left + 20, box.top + 30)
  window.dispatchEvent(new KeyboardEvent('keyup', { key: ' ', bubbles: true }))
  return { grabbing, empty, open, space: [viewport.scrollLeft, viewport.scrollTop], after: getComputedStyle(image).cursor }")"
/usr/bin/python3 -c 'import json,sys; m = json.loads(sys.argv[1]); sys.exit(0 if m["grabbing"] and m["empty"] == [40, 60] and m["space"] == [70, 80] and m["open"] == "grab" and m["after"] == "default" else 1)' "$moved" \
  || fail "a drag did not move the diagram as expected: $moved"
echo "A drag on the empty space, or with Space held, moves the diagram"

# The arrow keys and Page Down scroll the zoomed diagram.
client focus "{\"window\": $doc, \"editor\": \"preview\"}" >/dev/null
js "$doc" preview "document.getElementById('viewport').focus(); document.getElementById('viewport').scrollTo(0, 0); return true" >/dev/null
client key "{\"window\": $doc, \"key\": \"down\"}" >/dev/null
expect "$doc" 'p["scrollY"] > 0' "the down arrow did not scroll"
# WebKit scrolls smoothly; the next key waits until the scroll ends.
sleep 0.5
client key "{\"window\": $doc, \"key\": \"right\"}" >/dev/null
expect "$doc" 'p["scrollX"] > 0' "the right arrow did not scroll"
sleep 0.5
top="$(check "$doc" 'p["scrollY"]')"
client key "{\"window\": $doc, \"key\": \"pageDown\"}" >/dev/null
expect "$doc" "p['scrollY'] > $top + 100" "Page Down did not scroll"
echo "The arrow keys and Page Down scroll the diagram"

# An edit renders again with the same zoom and scroll position.
js "$doc" preview "document.getElementById('viewport').scrollTo(120, 90); return true" >/dev/null
expect "$doc" 'p["scrollX"] == 120 and p["scrollY"] == 90' "the preview did not scroll"
length="$(check "$doc" 'd["svgLength"]')"
js "$doc" source "const view = document.querySelector('.cm-content').cmTile.root.view; const end = view.state.doc.toString().indexOf('@enduml'); view.dispatch({ changes: { from: end, insert: 'Alice -> Carol: Thanks\n' } }); return true" >/dev/null
expect "$doc" "d['svgLength'] != $length and d['error'] is None" "the edit did not render"
expect "$doc" 'd["previewZoom"] == 4 and p["scale"] == 4 and p["scrollX"] == 120 and p["scrollY"] == 90' "the render lost the zoom or the scroll position"
echo "A render after an edit keeps the zoom and the scroll position"

# After an error the preview comes back at the same zoom and scroll position.
js "$doc" source "const view = document.querySelector('.cm-content').cmTile.root.view; const end = view.state.doc.toString().indexOf('@enduml'); view.dispatch({ changes: { from: end, insert: 'this is not plantuml\n' } }); return true" >/dev/null
expect "$doc" 'd["error"] is not None' "the error did not show"
js "$doc" source "const view = document.querySelector('.cm-content').cmTile.root.view; const text = view.state.doc.toString(); const from = text.indexOf('this is not'); view.dispatch({ changes: { from, to: from + 'this is not plantuml\n'.length } }); return true" >/dev/null
expect "$doc" 'd["error"] is None and p.get("scale") == 4 and p["scrollX"] == 120 and p["scrollY"] == 90' "the preview after the error lost the zoom or the scroll position"
echo "The preview after an error comes back at the same zoom and scroll position"

# VoiceOver hears the zoom once it has stayed for a moment, so not every
# step of this check is announced.
announcements="$(client announcements)"
for message in "Zoom 800%" "Zoom 400%"; do
  grep -qF "\"$message\"" <<<"$announcements" || fail "\"$message\" was not announced: $announcements"
done
echo "The zoom is announced"
client close "{\"window\": $doc, \"discard\": true}" >/dev/null

# An expanded Markdown diagram zooms and scrolls in the same way.
markdown="$(client open "{\"path\": \"$work/zoom.md\"}" | field id)"
for _ in $(seq 100); do
  [[ "$(js "$markdown" markdown "return window.diagramStudio?.ready === true")" == true ]] && break
  sleep 0.1
done
expect "$markdown" 'd["previewZoom"] is None' "a Markdown document has a preview zoom"
client expand "{\"window\": $markdown, \"diagram\": 0}" >/dev/null
expect "$markdown" 'd["expandedDiagram"] == 0 and d["previewZoom"] == 0 and p.get("fit") and not p["canPan"]' "the expanded diagram is not fitted"
client zoom "{\"window\": $markdown, \"zoom\": 8}" >/dev/null
expect "$markdown" 'd["previewPercent"] == 800 and p["scale"] == 8 and p["maxScrollX"] > 0 and p["maxScrollY"] > 0' "the expanded diagram does not scroll at 800%"
client magnify "{\"window\": $markdown, \"magnification\": -0.5}" >/dev/null
expect "$markdown" 'd["previewZoom"] == 4 and p["scale"] == 4' "a pinch did not zoom the expanded diagram"
shot "$markdown" expanded-400
client expand "{\"window\": $markdown, \"collapse\": true}" >/dev/null
expect "$markdown" 'd["expandedDiagram"] is None and d["previewZoom"] is None' "the diagram did not collapse"
echo "An expanded Markdown diagram zooms and scrolls"
client close "{\"window\": $markdown, \"discard\": true}" >/dev/null

[[ "$(client windows | field active)" == false ]] || fail "the app became active"
echo "All zoom checks passed"
