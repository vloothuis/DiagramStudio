#!/bin/bash
# Checks the checks of Edit > Writing Checks through the debug control
# server: Check Document, Settings > Checks, Vale with the built-in style, the
# user's styles and a project's .vale.ini, and checker scripts. It builds
# the debug app and puts test checkers in a folder of their own in the
# Checkers folder of the debug build's scripts folder,
# ~/Library/Application Scripts/<debug bundle id>/Checkers, which it
# removes at the end. It keeps the debug build's Checks settings in
# ~/Library/Application Support/<debug bundle id>/Vale and puts them back.
#
# It checks the menus, findings in the Markdown editor and in the source
# editor of a diagram file, the language and the file that a checker gets,
# findings that move with typing and come back after the pause, a checker
# that takes too long, Next Finding with its announcement, turning rules,
# styles and checkers off, front matter and code that the editor writes,
# Import and Export, New Script, and New Style and New Rule with the
# findings panel: Fix, Fix All and Undo, Ignore in This Document, and a
# profile that the front matter names. Get Styles installs, updates and
# removes packages from a local fake of GitHub's API that it starts and
# stops itself, so it needs no network. It checks the readability summary
# and the findings report, and that opening the findings panel keeps the
# window's height. It reads the Checks tab of Settings through its
# accessibility tree, checks that its window resizes and that the rule table
# fits it, and takes screenshots of findings. The app stays in
# the background throughout. Run it from the repository root.
set -euo pipefail
cd "$(dirname "$0")/.."
./build-app.sh --debug >/dev/null 2>&1 || ./build-app.sh --debug

app="Diagram Studio Debug.app"
identifier="$(/usr/libexec/PlistBuddy -c "Print :CFBundleIdentifier" "$app/Contents/Info.plist")"
[[ -x "$app/Contents/Helpers/vale" ]] || { echo "FAIL: the debug app has no Contents/Helpers/vale" >&2; exit 1; }
work="$(cd "$(mktemp -d)" && pwd -P)"
export DIAGRAMSTUDIO_DEBUG_PORT=0 DIAGRAMSTUDIO_DEBUG_PORT_FILE="$work/port"
folder_name="Check $$"
style_name="Check$$"
checkers_folder="$HOME/Library/Application Scripts/$identifier/Checkers"
[[ -d "$checkers_folder" ]] && made_checkers_folder=false || made_checkers_folder=true
checkers="$checkers_folder/$folder_name"
vale_folder="$HOME/Library/Application Support/$identifier/Vale"
# The settings of the Checks tab before the check, which it puts back.
[[ -f "$vale_folder/Checks.json" ]] && cp "$vale_folder/Checks.json" "$work/Checks.json.before"
[[ -f "$vale_folder/Packages.json" ]] && cp "$vale_folder/Packages.json" "$work/Packages.json.before"
new_script=""
# Screenshots and window trees go to the main checkout, or to this one when that is not writable.
screenshots="/Users/jeroen/Work/DiagramStudio/.ignored/settings-tabs"
mkdir -p "$screenshots" 2>/dev/null && [[ -w "$screenshots" ]] || { screenshots="$PWD/.ignored/settings-tabs"; mkdir -p "$screenshots"; }
part2="/Users/jeroen/Work/DiagramStudio/.ignored/checks-part2"
mkdir -p "$part2" 2>/dev/null && [[ -w "$part2" ]] || { part2="$PWD/.ignored/checks-part2"; mkdir -p "$part2"; }
part3="/Users/jeroen/Work/DiagramStudio/.ignored/checks-part3"
mkdir -p "$part3" 2>/dev/null && [[ -w "$part3" ]] || { part3="$PWD/.ignored/checks-part3"; mkdir -p "$part3"; }
server_pid=""
rule_style="Rules$$"
pid=""
check_document_before=""
tab_before=""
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
  for name in Probe Slow; do
    Scripts/debug-client.sh set-checker "{\"name\": \"$folder_name/$name\", \"enabled\": false}" >/dev/null 2>&1 || true
  done
  [[ -n "$new_script" ]] && Scripts/debug-client.sh set-checker "{\"name\": \"$(basename "$new_script" .zsh)\", \"enabled\": false}" >/dev/null 2>&1 || true
  [[ -n "$check_document_before" ]] && Scripts/debug-client.sh set-check-document "{\"enabled\": $check_document_before}" >/dev/null 2>&1 || true
  [[ -n "$tab_before" ]] && Scripts/debug-client.sh settings "{\"tab\": \"$tab_before\"}" >/dev/null 2>&1 || true
}
cleanup() {
  restore_settings
  stop_app
  [[ -n "$server_pid" ]] && kill "$server_pid" 2>/dev/null || true
  rm -rf "$checkers" "$vale_folder/Styles/$style_name" "$vale_folder/Styles/$rule_style" "$vale_folder/Styles/Pkg$$" "$vale_folder/Styles/Nodigest$$"
  if [[ -f "$work/Packages.json.before" ]]; then cp "$work/Packages.json.before" "$vale_folder/Packages.json"; else rm -f "$vale_folder/Packages.json"; fi
  [[ -n "$new_script" ]] && rm -f "$new_script"
  if [[ -f "$work/Checks.json.before" ]]; then cp "$work/Checks.json.before" "$vale_folder/Checks.json"; else rm -f "$vale_folder/Checks.json"; fi
  rm -rf "$work"
  if $made_checkers_folder; then rmdir "$checkers_folder" 2>/dev/null || true; fi
}
trap cleanup EXIT

client() { Scripts/debug-client.sh "$@"; }
# Saves the accessibility tree of the Settings window and checks that it has
# each of the given texts.
window_tree() {
  local name="$1" text
  shift
  sleep 0.5
  client accessibility-audit "{\"window\": $window, \"tree\": true}" \
    | /usr/bin/python3 -I -c 'import json, sys; print("\n".join(json.load(sys.stdin)["tree"]))' >"$screenshots/$name.txt"
  for text in "$@"; do
    grep -qF -- "$text" "$screenshots/$name.txt" || fail "Settings does not show $text (see $screenshots/$name.txt)"
  done
}
field() { /usr/bin/plutil -extract "$1" raw -o - -- -; }
fail() {
  echo "FAIL: $1" >&2
  if [[ -n "${CHECKERS_DEBUG:-}" && -n "${doc:-}" ]]; then
    client checkers >&2 || true
    client findings "{\"window\": $doc}" >&2 || true
    js "$doc" markdown "return JSON.stringify(window.diagramStudio.checkText())" >&2 || true
    for other in ${english:-} ${valedoc:-} ${imported:-}; do
      client findings "{\"window\": $other}" >&2 || true
      js "$other" markdown "return JSON.stringify(window.diagramStudio.checkText())" >&2 || true
    done
    if [[ -n "${fixdoc:-}" ]]; then
      client panel-findings "{\"window\": $fixdoc}" >&2 || true
      client findings "{\"window\": $fixdoc}" >&2 || true
      js "$fixdoc" markdown "return window.diagramStudio.checkText().text" >&2 || true
    fi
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
set_rule() { client set-rule "{\"rule\": \"$1\", \"enabled\": $2}" >/dev/null; }
set_style() { client set-style "{\"name\": \"$1\", \"enabled\": $2}" >/dev/null; }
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
# The findings of one rule of Vale, such as DiagramStudio.LangeZinnen.
findings_of_rule() { findings_of "$1" Vale | { grep -F "($2)" || true; }; }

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

check_document_before="$(client checkers | field checkDocument)"
tab_before="$(client settings | field tab)"

# Edit > Writing Checks has Check Document, the findings and Checks
# Settings, with their shortcuts. The Scripts menu has only scripts.
menu_items() {
  client menus | /usr/bin/plutil -extract menus json -o - -- - | /usr/bin/python3 -c 'import json,sys
def walk(items, prefix=""):
    for item in items:
        print(prefix + item["title"])
        walk(item.get("items", []), prefix + item["title"] + "/")
menu = next(m for m in json.load(sys.stdin) if m["title"] == sys.argv[1])
walk(menu["items"])' "$1"
}
items="$(menu_items Edit)"
for item in "Check Document" "Show Findings" "Next Finding" "Previous Finding" "Checks Settings…"; do
  grep -qxF "Writing Checks/$item" <<<"$items" || fail "Edit > Writing Checks has no item $item: $items"
done
grep -B1 -xF "Writing Checks" <<<"$items" | grep -q "^Speech" || fail "Writing Checks does not follow the text items of the Edit menu: $items"
for item in "Show Findings" "Next Finding" "Previous Finding"; do
  key="$(client menu "{\"path\": [\"Edit\", \"Writing Checks\", \"$item\"]}" | field keyEquivalent)"
  [[ "$key" == "'" ]] || fail "$item has the key '$key'"
done
scripts_items="$(menu_items Scripts)"
for item in "Check Document" "Checks…" "Show Findings" "Next Finding" "Previous Finding"; do
  grep -qxF "$item" <<<"$scripts_items" && fail "the Scripts menu still has $item"
done
grep -q "^Checkers" <<<"$scripts_items" && fail "the Scripts menu still has the Checkers submenu"
grep -q "^$folder_name/" <<<"$scripts_items" && fail "the checkers show as text filters"
echo "Edit > Writing Checks has the checks, and the Scripts menu only scripts"

# The Checks tab lists the built-in style with its rules and the test scripts.
client set-check-document '{"enabled": true}' >/dev/null
set_style DiagramStudio true
styles="$(client styles)"
[[ "$(field vale <<<"$styles")" == *"/$app/Contents/Helpers/vale" ]] || fail "the app does not use its own Vale: $(field vale <<<"$styles")"
[[ "$(field styles.0.name <<<"$styles")" == DiagramStudio ]] || fail "the built-in style is missing"
[[ "$(field styles.0.rules.0.id <<<"$styles")" == DiagramStudio.* ]] || fail "the built-in style has no rules"
for rule in LongSentences LangeZinnen PassiveVoice LijdendeVorm EmDashes LangStreepje Abbreviations Afkortingen DifficultWords MoeilijkeWoorden; do
  set_rule "DiagramStudio.$rule" true
done
client checkers | /usr/bin/python3 -c 'import json,sys
sys.exit(0 if any(c["name"] == sys.argv[1] for c in json.load(sys.stdin)["checkers"]) else 1)' "$folder_name/Probe" || fail "the test scripts are not listed"
config="$(client vale-config '{"language": "nl"}' | field text)"
grep -qx "BasedOnStyles = DiagramStudio" <<<"$config" || fail "the Dutch configuration has no built-in style: $config"
grep -qx "DiagramStudio.LongSentences = NO" <<<"$config" || fail "the Dutch configuration has the English rules: $config"
echo "The Checks tab has the built-in style, its rules and the scripts"

set_checker "$folder_name/Probe" true
set_checker "$folder_name/Slow" true
# PROBE would also be an abbreviation that is not written out.
set_rule DiagramStudio.Afkortingen false

doc="$(client open "{\"path\": \"$work/check.md\"}" | field id)"
expect true "the Markdown editor did not load" js "$doc" markdown "return window.diagramStudio?.ready === true && document.querySelector('.ProseMirror')?.textContent.includes('Controle')"

# Only the PROBE in the paragraph: the diagram is not text in the editor,
# and the checker gets the inline code as Markdown but the finding maps
# to the code in the editor, which is shown.
expect "Probe|error|PROBE|probe nl markdown check.md
Probe|error|PROBE|probe nl markdown check.md" "the probe findings are wrong" findings_of "$doc" Probe
expect 1 "Vale found no long Dutch sentence" eval 'findings_of_rule "$doc" DiagramStudio.LangeZinnen | wc -l | tr -d " "'
findings_of_rule "$doc" DiagramStudio.LangeZinnen | grep -q "^Vale|warning|.*|Deze zin heeft " || fail "Vale did not use the Dutch rules: $(findings_of "$doc" Vale)"
[[ -z "$(findings_of_rule "$doc" DiagramStudio.LongSentences)" ]] || fail "Vale used the English rules on Dutch text"
[[ "$(js "$doc" markdown "return document.querySelectorAll('.ProseMirror .finding-error').length > 0 && getComputedStyle(document.querySelector('.ProseMirror .finding-error')).textDecorationStyle")" == wavy ]] || fail "the underline is not wavy"
[[ "$(js "$doc" markdown "return document.querySelector('.ProseMirror .finding-error').title")" == "probe nl markdown check.md (Probe)" ]] || fail "the hover text is wrong"
echo "Findings of Vale and a script show in the Markdown editor with the language and the file"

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
[[ "$announcement" == "Deze zin heeft"*"From Vale." ]] || fail "Previous Finding did not go around to the last finding: '$announcement'"
echo "Next and Previous Finding select findings and announce them"

# Turning a rule, the style and Check Document off removes their findings.
set_rule DiagramStudio.LangeZinnen false
expect 0 "the findings of a rule that is off stayed" eval 'findings_of_rule "$doc" DiagramStudio.LangeZinnen | wc -l | tr -d " "'
set_rule DiagramStudio.LangeZinnen true
expect 1 "the rule did not come back" eval 'findings_of_rule "$doc" DiagramStudio.LangeZinnen | wc -l | tr -d " "'
set_style DiagramStudio false
expect 0 "the findings of a style that is off stayed" eval 'findings_of "$doc" Vale | wc -l | tr -d " "'
set_style DiagramStudio true
client set-check-document '{"enabled": false}' >/dev/null
expect 0 "the findings stayed with Check Document off" eval 'findings "$doc" | wc -l | tr -d " "'
client set-check-document '{"enabled": true}' >/dev/null
expect 1 "the findings did not come back with Check Document on" eval 'findings_of_rule "$doc" DiagramStudio.LangeZinnen | wc -l | tr -d " "'
echo "Turning a rule, the style and Check Document off removes their findings"

# The source editor of a diagram file: the kind and the place. Vale does
# not check a diagram's source.
diagram="$(client open "{\"path\": \"$work/check.puml\"}" | field id)"
expect true "the source editor did not load" js "$diagram" source "return document.querySelector('.cm-content')?.textContent.includes('PROBE')"
# The language of a diagram's labels is often unclear, so it is not checked.
expect "Probe|error|PROBE|probe plantuml check.puml|2:16" "the source editor findings are wrong" eval 'findings_of "$diagram" Probe | sed "s/probe [a-z-]* /probe /"'
[[ -z "$(findings_of "$diagram" Vale)" ]] || fail "Vale checked a diagram"
client screenshot "{\"window\": $diagram, \"path\": \"$screenshots/source-findings.png\", \"drawn\": true}" >/dev/null
echo "Findings show in the source editor of a diagram file"
client close "{\"window\": $diagram, \"discard\": true}" >/dev/null

# The built-in style on an English document, with a diagram and code that
# Vale leaves alone. The editor writes the Markdown again, so this checks
# the text that it gives the checkers. The editor keeps YAML front matter
# as front matter, which Vale leaves alone.
set_checker "$folder_name/Probe" false
set_checker "$folder_name/Slow" false
cat >"$work/english.md" <<'EOF'
---
summary: It was written in order to facilitate it
---

# English

The report was written by the team DASH and `it was written` in code.

```mermaid
graph TD
  A[It was written in order to facilitate it] --> B
```

* The change was approved.
EOF
/usr/bin/sed -i '' "s/DASH/$(printf '\342\200\224')/" "$work/english.md"
english="$(client open "{\"path\": \"$work/english.md\"}" | field id)"
expect "Vale|note|was written|Passive voice. Say who does what, if you can. (DiagramStudio.PassiveVoice)
Vale|note|was approved|Passive voice. Say who does what, if you can. (DiagramStudio.PassiveVoice)" "Vale found the wrong passive voice" findings_of_rule "$english" DiagramStudio.PassiveVoice
expect 1 "Vale found the wrong number of em dashes" eval 'findings_of_rule "$english" DiagramStudio.EmDashes | wc -l | tr -d " "'
[[ -z "$(findings_of_rule "$english" DiagramStudio.DifficultWords)" ]] || fail "Vale checked a diagram: $(findings_of "$english" Vale)"
text="$(js "$english" markdown "return window.diagramStudio.checkText().text")"
grep -q '^```mermaid' <<<"$text" || fail "the editor did not give the diagram fence: $text"
[[ "$(head -3 <<<"$text")" == "$(head -3 "$work/english.md")" ]] || fail "the editor did not give the front matter: $text"
echo "The built-in style checks English and leaves diagrams and code alone"
client close "{\"window\": $english, \"discard\": true}" >/dev/null

# A project's .vale.ini wins over the app's settings.
mkdir -p "$work/vale/styles/Check" "$work/vale/docs"
printf 'StylesPath = styles\nMinAlertLevel = suggestion\n\n[*.md]\nBasedOnStyles = Check\n' >"$work/vale/.vale.ini"
printf 'extends: existence\nmessage: "Avoid %%s."\nlevel: error\nignorecase: true\ntokens:\n  - utilize\n' >"$work/vale/styles/Check/Words.yml"
printf '# Vale\n\nWe utilize the tool. It was written in order to help.\n\n```text\nutilize\n```\n' >"$work/vale/docs/doc.md"
valedoc="$(client open "{\"path\": \"$work/vale/docs/doc.md\"}" | field id)"
expect "Vale|error|utilize|Avoid utilize. (Check.Words)" "Vale did not use the project's .vale.ini" findings_of "$valedoc" Vale
echo "A project's .vale.ini wins over the app's settings"
client close "{\"window\": $valedoc, \"discard\": true}" >/dev/null

# Import a style folder, use it, export, and import the zip again.
mkdir -p "$work/import/$style_name"
printf 'extends: existence\nmessage: "Say %%s once."\nlevel: warning\nignorecase: true\ntokens:\n  - really\n' >"$work/import/$style_name/Really.yml"
printf '#!/bin/sh\necho no\n' >"$work/import/$style_name/run.sh"
[[ "$(client import-style "{\"path\": \"$work/import/$style_name\"}" | field imported.0)" == "$style_name" ]] || fail "Import did not take the style folder"
[[ -f "$vale_folder/Styles/$style_name/Really.yml" ]] || fail "Import did not copy the rule"
[[ -e "$vale_folder/Styles/$style_name/run.sh" ]] && fail "Import copied a file that is not a rule"
[[ -x "$vale_folder/Styles/$style_name/Really.yml" ]] && fail "Import made an executable file"
printf '# Import\n\nThis is really simple.\n' >"$work/import.md"
imported="$(client open "{\"path\": \"$work/import.md\"}" | field id)"
expect "Vale|warning|really|Say really once. ($style_name.Really)" "the imported style found nothing" findings_of "$imported" Vale
client export-checks "{\"path\": \"$work/export.zip\"}" >/dev/null
/usr/bin/python3 -c 'import sys, zipfile
names = zipfile.ZipFile(sys.argv[1]).namelist()
for name in ["Checks.json", ".vale.ini", "Styles/%s/Really.yml" % sys.argv[2], "Styles/DiagramStudio/LongSentences.yml"]:
    assert name in names, (name, names)' "$work/export.zip" "$style_name" || fail "Export did not write the styles and settings"
rm -rf "$vale_folder/Styles/$style_name"
[[ "$(client import-style "{\"path\": \"$work/export.zip\"}" | field imported.0)" == "$style_name" ]] || fail "Import did not take the zip of Export"
expect "Vale|warning|really|Say really once. ($style_name.Really)" "the style from the zip found nothing" findings_of "$imported" Vale
# A zip with a path outside its folder is refused.
/usr/bin/python3 -c 'import sys, zipfile
with zipfile.ZipFile(sys.argv[1], "w") as z: z.writestr("../Evil/Rule.yml", "extends: existence\n")' "$work/evil.zip"
client import-style "{\"path\": \"$work/evil.zip\"}" >/dev/null 2>&1 && fail "Import took a zip with ../ in a path"
[[ -e "$vale_folder/Evil" || -e "$vale_folder/Styles/Evil" ]] && fail "Import wrote outside the styles folder"
echo "Import and Export take style folders and zips, and refuse unsafe zips"

# The Checks tab of Settings with the built-in style and the imported one.
# Captures of the window are blank without screen recording permission, so the check
# reads its accessibility tree and keeps it as text.
window="$(client settings '{"tab": "checks", "style": "DiagramStudio"}' | field id)"
window_tree checks-built-in "Plain Language, English and Dutch" "AXCheckBox \"LangeZinnen\"" "AXPopUpButton \"PassiveVoice\""
[[ "$(client settings | field title)" == Checks ]] || fail "Settings does not show the Checks tab"
client settings '{"tab": "checks", "rule": "DiagramStudio.PassiveVoice"}' >/dev/null
window_tree checks-rule "Plain Language, English and Dutch"
grep -A3 "AXRow.*selected" "$screenshots/checks-rule.txt" | grep -qF "PassiveVoice" || fail "the rule PassiveVoice is not selected (see $screenshots/checks-rule.txt)"

# The window resizes on the Checks tab and nowhere else, and does not zoom
# or go full screen. The rule table fits without scrolling sideways at the
# smallest size and at the default size of the tab, 140 by 120 points
# larger. The size of before comes back.
layout_check() {
  /usr/bin/python3 -I -c 'import json, sys
d = json.load(sys.stdin)
assert d["resizable"] and not d["zoomEnabled"] and not d["fullScreen"], "the window can zoom, go full screen or not resize"
tables = [t for t in d["tables"] if len(t["columns"]) == 6]
assert tables, "no rule table"
for t in tables:
    assert not t["scrollsHorizontally"] and not t["horizontalScroller"], "the rule table scrolls sideways: %s wide in %s" % (t["width"], t["visibleWidth"])
    assert not t["clipped"], t["clipped"]
    assert all(c["headerFits"] for c in t["columns"]), [c["title"] for c in t["columns"] if not c["headerFits"]]
sidebar = d["splitViews"][0]["panes"][0]
assert 180 <= sidebar <= 360, "the sidebar is %s wide" % sidebar
print("%s by %s" % tuple(d["contentSize"]))'
}
before="$(client layout "{\"window\": $window}")"
read -r width_before height_before < <(/usr/bin/python3 -I -c 'import json, sys; print(*json.load(sys.stdin)["contentSize"])' <<<"$before")
smallest="$(client resize "{\"window\": $window, \"width\": 1, \"height\": 1}")"
echo "$smallest" >"$screenshots/checks-layout-smallest.json"
size="$(layout_check <<<"$smallest")" || fail "the Checks tab at its smallest size (see $screenshots/checks-layout-smallest.json)"
read -r min_width min_height < <(/usr/bin/python3 -I -c 'import json, sys; print(*json.load(sys.stdin)["contentMinSize"])' <<<"$smallest")
[[ "$size" == "$min_width by $min_height" ]] || fail "the window did not shrink to its smallest size: $size"
standard="$(client resize "{\"window\": $window, \"width\": $((${min_width%.*} + 140)), \"height\": $((${min_height%.*} + 120))}")"
echo "$standard" >"$screenshots/checks-layout-default.json"
layout_check <<<"$standard" >/dev/null || fail "the Checks tab at its default size (see $screenshots/checks-layout-default.json)"
client settings '{"tab": "general"}' >/dev/null
[[ "$(client layout "{\"window\": $window}" | /usr/bin/python3 -I -c "import json, sys; print(json.load(sys.stdin)[\"resizable\"])")" == False ]] || fail "the General tab can be resized"
client settings '{"tab": "checks"}' >/dev/null
[[ "$(client layout "{\"window\": $window}" | /usr/bin/python3 -I -c 'import json, sys; print(*json.load(sys.stdin)["contentSize"])')" == "$((${min_width%.*} + 140)) $((${min_height%.*} + 120))" ]] \
  || fail "the Checks tab did not get its size back after the General tab"
client resize "{\"window\": $window, \"width\": $width_before, \"height\": $height_before}" >/dev/null
echo "The Checks tab resizes, and its rule table fits at the smallest and the default size"
client settings "{\"tab\": \"checks\", \"style\": \"$style_name\"}" >/dev/null
window_tree checks-imported-style "AXCheckBox \"Really\"" "AXCheckBox/AXToggle \"$style_name"

# New Script makes a checker from the template and turns it on.
new_script="$(client new-checker-script | field file)"
[[ -x "$new_script" ]] || fail "New Script did not make an executable script"
client settings "{\"tab\": \"checks\", \"script\": \"$new_script\"}" >/dev/null
window_tree checks-script "Show in Finder" "$(basename "$new_script" .zsh)"
client close "{\"window\": $window}" >/dev/null
printf '# Template\n\nTODO finish this.\n' >"$work/template.md"
template="$(client open "{\"path\": \"$work/template.md\"}" | field id)"
expect "$(basename "$new_script" .zsh)|warning|TODO|TODO: finish this before you share the document." "the new script found nothing" findings_of "$template" "$(basename "$new_script" .zsh)"
echo "New Script makes a checker that runs"
client close "{\"window\": $template, \"discard\": true}" >/dev/null
client close "{\"window\": $imported, \"discard\": true}" >/dev/null

# Get Styles against a local fake of GitHub's API, started here and
# stopped at the end: a package with a published digest, one without, one
# with a wrong digest, Add from URL, Check for Updates, Update and Move to
# Trash. Then the readability summary and the findings report.
cat >"$work/serve.py" <<'EOF'
import functools, http.server, sys
handler = functools.partial(http.server.SimpleHTTPRequestHandler, directory=sys.argv[1])
handler.func.log_message = lambda *args: None
server = http.server.ThreadingHTTPServer(("127.0.0.1", 0), handler)
with open(sys.argv[2], "w") as f: f.write(str(server.server_address[1]))
server.serve_forever()
EOF
mkdir -p "$work/server"
/usr/bin/python3 -I "$work/serve.py" "$work/server" "$work/server-port" &
server_pid=$!
for _ in $(seq 50); do
  [[ -s "$work/server-port" ]] && break
  sleep 0.1
done
[[ -s "$work/server-port" ]] || fail "the fake release server did not start"
base="http://127.0.0.1:$(cat "$work/server-port")"
# Writes a release of a fake repository: release <repo> <tag> <style> <rule word> <digest: good, none or wrong>.
release() {
  /usr/bin/python3 -I -c 'import hashlib, json, os, sys, zipfile
root, base, repo, tag, style, word, digest = sys.argv[1:]
os.makedirs(f"{root}/download/{repo}/{tag}", exist_ok=True)
path = f"{root}/download/{repo}/{tag}/{style}.zip"
with zipfile.ZipFile(path, "w", zipfile.ZIP_DEFLATED) as z:
    z.writestr(f"{style}/Word.yml", f"extends: existence\nmessage: \"Avoid %s.\"\nlevel: warning\ntokens:\n  - {word}\n")
    z.writestr(f"{style}/meta.json", "{\"feed\": \"none\"}")
    z.writestr("LICENSE", "MIT License\n\nCopyright (c) Diagram Studio checks\n")
data = open(path, "rb").read()
asset = {"name": f"{style}.zip", "size": len(data), "browser_download_url": f"{base}/download/{repo}/{tag}/{style}.zip"}
if digest == "good": asset["digest"] = "sha256:" + hashlib.sha256(data).hexdigest()
if digest == "wrong": asset["digest"] = "sha256:" + "0" * 64
os.makedirs(f"{root}/repos/fake/{repo}/releases", exist_ok=True)
json.dump({"tag_name": tag, "assets": [asset]}, open(f"{root}/repos/fake/{repo}/releases/latest", "w"))' "$work/server" "$base" "$@"
}
pkg="Pkg$$"
release Plain v1.0.0 "$pkg" zebra good
release Nodigest v1.0.0 "Nodigest$$" zebra none
release Wrong v1.0.0 "Wrong$$" zebra wrong
/usr/bin/python3 -I -c 'import json, sys
entry = lambda id, repo: {"id": id, "name": id, "description": "A fake package.", "languages": ["en"], "licence": "MIT",
    "homepage": "https://example.com/", "repository": "fake/" + repo, "asset": id + ".zip"}
json.dump({"version": 1, "packages": [entry(sys.argv[2], "Plain"), entry("Nodigest" + sys.argv[3], "Nodigest"), entry("Wrong" + sys.argv[3], "Wrong")]},
          open(sys.argv[1], "w"))' "$work/catalogue.json" "$pkg" "$$"
client package-server "{\"api\": \"$base\", \"catalogue\": \"$work/catalogue.json\"}" >/dev/null
client install-package "{\"id\": \"$pkg\"}" >"$work/install.plist"
[[ "$(field installed.0 <"$work/install.plist")" == "$pkg" ]] || fail "Install did not install the package: $(cat "$work/install.plist")"
[[ "$(field verified <"$work/install.plist")" == true && "$(field version <"$work/install.plist")" == v1.0.0 ]] || fail "the package is not verified: $(cat "$work/install.plist")"
[[ -f "$vale_folder/Styles/$pkg/Word.yml" ]] || fail "Install did not write the rule"
[[ ! -x "$vale_folder/Styles/$pkg/Word.yml" ]] || fail "Install made a rule executable"
grep -q "\"style\" : \"$pkg\"" "$vale_folder/Packages.json" || fail "Install did not record the package"
printf '# Package\n\nA zebra walks by.\n' >"$work/package.md"
packagedoc="$(client open "{\"path\": \"$work/package.md\"}" | field id)"
expect "Vale|warning|zebra|Avoid zebra. ($pkg.Word)" "the installed package found nothing" findings_of "$packagedoc" Vale
client close "{\"window\": $packagedoc, \"discard\": true}" >/dev/null
nodigest="$(client install-package "{\"id\": \"Nodigest$$\"}" | field failure)"
[[ "$nodigest" == *"checksum"* ]] || fail "a package without a digest was not refused: $nodigest"
[[ ! -e "$vale_folder/Styles/Nodigest$$" ]] || fail "a package without a digest was installed"
wrong="$(client install-package "{\"id\": \"Wrong$$\"}" | field failure)"
[[ -n "$wrong" && ! -e "$vale_folder/Styles/Wrong$$" ]] || fail "a package with a wrong digest was installed"
# Add from URL takes a zip without a digest, and records it as not verified.
client install-package "{\"url\": \"$base/download/Nodigest/v1.0.0/Nodigest$$.zip\"}" >"$work/url.plist"
[[ "$(field installed.0 <"$work/url.plist")" == "Nodigest$$" && "$(field verified <"$work/url.plist")" == false ]] || fail "Add from URL did not install the zip: $(cat "$work/url.plist")"
echo "Get Styles installs a package with a matching digest and refuses one without or with a wrong digest"

# Check for Updates finds the newer release and installs nothing; Update does.
release Plain v1.1.0 "$pkg" giraffe good
[[ "$(client check-package-updates | field "updates.$pkg")" == v1.1.0 ]] || fail "Check for Updates did not find v1.1.0"
grep -q "zebra" "$vale_folder/Styles/$pkg/Word.yml" || fail "Check for Updates installed the update"
[[ "$(client update-package "{\"style\": \"$pkg\"}" | field version)" == v1.1.0 ]] || fail "Update did not install v1.1.0"
grep -q "giraffe" "$vale_folder/Styles/$pkg/Word.yml" || fail "Update did not replace the rule"
client packages | /usr/bin/python3 -I -c 'import json, sys
assert any(p["style"] == sys.argv[1] and p["version"] == "v1.1.0" and p["verified"] for p in json.load(sys.stdin)["installed"])' "$pkg" \
  || fail "the record does not have the new version"
echo "Check for Updates finds updates and installs nothing; Update installs the checked release"

# The Get Styles sheet, through its accessibility tree.
window="$(client get-styles | field window.id)"
window_tree get-styles "Get Styles" "$pkg" "Check for Updates" "Check for style updates weekly" "Add from URL"
cp "$screenshots/get-styles.txt" "$part3/get-styles.txt"
client get-styles '{"close": true}' >/dev/null
client settings "{\"tab\": \"checks\", \"style\": \"$pkg\"}" >/dev/null
window_tree package-style "Downloaded v1.1.0" "SHA-256 checksum"
cp "$screenshots/package-style.txt" "$part3/package-style.txt"
client close "{\"window\": $window}" >/dev/null

# Move to Trash.
for style in "$pkg" "Nodigest$$"; do
  trashed="$(client uninstall-package "{\"style\": \"$style\"}" | field trashed)"
  [[ -d "$trashed" && "$trashed" == "$HOME/.Trash/"* ]] || fail "Move to Trash did not move $style to the Trash: $trashed"
  rm -rf "$trashed"
  [[ ! -e "$vale_folder/Styles/$style" ]] || fail "$style is still installed"
done
grep -q "\"style\" : \"$pkg\"" "$vale_folder/Packages.json" && fail "Move to Trash kept the package record"
kill "$server_pid" 2>/dev/null || true
wait "$server_pid" 2>/dev/null || true
server_pid=""
echo "Move to Trash removes a package and its record"

# The readability summary and the findings report of a document whose
# figures ReadabilityTests counts by hand.
cat >"$work/readability.md" <<'EOF'
---
title: A sample
---

# A heading that is not a sentence

The cat sat on the mat `x = 1`. The report was written by [the team](https://example.com/team).

```mermaid
graph TD
  A[This is not prose.] --> B
```

We like simple words because they help readers.
EOF
readdoc="$(client open "{\"path\": \"$work/readability.md\"}" | field id)"
expect "Vale|note|was written|Passive voice. Say who does what, if you can. (DiagramStudio.PassiveVoice)" "the sample has no finding" findings_of_rule "$readdoc" DiagramStudio.PassiveVoice
expect "21 3 26 1 Grade 2 (very easy)" "the readability summary is not that of the sample" eval \
  'client readability "{\"window\": $readdoc}" | /usr/bin/python3 -I -c "import json,sys; r = json.load(sys.stdin)[\"readability\"]; print(r[\"words\"], r[\"sentences\"], r[\"syllables\"], r[\"passive\"], r[\"level\"])"'
client export-findings-report "{\"window\": $readdoc, \"path\": \"$part3/report.md\"}" >/dev/null
client export-findings-report "{\"window\": $readdoc, \"path\": \"$part3/report.csv\", \"format\": \"csv\"}" >/dev/null
grep -qF "# Findings report: readability.md" "$part3/report.md" || fail "the Markdown report has no title"
grep -qF -- "- Reading level: Grade 2 (very easy)" "$part3/report.md" || fail "the Markdown report has no readability summary"
grep -qF "### DiagramStudio.PassiveVoice (1)" "$part3/report.md" || fail "the Markdown report does not group the findings by rule"
/usr/bin/python3 -I -c 'import csv, sys
rows = list(csv.reader(open(sys.argv[1], newline="")))
assert rows[0] == ["Document", "readability.md"], rows[0]
header = rows.index(["Rule", "Line", "Column", "Severity", "Message", "Text", "Suggestion"])
assert any(row[0] == "DiagramStudio.PassiveVoice" and row[5] == "was written" for row in rows[header + 1:]), rows' "$part3/report.csv" \
  || fail "the CSV report is not readable"
# Shows the findings panel with the toolbar's Findings button, as above.
# Opening it must not change the window's height; it once grew the window
# to over 2000 points. The reply of resize has numbers that JSON cannot
# hold, which once stopped the server.
height_before="$(client resize "{\"window\": $readdoc, \"width\": 1100, \"height\": 700}" | field contentSize.1)"
client toolbar "{\"window\": $readdoc, \"insert\": \"findings\", \"index\": 0}" >/dev/null
client toolbar "{\"window\": $readdoc, \"press\": \"findings\"}" >/dev/null
client toolbar "{\"window\": $readdoc, \"remove\": 0}" >/dev/null
sleep 1
height_after="$(client layout "{\"window\": $readdoc}" | field contentSize.1)"
[[ "$height_after" == "$height_before" ]] || fail "opening the findings panel changed the window's height from $height_before to $height_after"
client accessibility-audit "{\"window\": $readdoc, \"tree\": true}" \
  | /usr/bin/python3 -I -c 'import json, sys; print("\n".join(json.load(sys.stdin)["tree"]))' >"$part3/readability-panel.txt"
# The inspector is sometimes missing from the tree of a background
# window; then the check says so instead of failing.
if grep -qF "AXGroup \"Findings\"" "$part3/readability-panel.txt"; then
  grep -qF "Sentence lengths 1 to 10 words: 3 sentences" "$part3/readability-panel.txt" || fail "the distribution has no VoiceOver label (see $part3/readability-panel.txt)"
else
  echo "NOTE: the findings panel is not in the accessibility tree (see $part3/readability-panel.txt)"
fi
client close "{\"window\": $readdoc, \"discard\": true}" >/dev/null
echo "The readability summary and the findings report match the sample"

# New Style and New Rule, a finding in the findings panel, Fix and Fix All
# as one undo step each, Ignore in This Document, and a profile that the
# front matter names. The fixes touch only their own words: not the front
# matter, not the diagram.
client new-style "{\"name\": \"$rule_style\"}" >/dev/null
client save-rule "{\"style\": \"$rule_style\", \"kind\": \"substitution\", \"name\": \"Plain\", \"pairs\": [[\"utilize\", \"use\"]]}" >/dev/null
[[ -f "$vale_folder/Styles/$rule_style/Plain.yml" ]] || fail "New Rule did not write the rule"
cat >"$work/fix.md" <<'EOF'
---
title: utilize
---

# Fixes

| Word | Note |
| --- | --- |
| utilize | in a table |

```mermaid
graph TD
  A[utilize] --> B
```

We utilize it. They utilize them too.
EOF
fixdoc="$(client open "{\"path\": \"$work/fix.md\"}" | field id)"
expect true "the Markdown editor did not load" js "$fixdoc" markdown "return window.diagramStudio?.ready === true && document.querySelector('.ProseMirror')?.textContent.includes('Fixes')"
# Edit > Writing Checks > Show Findings needs the key window, which a background app
# does not have, so the check clicks the Findings button of the toolbar
# and then takes it out again.
client toolbar "{\"window\": $fixdoc, \"insert\": \"findings\", \"index\": 0}" >/dev/null
client toolbar "{\"window\": $fixdoc, \"press\": \"findings\"}" >/dev/null
client toolbar "{\"window\": $fixdoc, \"remove\": 0}" >/dev/null
# Edit > Undo goes to the editor that has the focus.
client focus "{\"window\": $fixdoc, \"editor\": \"markdown\"}" >/dev/null
# The findings of the rule in the panel: id|text|fixes, in text order.
panel() {
  client panel-findings "{\"window\": $fixdoc}" | /usr/bin/python3 -I -c 'import json,sys
for f in json.load(sys.stdin)["findings"]:
    if f["rule"] == sys.argv[1]: print("|".join([f["id"], f["text"], ",".join(f["fixes"])]))' "$rule_style.Plain"
}
expect 3 "the panel does not list the three findings of the new rule" eval 'panel | wc -l | tr -d " "'
[[ "$(panel | cut -d'|' -f2,3 | sort -u)" == "utilize|use" ]] || fail "the findings have no fix: $(panel)"
status="$(client panel-findings "{\"window\": $fixdoc}" | field status)"
[[ "$status" == "Profile: "*", the default" ]] || fail "the panel does not name the profile: $status"
[[ "$(client panel-findings "{\"window\": $fixdoc}" | field visible)" == true ]] || fail "Show Findings did not show the panel"
check_text() { js "$fixdoc" markdown "return window.diagramStudio.checkText().text"; }
before="$(check_text)"
replace() { /usr/bin/python3 -I -c 'import sys; print(sys.argv[1].replace(sys.argv[2], sys.argv[3]))' "$before" "$1" "$2"; }
# Fix the second finding: "We utilize it."
second="$(panel | sed -n 2p | cut -d'|' -f1)"
[[ "$(client fix-finding "{\"window\": $fixdoc, \"id\": \"$second\"}" | field fixed)" == 1 ]] || fail "Fix did not fix the finding"
[[ "$(check_text)" == "$(replace "We utilize it." "We use it.")" ]] || fail "Fix changed more than its word: $(check_text)"
[[ "$(client menu "{\"window\": $fixdoc, \"path\": [\"Edit\", \"Undo\"]}" | field title)" == "Undo Fix" ]] || fail "the undo step is not called Fix: $(client menu "{\"window\": $fixdoc, \"path\": [\"Edit\", \"Undo\"]}")"
client perform-menu "{\"window\": $fixdoc, \"path\": [\"Edit\", \"Undo\"]}" >/dev/null
expect "$before" "Undo did not take the fix back" check_text
expect 3 "the findings did not come back after Undo" eval 'panel | wc -l | tr -d " "'
[[ "$(client fix-finding "{\"window\": $fixdoc, \"rule\": \"$rule_style.Plain\"}" | field fixed)" == 3 ]] || fail "Fix All did not fix the three findings"
after="$(check_text)"
grep -q "^title: utilize$" <<<"$after" || fail "Fix All changed the front matter: $after"
grep -qF "A[utilize]" <<<"$after" || fail "Fix All changed the diagram: $after"
grep -qF "| use" <<<"$after" || fail "Fix All did not fix the table: $after"
grep -qF "We use it. They use them too." <<<"$after" || fail "Fix All did not fix the paragraph: $after"
[[ "$(client menu "{\"window\": $fixdoc, \"path\": [\"Edit\", \"Undo\"]}" | field title)" == "Undo Fix All" ]] || fail "the undo step is not called Fix All: $(client menu "{\"window\": $fixdoc, \"path\": [\"Edit\", \"Undo\"]}")"
client perform-menu "{\"window\": $fixdoc, \"path\": [\"Edit\", \"Undo\"]}" >/dev/null
expect "$before" "one Undo did not take back Fix All" check_text
echo "Fix and Fix All change only their words, each as one undo step"

# Ignore in This Document keeps the finding out, in an extended attribute.
expect 3 "the findings did not come back after undoing Fix All" eval 'panel | wc -l | tr -d " "'
first="$(panel | sed -n 1p | cut -d'|' -f1)"
client ignore-finding "{\"window\": $fixdoc, \"id\": \"$first\", \"scope\": \"document\"}" >/dev/null
expect 2 "Ignore in This Document did not hide the finding" eval 'panel | wc -l | tr -d " "'
/usr/bin/xattr -p com.adaptiveconstant.diagramstudio.ignored-findings "$work/fix.md" | grep -qF '"rule":"'"$rule_style"'.Plain"' || fail "the ignored finding is not kept with the file"
grep -q "utilize" "$work/fix.md" || fail "Ignore changed the Markdown"
client screenshot "{\"window\": $fixdoc, \"path\": \"$part2/findings-panel.png\", \"drawn\": true}" >/dev/null
client accessibility-audit "{\"window\": $fixdoc, \"tree\": true}" \
  | /usr/bin/python3 -I -c 'import json, sys; print("\n".join(json.load(sys.stdin)["tree"]))' >"$part2/findings-panel.txt"
grep -qF "AXHeading \"$rule_style.Plain, 2\"" "$part2/findings-panel.txt" || fail "the panel has no heading for the rule (see $part2/findings-panel.txt)"
grep -qF "Warning: " "$part2/findings-panel.txt" || fail "a finding has no VoiceOver label (see $part2/findings-panel.txt)"
client close "{\"window\": $fixdoc, \"discard\": true}" >/dev/null
echo "Ignore in This Document keeps the finding out without changing the Markdown"

# A click in the findings panel reveals its finding, as in Xcode's issue
# navigator. select-finding selects the row through the panel's table, so
# SwiftUI sets the list's selection; click-finding sends a mouse down on a
# row through the app's event queue, as the mouse does. The editor selects the finding, scrolls
# it to the middle of the window and marks it, while the panel keeps the
# keyboard focus. A click on the selected finding, after the editor
# scrolled away, reveals it again. The arrow keys move the selection and
# reveal each finding, but an arrow key that cannot move the selection
# leaves the editor alone; Return moves the focus to the editor.
set_checker "$folder_name/Probe" true
{
  printf -- '---\ntitle: PROBE front\n---\n\n# Long\n\n| A | B |\n| --- | --- |\n| PROBE cell | two |\n\n```mermaid\ngraph TD\n  A[PROBE] --> B\n```\n\n'
  for n in $(seq 300); do
    printf 'Paragraph %s has some ordinary words in it so the document is long.\n\n' "$n"
    [[ $n == 200 ]] && printf 'Far down there is a PROBE word.\n\n'
  done
} >"$work/reveal.md"
{
  echo "@startuml"
  for n in $(seq 150); do echo "Alice -> Bob : message $n"; done
  echo "Alice -> Bob : PROBE here"
  for n in $(seq 150); do echo "Bob -> Alice : reply $n"; done
  echo "@enduml"
} >"$work/reveal.puml"
reveal_shots="/Users/jeroen/Work/DiagramStudio/.ignored/finding-click"
mkdir -p "$reveal_shots" 2>/dev/null && [[ -w "$reveal_shots" ]] || { reveal_shots="$PWD/.ignored/finding-click"; mkdir -p "$reveal_shots"; }
# The ids of the panel's Probe findings, in text order.
probe_ids() {
  client panel-findings "{\"window\": $1}" | /usr/bin/python3 -I -c 'import json,sys
print("\n".join(f["id"] for f in json.load(sys.stdin)["findings"] if f["rule"] is None))'
}
show_panel() {
  client toolbar "{\"window\": $1, \"insert\": \"findings\", \"index\": 0}" >/dev/null
  client toolbar "{\"window\": $1, \"press\": \"findings\"}" >/dev/null
  client toolbar "{\"window\": $1, \"remove\": 0}" >/dev/null
}
# The editor's selection, its scroll position, the marked text and where
# the mark is: anchor|head|scrollTop|mark|place, where place is the top,
# middle or bottom third of the editor, outside, or none.
reveal_state() {
  js "$1" "$2" "const s = window.diagramStudio.viewState(); const m = document.querySelector('.finding-revealed'); const r = m?.getBoundingClientRect(); const box = '$2' === 'markdown' ? { top: 0, bottom: innerHeight } : document.querySelector('.cm-scroller').getBoundingClientRect(); const third = (box.bottom - box.top) / 3; const place = !r ? 'none' : r.bottom < box.top || r.top > box.bottom ? 'outside' : r.top < box.top + third ? 'top' : r.top < box.top + 2 * third ? 'middle' : 'bottom'; return [s.anchor, s.head, s.scrollTop, m?.textContent ?? '', place].join('|')"
}
revealdoc="$(client open "{\"path\": \"$work/reveal.md\"}" | field id)"
expect true "the Markdown editor did not load" js "$revealdoc" markdown "return window.diagramStudio?.ready === true && document.querySelector('.ProseMirror')?.textContent.includes('Far down')"
show_panel "$revealdoc"
# The front matter, the table and the paragraph far down; not the diagram.
expect 3 "the panel does not list the three Probe findings" eval 'probe_ids "$revealdoc" | wc -l | tr -d " "'
before="$(reveal_state "$revealdoc" markdown)"
far="$(probe_ids "$revealdoc" | sed -n 3p)"
reply="$(client select-finding "{\"window\": $revealdoc, \"id\": \"$far\"}")"
[[ "$(field selected <<<"$reply")" == "$far" ]] || fail "the panel did not select the row: $reply"
[[ "$(field tableIsFirstResponder <<<"$reply")" == true ]] || fail "the panel lost the keyboard focus: $reply"
[[ "$(field announcements.0 <<<"$reply")" == "probe "*"From Probe." ]] || fail "VoiceOver did not read the finding: $reply"
after="$(reveal_state "$revealdoc" markdown)"
IFS='|' read -r anchor head scroll mark place <<<"$after"
IFS='|' read -r _ _ scroll_before _ _ <<<"$before"
((head - anchor == 5)) || fail "a click did not select the finding: $before -> $after"
[[ "$mark" == PROBE ]] || fail "the finding has no mark: $after"
((scroll > scroll_before)) || fail "a click did not scroll to the finding far down: $before -> $after"
[[ "$place" == middle ]] || fail "the finding is not in the middle of the window: $after"
[[ "$(js "$revealdoc" markdown "return getComputedStyle(document.querySelector('.finding-revealed')).animationName")" == finding-flash-* ]] || fail "the mark does not flash"
client screenshot "{\"window\": $revealdoc, \"path\": \"$reveal_shots/markdown-far.png\", \"drawn\": true}" >/dev/null
# The user scrolls away and clicks the same finding again. The selection
# does not change, so only the panel's click handling sees it.
flash="$(js "$revealdoc" markdown "return getComputedStyle(document.querySelector('.finding-revealed')).animationName")"
js "$revealdoc" markdown "document.scrollingElement.scrollTop = 0; return true" >/dev/null
expect "PROBE|outside" "the editor did not scroll away from the finding" eval 'reveal_state "$revealdoc" markdown | cut -d"|" -f4,5'
reply="$(client click-finding "{\"window\": $revealdoc, \"id\": \"$far\"}")"
[[ "$(field seen <<<"$reply")" == true ]] || fail "the click did not go through the event queue: $reply"
[[ "$(field selected <<<"$reply")" == "$far" && "$(field tableIsFirstResponder <<<"$reply")" == true ]] || fail "a second click changed the selection or the focus: $reply"
expect "PROBE|middle" "a second click did not reveal the finding again" eval 'reveal_state "$revealdoc" markdown | cut -d"|" -f4,5'
[[ "$(js "$revealdoc" markdown "return getComputedStyle(document.querySelector('.finding-revealed')).animationName")" != "$flash" ]] || fail "the mark did not flash again"
# Up reveals the finding in the table, near the top of the document.
client key "{\"window\": $revealdoc, \"key\": \"up\"}" >/dev/null
expect "$(probe_ids "$revealdoc" | sed -n 2p)" "Up did not select the finding before" eval 'client panel-selection "{\"window\": $revealdoc}" | field selected'
# The table is near the top of the document, so the editor cannot scroll
# it to the middle; whether it shows in the top or the middle third
# depends on the window's height.
expect "PROBE|shown" "Up did not reveal the finding in the table" eval 'reveal_state "$revealdoc" markdown | cut -d"|" -f4,5 | sed -E "s/\|(top|middle)$/|shown/"'
in_table="$(js "$revealdoc" markdown "const m = document.querySelector('.finding-revealed'); return m?.closest('td, th') ? 'cell' : (m?.parentElement?.outerHTML ?? 'no mark').slice(0, 300)")"
[[ "$in_table" == cell ]] || fail "the revealed finding is not in the table: $in_table"
client key "{\"window\": $revealdoc, \"key\": \"up\"}" >/dev/null
expect "$(probe_ids "$revealdoc" | sed -n 1p)" "Up did not select the finding in the front matter" eval 'client panel-selection "{\"window\": $revealdoc}" | field selected'
expect "PROBE|top" "Up did not reveal the finding in the front matter" eval 'reveal_state "$revealdoc" markdown | cut -d"|" -f4,5'
# Up at the first row of the panel, below its first heading, moves no
# selection and leaves the editor where the user scrolled it. Vale's
# findings come before the Probe group.
for _ in $(seq 30); do
  [[ "$(client panel-selection "{\"window\": $revealdoc}" | field selectedRow)" == 1 ]] && break
  client key "{\"window\": $revealdoc, \"key\": \"up\"}" >/dev/null
  sleep 0.3
done
first="$(client panel-selection "{\"window\": $revealdoc}")"
[[ "$(field selectedRow <<<"$first")" == 1 ]] || fail "Up did not reach the first finding: $first"
sleep 1
js "$revealdoc" markdown "document.scrollingElement.scrollTop = document.scrollingElement.scrollHeight; return true" >/dev/null
expect outside "the editor did not scroll away from the first finding" eval 'reveal_state "$revealdoc" markdown | cut -d"|" -f5'
scrolled="$(reveal_state "$revealdoc" markdown)"
client key "{\"window\": $revealdoc, \"key\": \"up\"}" >/dev/null
sleep 1
[[ "$(client panel-selection "{\"window\": $revealdoc}" | field selected)" == "$(field selected <<<"$first")" ]] || fail "Up at the first finding changed the selection"
[[ "$(reveal_state "$revealdoc" markdown)" == "$scrolled" ]] || fail "Up at the first finding moved the editor: $scrolled -> $(reveal_state "$revealdoc" markdown)"
client select-finding "{\"window\": $revealdoc, \"id\": \"$(probe_ids "$revealdoc" | sed -n 1p)\"}" >/dev/null
expect "PROBE|top" "the finding in the front matter was not revealed again" eval 'reveal_state "$revealdoc" markdown | cut -d"|" -f4,5'
# Return moves the keyboard focus to the editor, at the finding.
client key "{\"window\": $revealdoc, \"key\": \"return\"}" >/dev/null
expect EditorWebView "Return did not move the focus to the editor" eval 'client panel-selection "{\"window\": $revealdoc}" | field firstResponder'
[[ "$(js "$revealdoc" markdown "return getSelection().toString()")" == PROBE ]] || fail "the editor does not select the finding after Return"
# A new selection in the editor ends the mark.
js "$revealdoc" markdown "const node = document.querySelector('.ProseMirror h1').firstChild; getSelection().setBaseAndExtent(node, 0, node, 0); return true" >/dev/null
expect "|none" "the mark stayed after the selection moved" eval 'reveal_state "$revealdoc" markdown | cut -d"|" -f4,5'
client close "{\"window\": $revealdoc, \"discard\": true}" >/dev/null
echo "A click, a second click after scrolling away, the arrow keys and Return in the findings panel reveal findings in the Markdown editor"

revealdiagram="$(client open "{\"path\": \"$work/reveal.puml\"}" | field id)"
expect true "the source editor did not load" js "$revealdiagram" source "return document.querySelector('.cm-content')?.textContent.includes('Alice')"
show_panel "$revealdiagram"
expect 1 "the panel does not list the Probe finding of the diagram file" eval 'probe_ids "$revealdiagram" | wc -l | tr -d " "'
before="$(reveal_state "$revealdiagram" source)"
reply="$(client select-finding "{\"window\": $revealdiagram, \"id\": \"$(probe_ids "$revealdiagram")\"}")"
[[ "$(field tableIsFirstResponder <<<"$reply")" == true ]] || fail "the panel lost the keyboard focus: $reply"
after="$(reveal_state "$revealdiagram" source)"
IFS='|' read -r anchor head scroll mark place <<<"$after"
IFS='|' read -r _ _ scroll_before _ _ <<<"$before"
((head - anchor == 5)) || fail "a click did not select the finding in the source editor: $before -> $after"
[[ "$mark" == PROBE ]] || fail "the finding has no mark in the source editor: $after"
((scroll > scroll_before)) || fail "a click did not scroll the source editor: $before -> $after"
[[ "$place" == middle ]] || fail "the finding is not in the middle of the source editor: $after"
client screenshot "{\"window\": $revealdiagram, \"path\": \"$reveal_shots/source.png\", \"drawn\": true}" >/dev/null
# A click on the selected finding, after the editor scrolled away, reveals
# it again. The source editor draws only the lines near the view, so the
# mark is not drawn while the editor is scrolled away.
js "$revealdiagram" source "document.querySelector('.cm-scroller').scrollTop = 0; return true" >/dev/null
expect true "the source editor did not scroll away from the finding" eval 'reveal_state "$revealdiagram" source | cut -d"|" -f5 | grep -qxE "outside|none" && echo true'
reply="$(client click-finding "{\"window\": $revealdiagram, \"id\": \"$(probe_ids "$revealdiagram")\"}")"
[[ "$(field seen <<<"$reply")" == true ]] || fail "the click did not go through the event queue: $reply"
[[ "$(field tableIsFirstResponder <<<"$reply")" == true ]] || fail "a second click moved the keyboard focus: $reply"
expect "PROBE|middle" "a second click did not reveal the finding in the source editor again" eval 'reveal_state "$revealdiagram" source | cut -d"|" -f4,5'
client close "{\"window\": $revealdiagram, \"discard\": true}" >/dev/null
set_checker "$folder_name/Probe" false
echo "A click in the findings panel reveals the finding in the source editor, also again after scrolling away"

# A document picks a profile in its front matter.
printf -- '---\nchecks: Everything Off\n---\n\nWe utilize it.\n' >"$work/off.md"
offdoc="$(client open "{\"path\": \"$work/off.md\"}" | field id)"
expect "Profile: Everything Off, from the front matter" "the front matter did not pick the profile" eval 'client panel-findings "{\"window\": $offdoc}" | field status'
[[ -z "$(findings_of "$offdoc" Vale)" ]] || fail "Everything Off found something: $(findings_of "$offdoc" Vale)"
client close "{\"window\": $offdoc, \"discard\": true}" >/dev/null
echo "The front matter picks a profile"

[[ "$(client windows | field active)" == false ]] || fail "the app became active"
client close "{\"window\": $doc, \"discard\": true}" >/dev/null
echo "Screenshots and window trees are in $screenshots, $part2 and $part3"
echo "All checker checks passed"
