#!/bin/bash
# Runs the debug app in the pseudo-language en-XA and checks that the app's
# own text is translated. build-app.sh gives debug builds this language: each
# string is accented, longer and in brackets, such as "[Éẋþöŕţ ··]".
#
# The script launches the app in the background, opens a new diagram, a
# Markdown document, each tab of Settings and Acknowledgements, and reads
# the menu bar and the accessibility tree of each window through the debug
# server. It fails when a title or label there is the English text of a
# string in Resources/Localizable.xcstrings, because the app then showed it
# without a translation. Text from macOS, such as the Edit menu, stays English, as
# macOS has no en-XA.
#
# Pass --keep to leave the app running for a look. The script prints the
# port file to use with Scripts/debug-client.sh, and the PID to quit it with.
# Run it from the repository root.
set -euo pipefail
cd "$(dirname "$0")/.."
keep=false
for argument in "$@"; do
  case "$argument" in
    --keep) keep=true ;;
    *) echo "Unknown option $argument" >&2; exit 2 ;;
  esac
done
./build-app.sh --debug >/dev/null 2>&1 || ./build-app.sh --debug

work="$(cd "$(mktemp -d)" && pwd -P)"
export DIAGRAMSTUDIO_DEBUG_PORT=0 DIAGRAMSTUDIO_DEBUG_PORT_FILE="$work/port"
executable="Diagram Studio Debug.app/Contents/MacOS/DiagramStudio"
pid=""
# Quits the app that this script launched. Other copies keep running.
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
fail() {
  echo "FAIL: $1" >&2
  exit 1
}
client() { Scripts/debug-client.sh "$@"; }

"$executable" -ApplePersistenceIgnoreState YES -AppleLanguages '(en-XA)' 2>>"$work/log" &
pid=$!
disown
for _ in $(seq 100); do
  [[ -s "$work/port" ]] && break
  sleep 0.1
done
[[ -s "$work/port" ]] || { cat "$work/log" >&2; fail "the server did not start"; }

cp "Examples/Getting Started.md" "$work/Notes.md"
client new '{"kind": "mermaid"}' >/dev/null
client open "{\"path\": \"$work/Notes.md\"}" >/dev/null
client perform-menu '{"path": ["Diagram Studio", "Settings…"]}' >/dev/null
# Acknowledgements has its title in the pseudo-language, as the check expects.
acknowledgements="$(client menus | /usr/bin/python3 -I -c '
import json, sys
items = json.load(sys.stdin)["menus"][0]["items"]
print(next((item["title"] for item in items if item["title"].startswith("[Áçķñöŵļéðĝéɱéñţš")), ""))')"
[[ -n "$acknowledgements" ]] || fail "the app menu has no Acknowledgements item in the pseudo-language"
client perform-menu "{\"path\": [\"Diagram Studio\", \"$acknowledgements\"]}" >/dev/null
# The editors and the previews load in their web views.
sleep 4

client menus >"$work/menus.json"
for id in $(client windows | /usr/bin/python3 -I -c 'import json, sys; print(" ".join(str(w["id"]) for w in json.load(sys.stdin)["windows"]))'); do
  client accessibility-audit "{\"window\": $id, \"tree\": true}" >"$work/window-$id.json"
done
# Settings shows one tab at a time, so each tab gets its own tree.
for tab in general diagrams checks assistant; do
  id="$(client settings "{\"tab\": \"$tab\"}" | /usr/bin/python3 -I -c 'import json, sys; print(json.load(sys.stdin).get("id", ""))')"
  [[ -n "$id" ]] || fail "Settings did not open at $tab"
  client accessibility-audit "{\"window\": $id, \"tree\": true}" >"$work/window-settings-$tab.json"
done

/usr/bin/python3 -I - "$work" Resources/Localizable.xcstrings <<'EOF'
import glob, json, os, re, sys
work, catalog = sys.argv[1], sys.argv[2]
strings = json.load(open(catalog))["strings"]
# macOS shows these texts itself, in English, in the File, Edit, Window and
# Help menus, in a new document's title, in a search field and on the Help
# button.
system = {"Close", "Save", "Save As…", "Share", "Zoom", "Search", "Untitled", "Delete", "Duplicate", "Help"}
# The English text of each string that is translated. A number in a key
# matches any number, so "%lld lines" matches "5 lines". Keys with text in
# them, such as "Show %@", would match too much and are left out.
patterns = []
for key, entry in strings.items():
    if entry.get("shouldTranslate") is False or key in system or "%@" in key or not re.search(r"[A-Za-z]{2}", key):
        continue
    parts = re.split(r"%(?:\d+\$)?(?:lld|ld|d)", key)
    patterns.append((key, re.compile("^" + r"[\d.,]+".join(map(re.escape, parts)) + "$")))

texts = []
def menu(items, path):
    for item in items:
        texts.append((" > ".join(path + [item["title"]]), item["title"]))
        menu(item.get("items", []), path + [item["title"]])
menu(json.load(open(os.path.join(work, "menus.json")))["menus"], ["menu"])
windows = sorted(glob.glob(os.path.join(work, "window-*.json")))
for name in windows:
    reply = json.load(open(name))
    where = "window \"%s\"" % reply["window"]["title"]
    texts.append((where + " title", reply["window"]["title"]))
    for line in reply.get("tree", []):
        # A line is a role, then the quoted name and value.
        for text in re.findall(r'"((?:[^"\\]|\\.)*)"', line):
            texts.append((where + ": " + line.strip(), text))

problems = sorted({"%s: \"%s\" is English" % (where, text)
                   for where, text in texts for key, pattern in patterns if pattern.match(text)})
for problem in problems:
    print(problem, file=sys.stderr)
pseudo = sum(1 for _, text in texts if text.startswith("["))
print("Read %d texts in the menus and %d windows; %d are in the pseudo-language." % (len(texts), len(windows), pseudo))
if problems or pseudo == 0:
    sys.exit(1)
EOF
echo "Pseudo-language check passed."

if $keep; then
  echo "The app keeps running as PID $pid."
  echo "DIAGRAMSTUDIO_DEBUG_PORT_FILE=$work/port Scripts/debug-client.sh windows"
  echo "Quit it with: kill $pid"
  trap - EXIT
fi
