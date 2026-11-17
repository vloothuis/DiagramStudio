#!/bin/bash
# Checks the suggested edits of a review through the debug control server.
# It builds the debug app and opens a Markdown file with a stored review of
# three comments: one whose suggestion keeps its quote and adds a paragraph
# and a list, one whose suggestion changes its quote, and one whose
# suggestion adds a table row. It checks that
# the editor shows a suggestion formatted, that Accept puts it in as
# formatted text, that an accepted suggestion is not offered again, also
# after the writer changes the new text, that Undo offers it again and Redo
# does not, Accept All, and that a suggested table row becomes a row. No request goes to a model. The app stays in
# the background throughout. Run it from the repository root.
set -euo pipefail
cd "$(dirname "$0")/.."
./build-app.sh --debug >/dev/null 2>&1 || ./build-app.sh --debug

work="$(cd "$(mktemp -d)" && pwd -P)"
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

client() { Scripts/debug-client.sh "$@"; }
field() { /usr/bin/plutil -extract "$1" raw -o - -- -; }
fail() {
  echo "FAIL: $1" >&2
  exit 1
}
# Runs a script in the Markdown editor and prints its value. The script may
# not contain double quotes or backslashes.
js() { client eval "{\"window\": $doc, \"editor\": \"markdown\", \"script\": \"$1\"}" | field results.0.value; }
text() { client document "{\"window\": $doc}" | field text; }
# How often the document's text has a string.
count() { text | /usr/bin/python3 -I -c 'import sys; print(sys.stdin.read().count(sys.argv[1]))' "$1"; }
# The review after a command: "<status of the first comment> <status of the
# second> <of the third> <number of suggestions that the editor shows>".
review() {
  local body="${1:-}"
  [[ -n "$body" ]] || body="{\"window\": $doc}"
  client review "$body" | /usr/bin/python3 -I -c '
import json, sys
reply = json.load(sys.stdin)
print(" ".join([comment["status"] for comment in reply["comments"]] + [str(len(reply["pending"]))]))'
}
# Waits up to 10 seconds until a command prints the expected text.
expect() {
  local expected="$1" message="$2" value=""
  shift 2
  local end=$((SECONDS + 10))
  while ((SECONDS < end)); do
    value="$("$@" 2>/dev/null || true)"
    [[ "$value" == "$expected" ]] && return 0
    sleep 0.1
  done
  fail "$message: expected '$expected', got '$value'"
}
widgets() { js "return document.querySelectorAll('.suggested-edit').length"; }

# A project folder, so the review is read from it and not from Application
# Support.
mkdir -p "$work/.diagramstudio/reviews"
printf '# Design\n\nIntro text.\n\n## Tokens\n\nTokens last an hour. The appendix has more information.\n\n## Sign-in\n\nThe session lasts 90 days.\n\n## Terms\n\n| Term | Meaning |\n|---|---|\n| NVI | National index |\n| ZR | Register |\n' >"$work/review.md"
keeps=11111111-1111-4111-8111-111111111111
changes=22222222-2222-4222-8222-222222222222
row=33333333-3333-4333-8333-333333333333
cat >"$work/.diagramstudio/reviews/review.md.json" <<EOF
{"version": 1, "reviewers": {}, "rounds": [], "comments": [
  {"id": "$keeps", "round": 1, "reviewer": "Editor", "heading": "Tokens", "kind": "gap", "severity": "major", "message": "List the decisions.",
   "related": [], "status": "open", "quote": "The appendix has more information.",
   "anchor": {"heading_context": "Tokens", "prefix": "## Tokens\n\nTokens last an hour. ", "quote": "The appendix has more information.", "suffix": "\n\n## Sign-in\n\nThe session lasts 90 days."},
   "suggestion": "The appendix has more information.\n\n**Decisions**\n\n1. Renew tokens. **Now.**\n2. Sign in again."},
  {"id": "$changes", "round": 1, "reviewer": "Editor", "heading": "Sign-in", "kind": "claim", "severity": "minor", "message": "Too long.",
   "related": [], "status": "open", "quote": "lasts 90 days",
   "anchor": {"heading_context": "Sign-in", "prefix": "## Sign-in\n\nThe session ", "quote": "lasts 90 days", "suffix": ".\n\n## Terms"},
   "suggestion": "lasts **30** days"},
  {"id": "$row", "round": 1, "reviewer": "Editor", "heading": "Terms", "kind": "gap", "severity": "minor", "message": "Explain SAML.",
   "related": [], "status": "open", "quote": "| ZR | Register",
   "anchor": {"heading_context": "Terms", "prefix": "| NVI | National index |\n", "quote": "| ZR | Register", "suffix": " |\n"},
   "suggestion": "| SAML | A standard for sign-in |\n| ZR | Register"}
]}
EOF

"Diagram Studio Debug.app/Contents/MacOS/DiagramStudio" -ApplePersistenceIgnoreState YES 2>"$work/log" &
pid=$!
for _ in $(seq 100); do
  [[ -s "$work/port" ]] && break
  sleep 0.1
done
[[ -s "$work/port" ]] || { cat "$work/log" >&2; fail "the server did not start"; }

doc="$(client open "{\"path\": \"$work/review.md\"}" | field id)"
expect true "the Markdown editor did not load" js "return window.diagramStudio?.ready === true && document.querySelector('.ProseMirror')?.textContent.includes('90 days')"

# The Review tab shows the suggestions in the text as changes, formatted
# as the editor shows them once accepted.
expect "open open open 3" "the editor does not show the three suggestions" review "{\"window\": $doc, \"visible\": true}"
expect 3 "the text does not have three suggested edits" widgets
expect "Decisions|2|30" "the suggestions do not show formatted" js "const all = [...document.querySelectorAll('.suggested-text')]; return [all[0].querySelector('strong')?.textContent, all[0].querySelectorAll('ol li').length, all[1].querySelector('strong')?.textContent].join('|')"
echo "The editor shows the suggestions formatted"

# Accept in the text: the suggestion goes in as formatted text, once.
js "document.querySelector('.suggestion-accept').click(); return true" >/dev/null
expect "addressed open open 2" "Accept did not address the comment" review
expect 1 "the document does not have the suggestion once" count "**Decisions**"
expect 1 "the list is not in the document" count "1. Renew tokens. **Now.**"
expect "Decisions,Now.|false" "the suggestion is not formatted in the editor" js "const root = document.querySelector('.ProseMirror'); return [[...root.querySelectorAll('strong')].filter(item => !item.closest('.suggested-edit')).map(item => item.textContent).join(), root.textContent.includes('1. Renew')].join('|')"
expect 0 "the editor shows the Markdown marks" js "return (document.querySelector('.ProseMirror').textContent.match(/[*][*]/g) ?? []).length"
expect 2 "the accepted suggestion still shows in the text" widgets
echo "Accept puts the suggestion in as formatted text"

# The quote is still in the text, and the suggestion is not offered again:
# not after a pause, and not after the writer changes the new text.
sleep 2
[[ "$(review)" == "addressed open open 2" ]] || fail "the accepted suggestion is offered again: $(review)"
client focus "{\"window\": $doc, \"editor\": \"markdown\"}" >/dev/null
js "const root = document.querySelector('.ProseMirror'); const item = [...root.querySelectorAll('p')].find(paragraph => paragraph.textContent === 'Sign in again.'); root.focus(); getSelection().collapse(item.lastChild, item.lastChild.length); return true" >/dev/null
client type "{\"window\": $doc, \"text\": \" Soon\"}" >/dev/null
expect 1 "typing did not change the new text" count "Sign in again. Soon"
sleep 2
[[ "$(review)" == "addressed open open 2" ]] || fail "the suggestion is offered again after an edit of its text: $(review)"
[[ "$(widgets)" == 2 ]] || fail "the suggestion shows again after an edit of its text"
[[ "$(count "**Decisions**")" == 1 ]] || fail "the suggestion is in the document more than once"
echo "An accepted suggestion that keeps its quote is not offered again"

# Undo of the typing keeps the comment addressed; Undo of the accept opens
# it again with its suggestion, and Redo addresses it again.
for _ in $(seq 10); do
  [[ "$(count "Soon")" == 0 ]] && break
  client perform-menu "{\"window\": $doc, \"path\": [\"Edit\", \"Undo\"]}" >/dev/null
  sleep 0.3
done
[[ "$(count "Soon")" == 0 && "$(count "**Decisions**")" == 1 ]] || fail "Undo did not take back the typing only"
sleep 2
[[ "$(review)" == "addressed open open 2" ]] || fail "Undo of the typing opened the comment: $(review)"
client perform-menu "{\"window\": $doc, \"path\": [\"Edit\", \"Undo\"]}" >/dev/null
expect 0 "Undo did not take back the accept" count "**Decisions**"
expect "open open open 3" "Undo of the accept did not open the comment again" review
expect 3 "Undo of the accept did not show the suggestion again" widgets
client perform-menu "{\"window\": $doc, \"path\": [\"Edit\", \"Redo\"]}" >/dev/null
expect 1 "Redo did not accept again" count "**Decisions**"
expect "addressed open open 2" "Redo did not address the comment again" review
echo "Undo offers the suggestion again, and Redo does not"

# Accept All takes the other suggestions: one changes its quote, and one
# adds a row to the table, which stays a table.
expect "addressed addressed addressed 0" "Accept All did not address the comments" review "{\"window\": $doc, \"acceptAll\": true}"
expect 1 "Accept All did not change the text" count "lasts **30** days"
expect 1 "Accept All put the first suggestion in again" count "**Decisions**"
expect 0 "a suggestion still shows in the text" widgets
expect "Term,Meaning|SAML,A standard for sign-in|ZR,Register" "the suggested row is not a row of the table" js "const rows = [...document.querySelectorAll('.ProseMirror table tr')].map(row => [...row.querySelectorAll('th, td')].map(cell => cell.textContent.trim()).join()); return [rows[0], rows[2], rows[3]].join('|')"
expect 0 "the table has a pipe as text" js "return [...document.querySelectorAll('.ProseMirror table td')].filter(cell => cell.textContent.includes('|')).length"
client perform-menu "{\"window\": $doc, \"path\": [\"Edit\", \"Undo\"]}" >/dev/null
expect "addressed open open 2" "Undo of Accept All did not open its comments again" review
expect 1 "Undo of Accept All did not give the text back" count "lasts 90 days"
echo "Accept All and its Undo follow the suggestions"

# The review in the project folder has the statuses.
/usr/bin/python3 -I -c '
import json, sys
comments = json.load(open(sys.argv[1]))["comments"]
assert [comment["status"] for comment in comments] == ["addressed", "open", "open"], comments
assert all("suggestion" in comment for comment in comments), comments' "$work/.diagramstudio/reviews/review.md.json" || fail "the stored review does not have the statuses"

client close "{\"window\": $doc, \"discard\": true}" >/dev/null
echo "The suggested edits of a review work."
