#!/bin/zsh
# Difficult Words, a checker for the Scripts menu of Diagram Studio.
#
# Finds difficult words and phrases in English and Dutch Markdown and
# suggests simpler ones. The lists are short on purpose; change them below.
# Each entry is "word=suggestion", and entries are separated by "|".
#
# Like every checker, it reads the text on standard input and prints one
# finding per line. Code, diagram fences, inline code, link targets and
# front matter are not checked.

[[ -n "$DIAGRAM_STUDIO_KIND" && "$DIAGRAM_STUDIO_KIND" != markdown ]] && exit 0
export LC_ALL=C

english='additional=extra, more|approximately=about|assist=help|commence=start, begin|demonstrate=show|endeavour=try|facilitate=help, make possible|in order to=to|in the event that=if|numerous=many|obtain=get|prior to=before|purchase=buy|regarding=about|subsequently=later, then|sufficient=enough|terminate=end, stop|utilise=use|utilize=use|with regard to=about'
dutch='aangaande=over|alsmede=en, ook|betreffende=over|derhalve=daarom|dientengevolge=daardoor|doch=maar|hetgeen=wat|indien=als|inzake=over|met betrekking tot=over|middels=met, door|omtrent=over|onverwijld=meteen|reeds=al|teneinde=om|ten behoeve van=voor|thans=nu|trachten=proberen|verstrekken=geven|woonachtig=wonen'

case "${DIAGRAM_STUDIO_LANGUAGE:-en}" in
  nl) list="$dutch" ;;
  en) list="$english" ;;
  *) exit 0 ;;
esac

exec /usr/bin/awk -v language="${DIAGRAM_STUDIO_LANGUAGE:-en}" -v list="$list" '
# --- Prose: the same in each built-in checker ---
# Finds the prose of a Markdown text: everything outside front matter, code
# and diagram fences, HTML blocks, link reference definitions and thematic
# breaks. In `prose[i]`, inline code, link targets, images, URLs and HTML
# tags of line i are spaces, so byte positions stay those of `line[i]`.
# `kind[i]` is "heading", "item", "table" or "text", or empty for a line
# without prose. awk counts bytes, and Diagram Studio counts characters, so
# `report` converts. Run with LC_ALL=C, so awk reads the text as bytes.

{ line[NR] = $0 }

# The number of spaces at the start of a line.
function lead(s,    n) { n = 0; while (substr(s, n + 1, 1) == " ") n++; return n }

# Whether the line opens a code fence: three or more backticks or tildes.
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

# s with bytes `from` to `to` as spaces.
function blank(s, from, to) {
  if (to < from) return s
  return substr(s, 1, from - 1) sprintf("%" (to - from + 1) "s", "") substr(s, to + 1)
}

# The parts of a line that are not prose, as spaces.
function mask(s,    i, j, n, run, k) {
  # Inline code, from a run of backticks to a run of the same length.
  i = 1
  while ((j = index(substr(s, i), "`")) > 0) {
    i += j - 1; n = 0; while (substr(s, i + n, 1) == "`") n++
    run = substr(s, i, n); k = index(substr(s, i + n), run)
    if (k == 0) { i += n; continue }
    s = blank(s, i, i + n + k + n - 2); i += n + k + n - 1
  }
  while (match(s, /!\[[^]]*\]\([^)]*\)/)) s = blank(s, RSTART, RSTART + RLENGTH - 1)
  while (match(s, /\]\([^)]*\)/)) s = blank(s, RSTART + 1, RSTART + RLENGTH - 1)
  while (match(s, /\]\[[^]]*\]/)) s = blank(s, RSTART + 1, RSTART + RLENGTH - 1)
  while (match(s, /\[\^[^]]*\]/)) s = blank(s, RSTART, RSTART + RLENGTH - 1)
  while (match(s, /<!--.*-->/)) s = blank(s, RSTART, RSTART + RLENGTH - 1)
  while (match(s, /<\/?[a-zA-Z][^>]*>/)) s = blank(s, RSTART, RSTART + RLENGTH - 1)
  while (match(s, /(https?|ftp|mailto):[^ )>]*/)) s = blank(s, RSTART, RSTART + RLENGTH - 1)
  while (match(s, /www\.[^ )>]*/)) s = blank(s, RSTART, RSTART + RLENGTH - 1)
  return s
}

# Fills prose[] and kind[] for all lines.
function prepare(    i, s, in_front, in_fence) {
  in_front = 0; in_fence = 0
  for (i = 1; i <= NR; i++) {
    s = line[i]; prose[i] = ""; kind[i] = ""
    if (i == 1 && s == "---") { in_front = 1; continue }
    if (in_front) { if (s == "---" || s == "...") in_front = 0; continue }
    if (in_fence) { if (fence_closes(s)) in_fence = 0; continue }
    if (fence_opens(s)) { in_fence = 1; continue }
    if (s ~ /^[ \t>]*$/ || s ~ /^ {0,3}\[[^]]+\]:/ || s ~ /^ {0,3}<[!?\/a-zA-Z]/) continue
    if (s ~ /^ {0,3}([-*_][ \t]*){3,}$/ || s ~ /^[ \t|:-]+$/) continue
    prose[i] = mask(s)
    if (s ~ /^ {0,3}#{1,6}([ \t]|$)/) kind[i] = "heading"
    else if (s ~ /^[ \t]*\|/) kind[i] = "table"
    else if (s ~ /^[ \t>]*([-*+]|[0-9]+[.)])[ \t]/) kind[i] = "item"
    else kind[i] = "text"
  }
}

# The column of the character that starts at byte p of line i, from 1.
function column(i, p,    t) { t = substr(line[i], 1, p - 1); gsub(/[\200-\277]/, "", t); return length(t) + 1 }

# The column of the character that ends at byte p of line i.
function last_column(i, p,    t) { t = substr(line[i], 1, p); gsub(/[\200-\277]/, "", t); return length(t) }

# Prints a finding from byte `from` of line i to byte `to` of line j, as
# "line:column-line:column: severity: message".
function report(i, from, j, to, severity, message) {
  if (i == j) printf "%d:%d-%d: %s: %s\n", i, column(i, from), last_column(j, to), severity, message
  else printf "%d:%d-%d:%d: %s: %s\n", i, column(i, from), j, last_column(j, to), severity, message
}

# Whether a word before a full stop is an abbreviation, so the sentence
# does not end there: a single letter, as in "e.g." or "J. Smith", or a
# word of this list.
function abbreviation(w) {
  if (length(w) == 1) return 1
  return index(" bijv ca dhr dr drs enz etc evt excl fig incl ing ir jr mevr mr mrs ms nl nr prof resp sr st vs ", " " tolower(w) " ") > 0
}

# Calls `sentence()` for each sentence, with its words in word_text[1..words],
# their line in word_line[] and their bytes in word_from[] and word_to[].
# clause_end[k] is 1 when a comma or other mark follows word k. Headings,
# list items and table cells start new sentences.
function sentences(    i) {
  words = 0; ended = 0
  for (i = 1; i <= NR; i++) {
    if (kind[i] == "") { flush(); continue }
    if (kind[i] != "text") flush()
    scan(i)
    if (kind[i] == "heading" || kind[i] == "table") flush()
  }
  flush()
}

function flush() {
  if (words > 0) sentence()
  words = 0; ended = 0
}

function scan(i,    s, p, start, w, after) {
  # Dashes, quotes and the ellipsis are not part of words.
  s = prose[i]; gsub(/\342\200[\223\224\234\235\246\230]/, "   ", s)
  p = 1
  while (match(substr(s, p), /[A-Za-z0-9\200-\377][A-Za-z0-9\200-\377\047-]*/)) {
    start = p + RSTART - 1; w = substr(s, start, RLENGTH)
    # A closing quote is not part of the word either.
    while (w ~ /(\342\200\231|[\047-])$/) w = substr(w, 1, length(w) - (w ~ /[-\047]$/ ? 1 : 3))
    if (words > 0 && (ended || index(substr(s, p, start - p), "|") > 0)) flush()
    words++; word_text[words] = w; word_line[words] = i
    word_from[words] = start; word_to[words] = start + length(w) - 1
    after = substr(s, start + length(w), 8)
    clause_end[words] = after ~ /^[,.;:!?)]/
    ended = after ~ /^[.!?]+[)"\047*_\]]*(\342\200[\231\235])?([ \t|]|$)/ && !abbreviation(w)
    p = start + RLENGTH
  }
}
# --- End of prose ---

# Whether byte p of s is part of a word.
function letter(s, p) { return p >= 1 && substr(s, p, 1) ~ /[A-Za-z0-9\200-\377]/ }

END {
  if (language == "nl") message = "\342\200\234%s\342\200\235 is een moeilijk woord. Probeer \342\200\234%s\342\200\235."
  else message = "\342\200\234%s\342\200\235 is a difficult word. Try \342\200\234%s\342\200\235."
  count = split(list, entries, "|")
  prepare()
  for (i = 1; i <= NR; i++) {
    s = tolower(prose[i])
    for (e = 1; e <= count; e++) {
      split(entries[e], pair, "=")
      p = 1
      while ((k = index(substr(s, p), pair[1])) > 0) {
        at = p + k - 1; end = at + length(pair[1]) - 1; p = end + 1
        if (letter(s, at - 1) || letter(s, end + 1)) continue
        report(i, at, i, end, "note", sprintf(message, substr(line[i], at, end - at + 1), pair[2]))
      }
    }
  }
}
'
