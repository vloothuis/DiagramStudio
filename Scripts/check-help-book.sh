#!/bin/bash
# Checks the Help book in a built app: the app's CFBundleHelpBook keys, the
# book's Info.plist, its pages and links, and that the search index that
# hiutil built lists every topic with its anchor. build-app.sh runs it after
# each build. Prints what is wrong and exits with status 1.
set -uo pipefail
app="${1:-Diagram Studio.app}"
failures=0
fail() { echo "Help book: $1" >&2; failures=$((failures + 1)); }
value() { /usr/libexec/PlistBuddy -c "Print :$2" "$1" 2>/dev/null; }
expect() { [[ "$(value "$1" "$2")" == "$3" ]] || fail "$2 in $(basename "$(dirname "$(dirname "$1")")") is not $3"; }

# The topics the book must have: the page and the anchor at its top.
topics=(
  "index.html diagram-studio-help"
  "documents.html documents"
  "markdown-editor.html markdown-editor"
  "source-editor.html source-editor"
  "find.html find"
  "scripts.html scripts"
  "checks.html checks"
  "assistant.html assistant-features"
  "renderers.html renderers"
  "export.html export"
  "copy-drag.html copy-drag"
  "quick-look.html quick-look"
  "shortcuts.html shortcuts"
  "settings.html settings"
  "automation.html automation"
)

info="$app/Contents/Info.plist"
folder="$(value "$info" CFBundleHelpBookFolder)"
[[ -n "$folder" ]] || { fail "the app has no CFBundleHelpBookFolder"; exit 1; }
help="$app/Contents/Resources/$folder"
plist="$help/Contents/Info.plist"
[[ -f "$plist" ]] || { fail "$help is missing"; exit 1; }
app_id="$(value "$info" CFBundleIdentifier)"
expect "$plist" CFBundleIdentifier "$app_id.help"
[[ "$(value "$info" CFBundleHelpBookName)" == "$app_id.help" ]] || fail "CFBundleHelpBookName in the app is not $app_id.help"
expect "$plist" CFBundlePackageType BNDL
expect "$plist" HPDBookType 3
expect "$plist" HPDBookTitle "Diagram Studio Help"
expect "$plist" CFBundleVersion "$(value "$info" CFBundleVersion)"
expect "$plist" CFBundleShortVersionString "$(value "$info" CFBundleShortVersionString)"

pages="$help/Contents/Resources/en.lproj"
access="$(value "$plist" HPDBookAccessPath)"
[[ -f "$pages/$access" ]] || fail "the access page $access is missing"
grep -q '<meta name="AppleTitle" content="Diagram Studio Help">' "$pages/$access" 2>/dev/null \
  || fail "the access page has no AppleTitle"
index="$pages/$(value "$plist" HPDBookCSIndexPath)"
[[ -f "$index" ]] || { fail "the search index $index is missing"; exit 1; }

files="$(hiutil -I corespotlight -F -f "$index" 2>&1)"
anchors="$(hiutil -I corespotlight -A -f "$index" 2>&1)"
for topic in "${topics[@]}"; do
  read -r page anchor <<<"$topic"
  [[ -f "$pages/$page" ]] || { fail "$page is missing"; continue; }
  grep -q "<title>[^<]" "$pages/$page" || fail "$page has no title"
  grep -q '<meta name="description" content="[^"]' "$pages/$page" || fail "$page has no description"
  grep -qx "/$page#$anchor" <<<"$files" || fail "the index does not list $page with the anchor $anchor"
  grep -qx "$anchor" <<<"$anchors" || fail "the index does not list the anchor $anchor"
done
# Every page is a topic, and every link between pages leads to a page and
# an anchor that exist.
for file in "$pages"/*.html; do
  page="$(basename "$file")"
  # A here-string, not a pipe: grep -q stops reading at the first match,
  # and under pipefail the SIGPIPE of printf would fail the check.
  grep -q "^$page " <<<"$(printf '%s\n' "${topics[@]}")" || fail "$page is not in the list of topics"
  for link in $(grep -o 'href="[^"]*\.html[^"]*"' "$file" | sed 's/^href="//; s/"$//'); do
    target="${link%%#*}"
    [[ -f "$pages/$target" ]] || { fail "$page links to $target, which is missing"; continue; }
    if [[ "$link" == *#* ]]; then
      grep -q "<a name=\"${link#*#}\">" "$pages/$target" || fail "$page links to $link, which has no such anchor"
    fi
  done
done

codesign --verify --strict "$app" 2>/dev/null || fail "the app's signature is not valid"

exit $((failures > 0))
