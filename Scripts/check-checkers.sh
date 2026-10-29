#!/bin/bash
# Checks Scripts > Checkers through the debug control server. It builds the
# debug app and puts test checkers in a folder of their own in the Checkers
# folder of the debug build's scripts folder,
# ~/Library/Application Scripts/<debug bundle id>/Checkers, which it
# removes at the end. It checks the menu, findings in the Markdown editor
# and in the source editor of a diagram file, the language and the file
# that a checker gets, findings that move with typing and come back after
# the pause, a checker that takes too long, Next Finding with its
# announcement, turning a checker off, and the built-in checkers. With Vale
# installed, it also runs the Vale example with a small style in a
# temporary folder. The app stays in the background throughout. Run it
# from the repository root.
set -euo pipefail
cd "$(dirname "$0")/.."
./build-app.sh --debug >/dev/null 2>&1 || ./build-app.sh --debug

app="Diagram Studio Debug.app"
identifier="$(/usr/libexec/PlistBuddy -c "Print :CFBundleIdentifier" "$app/Contents/Info.plist")"
work="$(cd "$(mktemp -d)" && pwd -P)"
export DIAGRAMSTUDIO_DEBUG_PORT=0 DIAGRAMSTUDIO_DEBUG_PORT_FILE="$work/port"
folder_name="Check $$"
checkers_folder="$HOME/Library/Application Scripts/$identifier/Checkers"
[[ -d "$checkers_folder" ]] && made_checkers_folder=false || made_checkers_folder=true
checkers="$checkers_folder/$folder_name"
# Screenshots go to the main checkout, or to this one when that is not writable.
screenshots="/Users/jeroen/Work/DiagramStudio/.ignored/checkers"
mkdir -p "$screenshots" 2>/dev/null && [[ -w "$screenshots" ]] || { screenshots="$PWD/.ignored/checkers"; mkdir -p "$screenshots"; }
pid=""
# The checkers that were on before the check, which it turns on again.
enabled_before=""
stop_app() {
  [[ -n "$pid" ]] && kill -0 "$pid" 2>/dev/null || return 0
  Scripts/debug-client.sh quit >/dev/null 2>&1 || true
  for _ in $(seq 50); do
    kill -0 "$pid" 2>/dev/null || return 0
    sleep 0.1
  done
  kill "$pid" 2>/dev/null || true
}
restore_settings() {
  [[ -n "$pid" && -s "$work/port" ]] || return 0
  for name in "Long Sentences" "Em Dashes" "Passive Voice"; do
    grep -qxF "built-in:$name" <<<"$enabled_before" && on=true || on=false
    Scripts/debug-client.sh set-checker "{\"name\": \"$name\", \"enabled\": $on}" >/dev/null 2>&1 || true
  done
  for name in Probe Slow Vale; do
    Scripts/debug-client.sh set-checker "{\"name\": \"$folder_name/$name\", \"enabled\": false}" >/dev/null 2>&1 || true
  done
}
cleanup() {
  restore_settings
  stop_app
  rm -rf "$work" "$checkers"
  if $made_checkers_folder; then rmdir "$checkers_folder" 2>/dev/null || true; fi
}
trap cleanup EXIT

client() { Scripts/debug-client.sh "$@"; }
field() { /usr/bin/plutil -extract "$1" raw -o - -- -; }
fail() {
  echo "FAIL: $1" >&2
  if [[ -n "${CHECKERS_DEBUG:-}" && -n "${doc:-}" ]]; then
    client checkers >&2 || true
    client findings "{\"window\": $doc}" >&2 || true
    js "$doc" markdown "return JSON.stringify(window.diagramStudio.checkText())" >&2 || true
    tail -20 "$work/log" >&2
  fi
  exit 1
}
js() { client eval "{\"window\": $1, \"editor\": \"$2\", \"script\": \"$3\"}" | field results.0.value; }
expect() {
  local expected="$1" message="$2" value=""
  shift 2
  local end=$((SECONDS + 15))
  while ((SECONDS < end)); do
    value="$("$@" 2>/dev/null || true)"
    [[ "$value" == "$expected" ]] && return 0
    sleep 0.2
  done
  fail "$message: expected '$expected', got '$value'"
}
set_checker() { client set-checker "{\"name\": \"$1\", \"enabled\": $2}" >/dev/null; }
# The findings of a window, one per line: name|severity|text|message, and
# line:column in the source editor.
findings() {
  client findings "{\"window\": $1}" | /usr/bin/python3 -c 'import json,sys
for f in json.load(sys.stdin)["findings"] or []:
    place = "|%s:%s" % (f["line"], f["column"]) if "line" in f else ""
    print("|".join([f["name"], f["severity"], f["text"], f["message"]]) + place)'
}
# The findings of one checker.
findings_of() { findings "$1" | { grep "^$2|" || true; }; }

mkdir -p "$checkers"
# Probe underlines each PROBE with the language and the file's name.
cat >"$checkers/Probe.sh" <<'EOF'
#!/bin/sh
exec awk -v lang="$DIAGRAM_STUDIO_LANGUAGE" -v file="$(basename "$DIAGRAM_STUDIO_FILE")" -v kind="$DIAGRAM_STUDIO_KIND" '
{ rest = $0; offset = 0
  while ((at = index(rest, "PROBE")) > 0) {
    print NR ":" offset + at "-" offset + at + 4 ": error: probe " lang " " kind " " file
    offset += at + 4; rest = substr(rest, at + 5)
  } }'
EOF
# Slow takes longer than the time limit, so its finding never shows.
printf '#!/bin/sh\nsleep 8\necho "1:1: error: too late"\n' >"$checkers/Slow.sh"
chmod +x "$checkers"/*.sh

cat >"$work/check.md" <<'EOF'
# Controle

Dit is een gewone zin met het woord PROBE erin, en de tekst is in het Nederlands geschreven.

```plantuml
Alice -> Bob : PROBE
```

Gebruik `PROBE` in code. Daarna volgt een heel lange zin die veel te veel woorden heeft omdat hij maar doorgaat en doorgaat zonder punt en zonder komma totdat de lezer het niet meer kan volgen.
EOF
printf '@startuml\nAlice -> Bob : PROBE here\n@enduml\n' >"$work/check.puml"

"$app/Contents/MacOS/DiagramStudio" -ApplePersistenceIgnoreState YES 2>"$work/log" &
pid=$!
for _ in $(seq 100); do
  [[ -s "$work/port" ]] && break
  sleep 0.1
done
[[ -s "$work/port" ]] || { cat "$work/log" >&2; fail "the server did not start"; }

enabled_before="$(client checkers | /usr/bin/python3 -c 'import json,sys
for c in json.load(sys.stdin)["checkers"]:
    if c["enabled"]: print(c["id"])')"

# The menu has the Checkers submenu with the test folder, the built-in
# checkers and Open Checkers Folder, and Next and Previous Finding.
items="$(client menus | /usr/bin/plutil -extract menus json -o - -- - | /usr/bin/python3 -c 'import json,sys
def walk(items, prefix=""):
    for item in items:
        print(prefix + item["title"])
        walk(item.get("items", []), prefix + item["title"] + "/")
menu = next(m for m in json.load(sys.stdin) if m["title"] == "Scripts")
walk(menu["items"])')"
for item in "Checkers/$folder_name/Probe" "Checkers/Long Sentences" "Checkers/Passive Voice" "Checkers/Em Dashes" "Checkers/Abbreviations" "Checkers/Difficult Words" "Checkers/Open Checkers Folder" "Next Finding" "Previous Finding"; do
  grep -qxF "$item" <<<"$items" || fail "the Scripts menu has no item $item: $items"
done
grep -q "^$folder_name/" <<<"$items" && fail "the checkers show as text filters"
echo "The Scripts menu has the Checkers submenu and Next and Previous Finding"

set_checker "$folder_name/Probe" true
set_checker "$folder_name/Slow" true
set_checker "Long Sentences" true

doc="$(client open "{\"path\": \"$work/check.md\"}" | field id)"
expect true "the Markdown editor did not load" js "$doc" markdown "return window.diagramStudio?.ready === true && document.querySelector('.ProseMirror')?.textContent.includes('Controle')"

# Only the PROBE in the paragraph: the diagram is not text in the editor,
# and the checker gets the inline code as Markdown but the finding maps
# to the code in the editor, which is shown.
expect "Probe|error|PROBE|probe nl markdown check.md
Probe|error|PROBE|probe nl markdown check.md" "the probe findings are wrong" findings_of "$doc" Probe
expect 1 "Long Sentences found nothing" eval 'findings_of "$doc" "Long Sentences" | wc -l | tr -d " "'
findings_of "$doc" "Long Sentences" | grep -q "|warning|.*|Deze zin heeft" || fail "Long Sentences did not use Dutch: $(findings_of "$doc" "Long Sentences")"
[[ "$(js "$doc" markdown "return document.querySelectorAll('.ProseMirror .finding-error').length > 0 && getComputedStyle(document.querySelector('.ProseMirror .finding-error')).textDecorationStyle")" == wavy ]] || fail "the underline is not wavy"
[[ "$(js "$doc" markdown "return document.querySelector('.ProseMirror .finding-error').title")" == "probe nl markdown check.md (Probe)" ]] || fail "the hover text is wrong"
echo "Findings show in the Markdown editor with the language and the file"

client screenshot "{\"window\": $doc, \"path\": \"$screenshots/markdown-findings.png\", \"drawn\": true}" >/dev/null

# Slow took longer than the time limit, so it shows nothing.
sleep 6
[[ -z "$(findings_of "$doc" Slow)" ]] || fail "the slow checker showed findings"
echo "A checker that takes too long shows nothing"

# Typing moves the findings with the text, and the checkers run again
# after the pause. Findings for the old text never show at new places.
client focus "{\"window\": $doc, \"editor\": \"markdown\"}" >/dev/null
js "$doc" markdown "const node = [...document.querySelectorAll('.ProseMirror p')].find(p => p.textContent.startsWith('Dit is')).firstChild; getSelection().setBaseAndExtent(node, 0, node, 0); return true" >/dev/null
client type "{\"window\": $doc, \"text\": \"Nu PROBE twee. \"}" >/dev/null
[[ "$(findings_of "$doc" Probe | cut -d'|' -f3 | sort -u)" == PROBE ]] || fail "a finding moved off its word while typing: $(findings_of "$doc" Probe)"
expect 3 "the checkers did not run again after typing" eval 'findings_of "$doc" Probe | wc -l | tr -d " "'
[[ "$(findings_of "$doc" Probe | cut -d'|' -f3 | sort -u)" == PROBE ]] || fail "the new findings are at the wrong places: $(findings_of "$doc" Probe)"
echo "Findings move with typing and come back after the pause"

# Next Finding selects the first finding and VoiceOver reads its message.
js "$doc" markdown "const node = document.querySelector('.ProseMirror h1').firstChild; getSelection().setBaseAndExtent(node, 0, node, 0); return true" >/dev/null
announcement="$(client reveal-finding "{\"window\": $doc, \"direction\": 1}" | field announcements.0)"
[[ "$announcement" == "probe nl markdown check.md From Probe." ]] || fail "Next Finding announced '$announcement'"
[[ "$(js "$doc" markdown "const state = window.diagramStudio.viewState(); return state.head - state.anchor")" == 5 ]] || fail "Next Finding did not select the finding"
announcement="$(client reveal-finding "{\"window\": $doc, \"direction\": -1}" | field announcements.0)"
[[ "$announcement" == "Deze zin heeft"* ]] || fail "Previous Finding did not go around to the last finding: '$announcement'"
echo "Next and Previous Finding select findings and announce them"

# Turning a checker off removes its findings.
set_checker "Long Sentences" false
expect 0 "the findings of a checker that is off stayed" eval 'findings_of "$doc" "Long Sentences" | wc -l | tr -d " "'
echo "Turning a checker off removes its findings"

# The source editor of a diagram file: the kind and the place.
diagram="$(client open "{\"path\": \"$work/check.puml\"}" | field id)"
expect true "the source editor did not load" js "$diagram" source "return document.querySelector('.cm-content')?.textContent.includes('PROBE')"
# The language of a diagram's labels is often unclear, so it is not checked.
expect "Probe|error|PROBE|probe plantuml check.puml|2:16" "the source editor findings are wrong" eval 'findings_of "$diagram" Probe | sed "s/probe [a-z-]* /probe /"'
client screenshot "{\"window\": $diagram, \"path\": \"$screenshots/source-findings.png\", \"drawn\": true}" >/dev/null
echo "Findings show in the source editor of a diagram file"
client close "{\"window\": $diagram, \"discard\": true}" >/dev/null

# The built-in checkers on an English document.
set_checker "$folder_name/Probe" false
set_checker "$folder_name/Slow" false
set_checker "Em Dashes" true
set_checker "Passive Voice" true
printf '# English\n\nThe report was written by the team \342\200\224 and `it was written` in code.\n' >"$work/english.md"
english="$(client open "{\"path\": \"$work/english.md\"}" | field id)"
expect "Passive Voice|note|was written|Passive voice. Say who does what, if you can." "Passive Voice found the wrong text" findings_of "$english" "Passive Voice"
expect 1 "Em Dashes found the wrong number" eval 'findings_of "$english" "Em Dashes" | wc -l | tr -d " "'
echo "The built-in checkers find passive voice and em dashes in English"
client close "{\"window\": $english, \"discard\": true}" >/dev/null

# The Vale example with a small style in a temporary folder.
vale=""
for candidate in /opt/homebrew/bin/vale /usr/local/bin/vale; do [[ -x "$candidate" ]] && vale="$candidate" && break; done
if [[ -n "$vale" ]]; then
  cp "Sources/DiagramStudioCore/Resources/Scripts/Checkers/Examples/Vale.zsh" "$checkers/Vale.zsh"
  chmod +x "$checkers/Vale.zsh"
  mkdir -p "$work/vale/styles/Check"
  printf 'StylesPath = styles\nMinAlertLevel = suggestion\n\n[*.md]\nBasedOnStyles = Check\n' >"$work/vale/.vale.ini"
  printf 'extends: existence\nmessage: "Avoid %%s."\nlevel: error\nignorecase: true\ntokens:\n  - utilize\n' >"$work/vale/styles/Check/Words.yml"
  printf '# Vale\n\nWe utilize the tool.\n\n```text\nutilize\n```\n' >"$work/vale/doc.md"
  set_checker "$folder_name/Vale" true
  valedoc="$(client open "{\"path\": \"$work/vale/doc.md\"}" | field id)"
  expect "Vale|warning|utilize|Avoid utilize. (Check.Words)" "Vale found the wrong text" findings_of "$valedoc" Vale
  echo "The Vale example finds a word of a local style"
  client close "{\"window\": $valedoc, \"discard\": true}" >/dev/null
else
  echo "Vale is not installed; skipped the Vale example"
fi

[[ "$(client windows | field active)" == false ]] || fail "the app became active"
client close "{\"window\": $doc, \"discard\": true}" >/dev/null
echo "Screenshots are in $screenshots"
echo "All checker checks passed"
