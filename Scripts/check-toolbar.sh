#!/bin/bash
# Checks the customisable toolbar. It builds the debug app and reads the
# toolbar of a diagram window and of a Markdown window through the debug
# server: the default items, their labels, View > Hide Toolbar and Show
# Toolbar, and View > Customize Toolbar. It then changes the Markdown toolbar
# as the customisation palette does, quits, launches the app again and checks
# that the change stayed. The app stays in the background throughout. The
# debug build's saved toolbars are put back at the end. Run it from the
# repository root.
set -euo pipefail
cd "$(dirname "$0")/.."
./build-app.sh --debug >/dev/null 2>&1 || ./build-app.sh --debug

work="$(cd "$(mktemp -d)" && pwd -P)"
export DIAGRAMSTUDIO_DEBUG_PORT=0 DIAGRAMSTUDIO_DEBUG_PORT_FILE="$work/port"
executable="Diagram Studio Debug.app/Contents/MacOS/DiagramStudio"
domain=com.adaptiveconstant.diagramstudio.debug
keys=("NSToolbar Configuration DiagramStudio.diagram" "NSToolbar Configuration DiagramStudio.markdown")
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
# Saves the toolbars of the debug build, so the check starts from the
# defaults and leaves the user's choice as it was.
save_toolbars() {
  local index
  for index in "${!keys[@]}"; do
    defaults export "$domain" - | /usr/bin/python3 -I -c '
import plistlib, sys
value = plistlib.loads(sys.stdin.buffer.read()).get(sys.argv[1])
if value is not None: sys.stdout.buffer.write(plistlib.dumps(value))' "${keys[$index]}" >"$work/saved-$index.plist" || true
    defaults delete "$domain" "${keys[$index]}" 2>/dev/null || true
  done
}
restore_toolbars() {
  local index
  for index in "${!keys[@]}"; do
    defaults delete "$domain" "${keys[$index]}" 2>/dev/null || true
    [[ -s "$work/saved-$index.plist" ]] && defaults write "$domain" "${keys[$index]}" "$(cat "$work/saved-$index.plist")"
  done
}
cleanup() {
  stop_app
  restore_toolbars
  rm -rf "$work"
}
save_toolbars
trap cleanup EXIT

client() { Scripts/debug-client.sh "$@"; }
# Reads one value from a JSON reply on standard input.
field() { /usr/bin/plutil -extract "$1" raw -o - -- -; }
fail() {
  echo "FAIL: $1" >&2
  exit 1
}
# The identifiers of the window's toolbar items, without the split view's
# own items, separated by spaces.
items() {
  client toolbar "{\"window\": $1}" | /usr/bin/python3 -I -c '
import json, sys
print(" ".join(item["identifier"] for item in json.load(sys.stdin)["items"] if not item["identifier"].startswith("com.apple.")))'
}
# Fails when an item has no label or palette label, or Share is in the
# overflow menu.
check_labels() {
  client toolbar "{\"window\": $1}" | /usr/bin/python3 -I -c '
import json, sys
items = json.load(sys.stdin)["items"]
unlabelled = [item["identifier"] for item in items if not item["identifier"].startswith("com.apple.SwiftUI.splitViewSeparator") and not (item["label"] and item["paletteLabel"])]
if unlabelled: sys.exit("items without a label: %s" % unlabelled)
if any(item["identifier"] == "share" and item["overflow"] for item in items): sys.exit("Share is in the overflow menu")' \
    || fail "$2: the labels are incomplete"
}
launch() {
  rm -f "$work/port"
  "$executable" -ApplePersistenceIgnoreState YES 2>>"$work/log" &
  pid=$!
  disown
  for _ in $(seq 100); do
    [[ -s "$work/port" ]] && break
    sleep 0.1
  done
  [[ -s "$work/port" ]] || { cat "$work/log" >&2; fail "the server did not start"; }
}
expect_items() {
  local actual
  actual="$(items "$1")"
  [[ "$actual" == "$2" ]] || fail "$3: expected \"$2\", got \"$actual\""
  echo "$3: $actual"
}

diagram_defaults="renderer export share"
markdown_defaults="textStyle bold italic link bulletList numberedList table insertDiagram inspector share"

launch
diagram="$(client new '{"kind": "plantuml"}' | field id)"
markdown="$(client new '{"kind": "markdown"}' | field id)"
reply="$(client toolbar "{\"window\": $diagram}")"
[[ "$(field customizable <<<"$reply")" == true && "$(field autosaves <<<"$reply")" == true ]] || fail "the toolbar cannot be customised: $reply"
[[ "$(field identifier <<<"$reply")" == DiagramStudio.diagram ]] || fail "the diagram toolbar has the identifier $(field identifier <<<"$reply")"
expect_items "$diagram" "$diagram_defaults" "diagram toolbar"
check_labels "$diagram" "diagram toolbar"
[[ "$(client toolbar "{\"window\": $markdown}" | field identifier)" == DiagramStudio.markdown ]] || fail "the Markdown toolbar has the wrong identifier"
expect_items "$markdown" "$markdown_defaults" "Markdown toolbar"
check_labels "$markdown" "Markdown toolbar"

# View > Hide Toolbar and Show Toolbar. The item's title follows the
# window's toolbar.
client perform-menu "{\"window\": $markdown, \"path\": [\"View\", \"Hide Toolbar\"]}" >/dev/null
[[ "$(client toolbar "{\"window\": $markdown}" | field visible)" == false ]] || fail "Hide Toolbar did not hide the toolbar"
[[ "$(client menu "{\"window\": $markdown, \"path\": [\"View\", \"Show Toolbar\"]}" | field title)" == "Show Toolbar" ]] || fail "the menu does not offer Show Toolbar"
client perform-menu "{\"window\": $markdown, \"path\": [\"View\", \"Show Toolbar\"]}" >/dev/null
[[ "$(client toolbar "{\"window\": $markdown}" | field visible)" == true ]] || fail "Show Toolbar did not show the toolbar"
echo "View > Hide Toolbar and Show Toolbar work"

# View > Customize Toolbar opens the palette as a sheet on the window.
client perform-menu "{\"window\": $diagram, \"path\": [\"View\", \"Customize Toolbar\"]}" >/dev/null
for _ in $(seq 50); do
  [[ "$(client toolbar "{\"window\": $diagram}" | field customizing)" == true ]] && break
  sleep 0.1
done
[[ "$(client toolbar "{\"window\": $diagram}" | field customizing)" == true ]] || fail "Customize Toolbar did not open the palette"
client toolbar "{\"window\": $diagram, \"endCustomization\": true}" >/dev/null
[[ "$(client toolbar "{\"window\": $diagram}" | field customizing)" == false ]] || fail "the palette did not close"
echo "View > Customize Toolbar opens the palette"

# Changes the Markdown toolbar as the palette does: Table out, Print and
# Task List in, and Icon and Text.
index="$(client toolbar "{\"window\": $markdown}" | /usr/bin/python3 -I -c '
import json, sys
print([item["identifier"] for item in json.load(sys.stdin)["items"]].index("table"))')"
client toolbar "{\"window\": $markdown, \"remove\": $index}" >/dev/null
client toolbar "{\"window\": $markdown, \"insert\": \"taskList\", \"index\": $index}" >/dev/null
client toolbar "{\"window\": $markdown, \"insert\": \"print\", \"index\": $((index + 1))}" >/dev/null
client toolbar "{\"window\": $markdown, \"displayMode\": \"iconAndLabel\"}" >/dev/null
customised="textStyle bold italic link bulletList numberedList taskList print insertDiagram inspector share"
expect_items "$markdown" "$customised" "customised Markdown toolbar"
check_labels "$markdown" "customised Markdown toolbar"
[[ "$(client windows | field active)" == false ]] || fail "the app became active"

# The choice stays after a relaunch, and the diagram toolbar keeps its own.
stop_app
launch
markdown="$(client new '{"kind": "markdown"}' | field id)"
diagram="$(client new '{"kind": "plantuml"}' | field id)"
expect_items "$markdown" "$customised" "Markdown toolbar after a relaunch"
[[ "$(client toolbar "{\"window\": $markdown}" | field displayMode)" == iconAndLabel ]] || fail "Icon and Text did not stay"
expect_items "$diagram" "$diagram_defaults" "diagram toolbar after a relaunch"
[[ "$(client windows | field active)" == false ]] || fail "the app became active"
echo "Toolbar check passed."
