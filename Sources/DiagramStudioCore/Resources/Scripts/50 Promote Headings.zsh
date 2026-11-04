#!/bin/zsh
# Promote Headings, a script for the Scripts menu of Diagram Studio.
#
# Moves every Markdown heading one level up: "##" becomes "#", "###"
# becomes "##" and so on. When a heading is at level 1, the highest, the
# script changes nothing and says so.
#
# Code blocks, diagram blocks and front matter are left alone. Run it on a
# selection to move one section.
#
# Like every script in the menu, it reads the text on standard input and
# writes the new text to standard output. Diagram Studio sets
# DIAGRAM_STUDIO_KIND to the kind of document.

if [[ -n "$DIAGRAM_STUDIO_KIND" && "$DIAGRAM_STUDIO_KIND" != markdown ]]; then
  print -u2 "Promote Headings works on Markdown documents."
  exit 1
fi
export LC_ALL=en_US.UTF-8

exec /usr/bin/awk -v step=-1 -v limit=1 '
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

{ line[NR] = $0 }

END {
  # Find the headings outside front matter and code blocks.
  in_fence = 0; in_front = 0
  for (i = 1; i <= NR; i++) {
    level[i] = 0
    s = line[i]
    if (i == 1 && (fence = front_fence(s)) != "") { in_front = 1; continue }
    if (in_front) { if (front_fence(s) == fence) in_front = 0; continue }
    if (in_fence) { if (fence_closes(s)) in_fence = 0; continue }
    if (fence_opens(s)) { in_fence = 1; continue }
    level[i] = heading_level(s)
    # A heading at the limit cannot move, and moving the others would
    # change the outline, so nothing moves.
    if (level[i] == limit) {
      print "A heading is at level 1 already, the highest level." > "/dev/stderr"
      exit 1
    }
  }

  for (i = 1; i <= NR; i++) {
    if (!level[i]) { print line[i]; continue }
    n = lead(line[i])
    marks = step > 0 ? "#" : ""
    print substr(line[i], 1, n) marks substr(line[i], n + 1 + (step < 0))
  }
}
'
