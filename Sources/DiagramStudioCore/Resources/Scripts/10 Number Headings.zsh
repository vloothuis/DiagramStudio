#!/bin/zsh
# Number Headings, a script for the Scripts menu of Diagram Studio.
#
# Numbers the Markdown headings: 1, 1.1, 1.1.1 and so on. Numbers that a
# heading already has are replaced, so the script can run again after
# headings were added or moved. The document title, a single "#" heading
# at the top, gets no number. Code blocks, diagram blocks and front matter
# are left alone.
#
# Like every script in the menu, it reads the text on standard input and
# writes the new text to standard output. Diagram Studio sets
# DIAGRAM_STUDIO_KIND to the kind of document.
#
# Known limit: a heading that starts with a number and a space, such as
# "2024 Review", loses that number, because it looks like a heading number.

if [[ -n "$DIAGRAM_STUDIO_KIND" && "$DIAGRAM_STUDIO_KIND" != markdown ]]; then
  print -u2 "Number Headings works on Markdown documents."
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

# The text of a heading without its number, such as "Part" for "## 2.1 Part".
function heading_text(s,    n, k, text) {
  n = lead(s); k = heading_level(s)
  text = substr(s, n + k + 1); sub(/^[ \t]+/, "", text)
  sub(/^[0-9]+(\\?\.[0-9]+)*(\\?\.)?([ \t]+|$)/, "", text)
  return text
}

{ line[NR] = $0 }

END {
  # Find the headings outside front matter and code blocks.
  in_fence = 0; in_front = 0; first = 0; ones = 0
  for (i = 1; i <= NR; i++) {
    level[i] = 0
    s = line[i]
    if (i == 1 && (fence = front_fence(s)) != "") { in_front = 1; continue }
    if (in_front) { if (front_fence(s) == fence) in_front = 0; continue }
    if (in_fence) { if (fence_closes(s)) in_fence = 0; continue }
    if (fence_opens(s)) { in_fence = 1; continue }
    level[i] = heading_level(s)
    if (level[i] && !first) first = i
    if (level[i] == 1) ones++
  }
  title = (first && level[first] == 1 && ones == 1) ? first : 0
  base = 7
  for (i = 1; i <= NR; i++) if (level[i] && i != title && level[i] < base) base = level[i]

  for (d = 1; d <= 6; d++) count[d] = 0
  for (i = 1; i <= NR; i++) {
    if (!level[i] || i == title) { print line[i]; continue }
    depth = level[i] - base + 1
    count[depth]++
    for (d = depth + 1; d <= 6; d++) count[d] = 0
    number = ""
    for (d = 1; d <= depth; d++) {
      if (count[d] == 0) count[d] = 1
      number = number (d > 1 ? "." : "") count[d]
    }
    text = heading_text(line[i])
    marks = substr(line[i], 1, lead(line[i]) + level[i])
    print marks " " number (text == "" ? "" : " " text)
  }
}
'
