#!/bin/zsh
# Remove Heading Numbers, a script for the Scripts menu of Diagram Studio.
#
# Removes the numbers that Number Headings puts before the Markdown
# headings, such as "1.2" in "## 1.2 Part". Code blocks, diagram blocks and
# front matter are left alone.
#
# Like every script in the menu, it reads the text on standard input and
# writes the new text to standard output. Diagram Studio sets
# DIAGRAM_STUDIO_KIND to the kind of document.
#
# Known limit: a heading that starts with a number and a space, such as
# "2024 Review", loses that number, because it looks like a heading number.

if [[ -n "$DIAGRAM_STUDIO_KIND" && "$DIAGRAM_STUDIO_KIND" != markdown ]]; then
  print -u2 "Remove Heading Numbers works on Markdown documents."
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

NR == 1 && (fence = front_fence($0)) != "" { in_front = 1; print; next }
in_front { if (front_fence($0) == fence) in_front = 0; print; next }
in_fence { if (fence_closes($0)) in_fence = 0; print; next }
fence_opens($0) { in_fence = 1; print; next }

{
  k = heading_level($0)
  if (!k) { print; next }
  n = lead($0)
  text = substr($0, n + k + 1); sub(/^[ \t]+/, "", text)
  if (!sub(/^[0-9]+(\\?\.[0-9]+)*(\\?\.)?([ \t]+|$)/, "", text)) { print; next }
  print substr($0, 1, n + k) (text == "" ? "" : " " text)
}
'
