#!/bin/zsh
# Passive Voice, a checker for the Scripts menu of Diagram Studio.
#
# Finds the passive voice in English and Dutch Markdown, with a few simple
# rules, and underlines the verbs.
#
# English: a form of "to be" with a past participle up to three words
# later, such as "is written" or "was not checked". Adjectives such as
# "based" and "interested" do not count.
#
# Dutch: a form of "worden" with a participle later in the same clause,
# such as "wordt door de afdeling gecontroleerd", and a form of "zijn" with
# a participle at the end of the clause, such as "is gisteren besloten".
# The participle can also come just before the verb at the end of a clause,
# as in "dat het rapport geschreven wordt". Verbs that form their perfect
# tense with "zijn", such as "is gegaan" and "is gebeurd", do not count.
#
# Like every checker, it reads the text on standard input and prints one
# finding per line. Change the word lists below to change what counts.

[[ -n "$DIAGRAM_STUDIO_KIND" && "$DIAGRAM_STUDIO_KIND" != markdown ]] && exit 0
export LC_ALL=C

exec /usr/bin/awk -v language="${DIAGRAM_STUDIO_LANGUAGE:-en}" '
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

BEGIN {
  split("am is are was were be been being", list, " "); for (n in list) be[list[n]] = 1
  split("not also often always never usually already still just now then all both easily fully being been", list, " "); for (n in list) skip[list[n]] = 1
  split("begun beaten bitten broken brought built bought caught chosen dealt done drawn driven eaten fallen felt fed forgotten forgiven found frozen given grown heard held hidden hung kept known laid led left lost made meant met paid rewritten said seen sent shaken shown sold spent spoken stolen struck sung sworn taken taught thought thrown told torn understood undertaken withdrawn won worn written", list, " ")
  for (n in list) irregular[list[n]] = 1
  split("advanced aged based beloved bored complicated concerned crowded dedicated detailed disappointed excited experienced hundred interested involved limited located married naked pleased qualified related sacred satisfied scared skilled sophisticated supposed surprised talented tired wicked worried", list, " ")
  for (n in list) adjective[list[n]] = 1
  split("word wordt worden werd werden", list, " "); for (n in list) worden[list[n]] = 1
  split("is zijn was waren ben bent", list, " "); for (n in list) zijn[list[n]] = 1
  split("gebied gebieden gebouwen gebreken gebruiken gedachten gedeelten gedicht gegevens geheimen geloven gelden gemeenten gemiddeld genieten geraken gerecht gerechten gerucht geschikt gesprekken getuigen geven gevecht gevolgen gewennen gewicht gewoonten gezicht gezichten gezond geluid gebeuren", list, " ")
  for (n in list) not_participle[list[n]] = 1
  if (language == "nl") message = "Lijdende vorm. Zeg wie wat doet, als dat kan."
  else message = "Passive voice. Say who does what, if you can."
}

# The words of a sentence that are passive, from the first to the last.
function flag(first, last) {
  report(word_line[first], word_from[first], word_line[last], word_to[last], "note", message)
  return last
}

function participle_en(k,    v) {
  v = tolower(word_text[k])
  if (v in irregular) return 1
  if (v in adjective) return 0
  if (v == "used" && k < words && tolower(word_text[k + 1]) == "to") return 0
  return length(v) > 4 && v ~ /[a-z]ed$/ && v !~ /eed$/
}

# A participle, such as "geschreven", "gecontroleerd" or "aangepast".
# After a form of "worden" a participle can also start with be-, ver-,
# ont-, her- or er-, as in "wordt besproken".
function participle_nl(k, after_worden,    v) {
  v = tolower(word_text[k])
  if (length(v) < 6 || (v in not_participle) || v ~ /heid$/) return 0
  if (!after_worden && v ~ /(gaan|komen|weest|bleven|worden|beurd|lukt|storven|boren|vallen|groeid|stegen|daald|slaagd|vlucht|lopen|vlogen|reden|zwommen|staan|reisd|start|stopt|wend|zakt|land|leden)$/) return 0
  if (v ~ /^(aan|af|bij|door|in|mee|na|om|onder|op|over|terug|toe|uit|vast|voor|weg)?ge[a-z\200-\377]+([dt]|en)$/) return 1
  return after_worden && v ~ /^(be|ver|ont|her|er)[a-z\200-\377]+([dt]|en)$/
}

# Returns the last word of a passive form that starts at word k, or 0.
function passive_en(k,    j, w) {
  if (!(tolower(word_text[k]) in be)) return 0
  for (j = k + 1; j <= words && j <= k + 3; j++) {
    if (clause_end[j - 1]) return 0
    w = tolower(word_text[j])
    if (w in skip) continue
    return participle_en(j) ? flag(k, j) : 0
  }
  return 0
}

function passive_nl(k,    j, w, is_worden, clause_ends) {
  w = tolower(word_text[k]); is_worden = w in worden
  if (!is_worden && !(w in zijn)) return 0
  # The participle at the end of a subordinate clause, before the verb.
  clause_ends = clause_end[k] || k == words
  if (k > 1 && clause_ends && !clause_end[k - 1] && participle_nl(k - 1, is_worden)) return flag(k - 1, k)
  for (j = k + 1; j <= words && j <= k + 8; j++) {
    if (clause_end[j - 1]) return 0
    if (!is_worden && !(clause_end[j] || j == words)) continue
    if (participle_nl(j, is_worden)) return flag(k, j)
  }
  return 0
}

function sentence(    k, last) {
  for (k = 1; k <= words; k++) {
    last = language == "nl" ? passive_nl(k) : passive_en(k)
    if (last > k) k = last
  }
}

END {
  if (language != "en" && language != "nl") exit
  prepare()
  sentences()
}
'
