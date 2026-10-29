#!/bin/zsh
# Table of Contents, a script for the Scripts menu of Diagram Studio.
#
# Puts a list of links to the Markdown headings after the document title,
# a single "#" heading at the top, or at the top when there is no title.
# The list is nested by heading level. A list that the script made before,
# with only links to headings, is replaced, so the script can run again
# after headings changed. Headings in code blocks, diagram blocks and front
# matter are left out.
#
# The links use the heading anchors of GitHub: lowercase, without
# punctuation, with hyphens for spaces.
#
# Like every script in the menu, it reads the text on standard input and
# writes the new text to standard output. Diagram Studio sets
# DIAGRAM_STUDIO_KIND to the kind of document.

if [[ -n "$DIAGRAM_STUDIO_KIND" && "$DIAGRAM_STUDIO_KIND" != markdown ]]; then
  print -u2 "Table of Contents works on Markdown documents."
  exit 1
fi
export LC_ALL=en_US.UTF-8

exec /usr/bin/awk '
# The number of spaces at the start of a line.
function lead(s,    n) { n = 0; while (substr(s, n + 1, 1) == " ") n++; return n }

# The fence of a front matter line: "---" for YAML or "+++" for TOML, with
# only spaces or tabs after it, as the editor reads front matter; or "".
# The first line may start with a byte order mark.
function front_fence(s,    bom) {
  bom = "\357\273\277"
  if (index(s, bom) == 1) s = substr(s, length(bom) + 1)
  return s ~ /^(---|\+\+\+)[ \t]*$/ ? substr(s, 1, 3) : ""
}

# Whether the line opens a code fence: three or more backticks or tildes.
# Sets fence_char and fence_length for fence_closes.
function fence_opens(s,    n, c, k) {
  n = lead(s); if (n > 3) return 0
  c = substr(s, n + 1, 1); if (c != "`" && c != "~") return 0
  k = 0; while (substr(s, n + 1 + k, 1) == c) k++
  if (k < 3) return 0
  if (c == "`" && index(substr(s, n + 1 + k), "`") > 0) return 0
  fence_char = c; fence_length = k
  return 1
}

function fence_closes(s,    n, k, rest) {
  n = lead(s); if (n > 3) return 0
  k = 0; while (substr(s, n + 1 + k, 1) == fence_char) k++
  if (k < fence_length) return 0
  rest = substr(s, n + 1 + k); gsub(/[ \t]/, "", rest)
  return rest == ""
}

# The level of an ATX heading, such as 2 for "## Part", or 0.
function heading_level(s,    n, k, c) {
  n = lead(s); if (n > 3) return 0
  k = 0; while (substr(s, n + 1 + k, 1) == "#") k++
  if (k < 1 || k > 6) return 0
  c = substr(s, n + 1 + k, 1)
  if (c != "" && c != " " && c != "\t") return 0
  return k
}

# The text of a heading, without the marks and a closing sequence of "#".
function heading_text(s,    n, k, text) {
  n = lead(s); k = heading_level(s)
  text = substr(s, n + k + 1)
  sub(/^[ \t]+/, "", text); sub(/[ \t]+#+[ \t]*$/, "", text); sub(/^#+[ \t]*$/, "", text); sub(/[ \t]+$/, "", text)
  return text
}

# The anchor of a heading as GitHub makes it.
function anchor(text,    slug) {
  slug = tolower(text)
  gsub(/[!-,.\/:-@\[-^`{-~]/, "", slug)
  gsub(/[ \t]/, "-", slug)
  if (slug in used) { used[slug]++; return slug "-" (used[slug] - 1) }
  used[slug] = 1
  return slug
}

# Whether a line is an item of a table of contents: a link to an anchor.
function toc_item(s) { return s ~ /^[ \t]*[-*+][ \t]+\[.*\]\(#[^)]*\)[ \t]*$/ }

function is_blank(s) { return s ~ /^[ \t]*$/ }

{ line[NR] = $0 }

END {
  in_fence = 0; in_front = 0; first = 0; ones = 0; front_end = 0
  for (i = 1; i <= NR; i++) {
    level[i] = 0
    s = line[i]
    if (i == 1 && (fence = front_fence(s)) != "") { in_front = 1; continue }
    if (in_front) { if (front_fence(s) == fence) { in_front = 0; front_end = i }; continue }
    if (in_fence) { if (fence_closes(s)) in_fence = 0; continue }
    if (fence_opens(s)) { in_fence = 1; continue }
    level[i] = heading_level(s)
    if (level[i] && !first) first = i
    if (level[i] == 1) ones++
  }
  title = (first && level[first] == 1 && ones == 1) ? first : 0
  # The list goes after the title, or after the front matter.
  after = title ? title : front_end

  # A list from an earlier run, after blank lines.
  old_start = 0; old_end = 0
  i = after + 1
  while (i <= NR && is_blank(line[i])) i++
  if (i <= NR && toc_item(line[i])) {
    old_start = i
    for (j = i; j <= NR && (toc_item(line[j]) || is_blank(line[j])); j++) if (toc_item(line[j])) old_end = j
  }

  base = 7
  for (i = 1; i <= NR; i++) if (level[i] && i != title && level[i] < base) base = level[i]
  items = 0
  for (i = 1; i <= NR; i++) {
    if (!level[i] || i == title) continue
    text = heading_text(line[i])
    if (text == "") continue
    label = text; gsub(/\[/, "\\[", label); gsub(/\]/, "\\]", label)
    indent = ""; for (d = base; d < level[i]; d++) indent = indent "  "
    toc[++items] = indent "* [" label "](#" anchor(text) ")"
  }

  # The text before the list, the list, and the rest.
  for (i = 1; i <= after; i++) print line[i]
  rest = old_end ? old_end + 1 : after + 1
  if (items) {
    if (after) print ""
    for (k = 1; k <= items; k++) print toc[k]
    while (rest <= NR && is_blank(line[rest])) rest++
    if (rest <= NR) print ""
  } else if (old_end) {
    while (rest <= NR && is_blank(line[rest])) rest++
    if (after && rest <= NR) print ""
  }
  for (i = rest; i <= NR; i++) print line[i]
}
'
