// The findings of the checkers of the Checks window: underlines with the
// message on hover, in both editors, which the findings panel lists and
// fixes (see FindingsPanel.swift). A checker reads the document's text
// and names lines and columns in it; see CheckerScripts.swift. The source
// editor shows that text itself. Milkdown shows a document that it writes
// as Markdown, so the findings go from the Markdown back to the document.
//
// Lines count from 1. Columns count characters (Unicode code points) from
// 1. A finding without an end column underlines the word at its column.
import { DOMSerializer, Slice } from '@milkdown/kit/prose/model'
import { Plugin, PluginKey } from '@milkdown/kit/prose/state'
import { Decoration as ProseDecoration, DecorationSet as ProseDecorationSet } from '@milkdown/kit/prose/view'
import { StateEffect, StateField } from '@codemirror/state'
import { Decoration, EditorView, WidgetType } from '@codemirror/view'

// 'review' marks the quotes of review comments; see ReviewSession.swift.
// 'comment' marks the text of the writer's comments; see CommentSession.swift.
export const severities = ['error', 'warning', 'note', 'review', 'comment']
const severityOf = value => severities.includes(value) ? value : 'warning'

// What the hover shows: the message and the checker's name.
export const findingTitle = (message, name) => name ? `${message} (${name})` : message

// MARK: Lines and columns

// The offsets where the lines of a text start.
export function lineStarts(text) {
  const starts = [0]
  for (let index = text.indexOf('\n'); index >= 0; index = text.indexOf('\n', index + 1)) starts.push(index + 1)
  return starts
}

// The end of a line, before its line break.
function lineEnd(text, starts, line) {
  let end = line + 1 < starts.length ? starts[line + 1] - 1 : text.length
  if (end > starts[line] && text[end - 1] === '\r') end -= 1
  return end
}

// The offset of a column in a line, or null past the end of the line. The
// column after the last character is the end of the line.
function columnOffset(text, starts, line, column) {
  const end = lineEnd(text, starts, line)
  let offset = starts[line]
  for (let count = 1; count < column; count += 1) {
    if (offset >= end) return null
    offset += text.codePointAt(offset) > 0xffff ? 2 : 1
  }
  return offset
}

const wordCharacter = /[\p{L}\p{N}\p{M}_'’-]/u

// The range of text offsets that a finding underlines, or null when it
// names a place that the text does not have.
export function findingRange(text, starts, finding) {
  const line = Number(finding.line) - 1
  const column = Math.max(1, Number(finding.column) || 1)
  if (!Number.isInteger(line) || line < 0 || line >= starts.length) return null
  const from = columnOffset(text, starts, line, column)
  if (from === null) return null
  const end = lineEnd(text, starts, line)
  let to
  if (Number.isInteger(finding.endColumn)) {
    const endLine = Math.min(starts.length - 1, Math.max(line, (finding.endLine ?? finding.line) - 1))
    const last = columnOffset(text, starts, endLine, finding.endColumn)
    const lastEnd = lineEnd(text, starts, endLine)
    // The end column belongs to the finding.
    to = last === null ? lastEnd : Math.min(lastEnd, last + (text.codePointAt(last) > 0xffff ? 2 : 1))
  } else {
    to = from
    while (to < end && wordCharacter.test(String.fromCodePoint(text.codePointAt(to)))) to += text.codePointAt(to) > 0xffff ? 2 : 1
    if (to === from && from < end) to = from + (text.codePointAt(from) > 0xffff ? 2 : 1)
  }
  return to > from ? { from, to } : null
}

// What a finding keeps besides its place: the id that the findings panel
// uses, and for Vale its rule, the text it matched and the fixes.
function findingDetails(finding) {
  const details = {}
  if (typeof finding.id === 'string') details.id = finding.id
  if (typeof finding.rule === 'string') details.rule = finding.rule
  if (typeof finding.match === 'string') details.match = finding.match
  if (Array.isArray(finding.fixes)) details.fixes = finding.fixes.filter(fix => typeof fix === 'string')
  if (typeof finding.suggestion === 'string') details.suggestion = finding.suggestion
  return details
}

// The findings with their ranges in the text, in text order. `findings`
// come from the app: { line, column, endLine?, endColumn?, severity,
// message, id?, rule?, match?, fixes? }.
export function textRanges(text, findings) {
  const starts = lineStarts(text)
  const ranges = []
  for (const finding of findings ?? []) {
    if (typeof finding?.message !== 'string' || !finding.message) continue
    const range = findingRange(text, starts, finding)
    if (range) ranges.push({ ...range, severity: severityOf(finding.severity), message: finding.message, ...findingDetails(finding) })
  }
  return ranges.sort((a, b) => a.from - b.from || a.to - b.to)
}

// MARK: Markdown to document

// The positions of a Milkdown document's characters in its Markdown, so a
// range in the Markdown can find its place in the document. `blockText`
// gives the Markdown of one top-level block as the editor writes it.
//
// Each top-level block is found in the Markdown in order. In a block, each
// text node's text is found after the previous one, skipping the Markdown
// around it, such as `**`, `](target)` and escapes. Blocks that are not
// found share the Markdown between the blocks that are.
export function markdownPositions(doc, text, blockText) {
  const markdown = []
  const positions = []
  let cursor = 0
  let pending = []
  const add = (offset, position) => { markdown.push(offset); positions.push(position) }

  // Matches the text nodes of `blocks` in the Markdown from `start` to `end`.
  function mapBlocks(blocks, start, end) {
    let at = start
    const skip = (pattern) => {
      pattern.lastIndex = at
      const match = pattern.exec(text)
      if (match && match.index === at && match.index + match[0].length <= end) at += match[0].length
    }
    const mapText = (value, position) => {
      const exact = text.indexOf(value, at)
      if (exact >= 0 && exact + value.length <= end && exact - at <= 64) {
        for (let index = 0; index < value.length; index += 1) add(exact + index, position + index)
        at = exact + value.length
        return
      }
      // Escapes and other Markdown between the characters.
      for (let index = 0; index < value.length; index += 1) {
        const found = text.indexOf(value[index], at)
        if (found < 0 || found >= end || found - at > 12) continue
        add(found, position + index)
        at = found + 1
      }
    }
    const walk = (node, position) => {
      if (!node.isTextblock) {
        node.forEach((child, offset) => walk(child, position + 1 + offset))
        return
      }
      node.forEach((child, offset, index) => {
        const childPosition = position + 1 + offset
        if (child.isText) {
          mapText(child.text, childPosition)
          // A link's target follows its text.
          const link = child.marks.find(mark => mark.type.name === 'link')
          const next = index + 1 < node.childCount ? node.child(index + 1) : null
          if (link && !(next && link.isInSet(next.marks))) skip(/\]\((?:<[^>\n]*>|[^)\s]*)(?:\s+(?:"[^"\n]*"|'[^'\n]*'))?\)/y)
        } else if (child.type.name === 'image') {
          skip(/!\[[^\]\n]*\]\([^)\n]*\)/y)
        }
      })
    }
    for (const { node, position } of blocks) walk(node, position)
  }

  doc.forEach((node, offset) => {
    const block = { node, position: offset }
    let own = ''
    try { own = blockText(node).replace(/\n+$/, '') } catch { own = '' }
    const index = own ? text.indexOf(own, cursor) : -1
    if (index < 0) {
      pending.push(block)
      return
    }
    if (pending.length) mapBlocks(pending, cursor, index)
    mapBlocks([block], index, index + own.length)
    pending = []
    cursor = index + own.length
  })
  if (pending.length) mapBlocks(pending, cursor, text.length)
  return { markdown, positions }
}

// The document range of a Markdown range, or null when no character of
// the document is in it, as for a range in a heading's `#`.
export function documentRange(map, from, to) {
  const { markdown, positions } = map
  let low = 0, high = markdown.length
  while (low < high) {
    const middle = (low + high) >> 1
    if (markdown[middle] < from) low = middle + 1
    else high = middle
  }
  const first = low
  if (first >= markdown.length || markdown[first] >= to) return null
  low = first; high = markdown.length
  while (low < high) {
    const middle = (low + high) >> 1
    if (markdown[middle] < to) low = middle + 1
    else high = middle
  }
  const last = low - 1
  const start = positions[first], end = positions[last] + 1
  return end > start ? { from: start, to: end } : null
}

// The findings with their ranges in a Milkdown document. Findings in the
// nodes that `isExcluded` names, such as diagram blocks, which show a
// diagram rather than their text, are left out.
export function documentRanges(doc, text, findings, blockText, isExcluded = () => false) {
  const map = markdownPositions(doc, text, blockText)
  const ranges = []
  for (const range of textRanges(text, findings)) {
    const mapped = documentRange(map, range.from, range.to)
    if (!mapped) continue
    const $from = doc.resolve(mapped.from)
    let excluded = false
    for (let depth = $from.depth; depth > 0 && !excluded; depth -= 1) excluded = isExcluded($from.node(depth))
    if (!excluded) ranges.push({ ...range, ...mapped })
  }
  return ranges
}

// MARK: Next and previous finding

// The finding after (direction 1) or before (-1) the selection, from the
// other end of the document when there is none. A finding that starts at
// the cursor counts as after it. `ranges` are in order.
export function adjacentFinding(ranges, selection, direction) {
  if (!ranges.length) return null
  if (direction < 0) return ranges.findLast(range => range.from < selection.from) ?? ranges[ranges.length - 1]
  const empty = selection.from === selection.to
  return ranges.find(range => empty ? range.from >= selection.from : range.from > selection.from) ?? ranges[0]
}

// MARK: Fixes

// The changes that fix findings, last first, so earlier ranges stay where
// they are. `found` are the findings that an editor shows, with `text`,
// the text of their range. `edits` come from the app: { id, text,
// expected, markdown, source }. A finding is fixed only when its range
// still holds the text that the checker reported, so a fix touches nothing
// else. The text of an edit with `markdown` is Markdown, as a reviewer
// writes it, and `source` is the Markdown that it replaces.
export function fixChanges(found, edits) {
  const byId = new Map(found.filter(finding => finding.id).map(finding => [finding.id, finding]))
  const changes = []
  const taken = []
  for (const edit of edits ?? []) {
    const finding = byId.get(edit?.id)
    if (!finding || typeof edit.text !== 'string') continue
    if (typeof edit.expected === 'string' && finding.text !== edit.expected) continue
    // Two fixes for the same text would overlap.
    if (taken.some(range => finding.from < range.to && range.from < finding.to)) continue
    taken.push(finding)
    changes.push({ id: finding.id, from: finding.from, to: finding.to, insert: edit.text, ...(edit.markdown === true ? { markdown: true } : {}), ...(typeof edit.source === 'string' && edit.source.trim() ? { source: edit.source } : {}) })
  }
  return changes.sort((a, b) => b.from - a.from)
}

// MARK: Suggested edits

// A finding with a `suggestion` shows as a tracked change, as in a word
// processor: its text is struck through, and the text that would replace
// it follows, with buttons to accept or reject it. The document does not
// change until the writer accepts. See ReviewSession.swift.

// What Accept and Reject do: the page sets `choose(id, action)`, where
// `action` is 'accept' or 'reject'. `strings` names the buttons.
export const suggestedEdits = { choose: null, strings: { accept: 'Accept', reject: 'Reject' } }

const hasSuggestion = range => typeof range.suggestion === 'string'
const findingClass = range => `finding finding-${range.severity}${hasSuggestion(range) ? ' finding-deleted' : ''}`

// The content of Markdown text in Milkdown: `inline` for text that stays
// in its paragraph, or `blocks` for more than one block. Null when the
// text does not parse.
export function markdownContent(parse, text) {
  let parsed = null
  try { parsed = parse(text) } catch { return null }
  if (!parsed || typeof parsed === 'string' || !parsed.childCount) return null
  const single = parsed.childCount === 1 && parsed.firstChild.type.name === 'paragraph'
  return single ? { inline: parsed.firstChild.content } : { blocks: parsed.content }
}

// The suggested text and its buttons, after the text that it replaces.
// `render` gives the nodes that show the text, or null for the text itself.
function suggestionElement(id, text, render) {
  const element = document.createElement('span')
  element.className = 'suggested-edit'
  element.contentEditable = 'false'
  if (text) {
    const inserted = document.createElement('ins')
    inserted.className = 'suggested-text'
    const nodes = render?.(text)
    if (nodes) inserted.append(nodes)
    else inserted.textContent = text
    element.append(inserted)
  }
  for (const [action, symbol] of [['accept', '✓'], ['reject', '✕']]) {
    const button = document.createElement('button')
    button.type = 'button'
    button.className = `suggestion-button suggestion-${action}`
    button.textContent = symbol
    button.title = suggestedEdits.strings[action] ?? action
    button.setAttribute('aria-label', button.title)
    // The editor keeps its selection and focus.
    button.addEventListener('mousedown', event => event.preventDefault())
    button.addEventListener('click', (event) => {
      event.preventDefault()
      suggestedEdits.choose?.(id, action)
    })
    element.append(button)
  }
  return element
}

// MARK: Milkdown

export const findingsKey = new PluginKey('checkerFindings')

// Shows a suggestion's Markdown as Milkdown shows it once accepted.
function renderSuggestion(schema, parse, text) {
  const content = parse && markdownContent(parse, text)
  if (!content) return null
  return DOMSerializer.fromSchema(schema).serializeFragment(content.inline ?? content.blocks)
}

// A finding's decorations: its mark, and the widget of its suggestion.
// `parse` reads Markdown into a document.
function proseDecorations(range, checker, name, schema, parse) {
  const mark = ProseDecoration.inline(range.from, range.to, {
    class: findingClass(range),
    title: findingTitle(range.message, name),
  }, { checker, name, severity: range.severity, message: range.message, id: range.id, rule: range.rule, match: range.match, fixes: range.fixes, suggestion: range.suggestion })
  if (!hasSuggestion(range)) return [mark]
  const widget = ProseDecoration.widget(range.to, () => suggestionElement(range.id, range.suggestion, text => renderSuggestion(schema, parse, text)), {
    side: 1, key: `suggestion:${range.id}:${range.suggestion}`, ignoreSelection: true, stopEvent: () => true,
    checker, id: range.id, widget: true,
  })
  return [mark, widget]
}

// Keeps the findings of each checker as decorations that move with edits.
// The revision changes with each change of the document, so findings for
// an older text are not shown. Transactions set them with meta values:
// { set: checker, name, ranges }, { keep: [checker] } or { remove: [id] }.
// `parse()` gives Milkdown's Markdown parser, which shows suggestions.
export function findingsPlugin(parse = () => null) {
  return new Plugin({
    key: findingsKey,
    state: {
      init: () => ({ revision: 0, decorations: ProseDecorationSet.empty }),
      apply(transaction, value, _old, state) {
        let { revision, decorations } = value
        if (transaction.docChanged) {
          revision += 1
          decorations = decorations.map(transaction.mapping, transaction.doc)
        }
        const meta = transaction.getMeta(findingsKey)
        if (meta?.set) {
          decorations = decorations.remove(decorations.find(undefined, undefined, spec => spec.checker === meta.set))
          decorations = decorations.add(state.doc, meta.ranges.flatMap(range => proseDecorations(range, meta.set, meta.name, state.schema, parse())))
        }
        if (meta?.keep) {
          const keep = new Set(meta.keep)
          decorations = decorations.remove(decorations.find(undefined, undefined, spec => !keep.has(spec.checker)))
        }
        if (meta?.remove) {
          const remove = new Set(meta.remove)
          decorations = decorations.remove(decorations.find(undefined, undefined, spec => remove.has(spec.id)))
        }
        return revision === value.revision && decorations === value.decorations ? value : { revision, decorations }
      },
    },
    props: { decorations: state => findingsKey.getState(state)?.decorations },
  })
}

const findingOf = (from, to, spec) => ({
  from, to, checker: spec.checker, name: spec.name, severity: spec.severity, message: spec.message,
  id: spec.id, rule: spec.rule, match: spec.match, fixes: spec.fixes, suggestion: spec.suggestion,
})

// The findings that a Milkdown state shows, in document order.
export function proseFindings(state) {
  const decorations = findingsKey.getState(state)?.decorations ?? ProseDecorationSet.empty
  return decorations.find(undefined, undefined, spec => !spec.widget).map(({ from, to, spec }) => findingOf(from, to, spec))
    .sort((a, b) => a.from - b.from || a.to - b.to)
}

// Finds Markdown in a block's Markdown with any white space between its
// words and around the `|` of table cells, because the editor writes a
// table's padding in its own way.
function sourcePattern(source) {
  const words = source.trim().split(/\s+/).map(word => word.replace(/[.*+?^${}()|[\]\\]/g, '\\$&'))
  let pattern = words[0]
  for (let index = 1; index < words.length; index += 1) {
    pattern += (words[index] === '\\|' || words[index - 1] === '\\|' ? '\\s*' : '\\s+') + words[index]
  }
  return new RegExp(pattern, 'g')
}

// The fixes of one top-level block as one change of the block's Markdown:
// each fix replaces its `source` there, and the block is read again. So a
// suggestion can add a table row or a list item, which is not text in a
// cell or an item. `serialize` writes a block as Markdown. Null when a fix
// has no `source`, its source is not in the block's Markdown, or the
// result does not parse; the fixes then go in as text.
function blockSourceChange(doc, index, changes, parse, serialize) {
  if (!parse || !serialize || changes.some(change => !change.markdown || !change.source)) return null
  const block = doc.child(index)
  let start = 0
  for (let before = 0; before < index; before += 1) start += doc.child(before).nodeSize
  let markdown = ''
  try { markdown = serialize(block).replace(/\n+$/, '') } catch { return null }
  const edits = []
  for (const change of changes) {
    const matches = [...markdown.matchAll(sourcePattern(change.source))]
    if (!matches.length) return null
    // Of the same words twice in a block, the ones nearest to the finding.
    const expected = (change.from - start) / block.nodeSize * markdown.length
    const match = matches.reduce((best, item) => Math.abs(item.index - expected) < Math.abs(best.index - expected) ? item : best)
    edits.push({ from: match.index, to: match.index + match[0].length, insert: change.insert })
  }
  edits.sort((a, b) => b.from - a.from)
  if (edits.some((edit, at) => at > 0 && edit.to > edits[at - 1].from)) return null
  for (const edit of edits) markdown = markdown.slice(0, edit.from) + edit.insert + markdown.slice(edit.to)
  let parsed = null
  try { parsed = parse(markdown) } catch { return null }
  if (!parsed || typeof parsed === 'string') return null
  return { from: start, to: start + block.nodeSize, content: parsed.content }
}

// The transaction that fixes findings in Milkdown, or null when none can
// be fixed. Each fix replaces the text of its range and keeps its marks;
// the fixed findings go. A Markdown fix goes in as `parse` reads it: with
// its own marks, and as blocks of their own when it has more than one.
// With `serialize`, which writes a block as Markdown, a Markdown fix
// changes the Markdown of its block; see `blockSourceChange`.
export function proseFixTransaction(state, edits, parse, serialize) {
  const found = proseFindings(state).map(finding => ({ ...finding, text: state.doc.textBetween(finding.from, finding.to) }))
  const changes = fixChanges(found, edits)
  if (!changes.length) return null
  const { tr } = state
  // The changes of each top-level block, from the end of the document.
  const groups = new Map()
  for (const change of changes) {
    const index = state.doc.resolve(change.from).index(0)
    const whole = state.doc.resolve(change.to).index(0) === index && state.doc.resolve(change.from).depth > 0
    const key = whole ? index : `${index}:${change.from}`
    if (!groups.has(key)) groups.set(key, { index, whole, changes: [] })
    groups.get(key).changes.push(change)
  }
  for (const group of groups.values()) {
    const block = group.whole ? blockSourceChange(state.doc, group.index, group.changes, parse, serialize) : null
    if (block) {
      tr.replaceWith(block.from, block.to, block.content)
      continue
    }
    for (const change of group.changes) {
      const content = change.markdown && parse ? markdownContent(parse, change.insert) : null
      const plain = content?.inline?.childCount === 1 && content.inline.firstChild.isText && !content.inline.firstChild.marks.length
      if (!change.insert) tr.delete(change.from, change.to)
      else if (!content || plain) tr.insertText(plain ? content.inline.firstChild.text : change.insert, change.from, change.to)
      else if (content.inline) tr.replaceWith(change.from, change.to, content.inline)
      else tr.replaceRange(change.from, change.to, Slice.maxOpen(content.blocks))
    }
  }
  return tr.setMeta(findingsKey, { remove: changes.map(change => change.id) })
}

// MARK: Source editor

export const setSourceFindings = StateEffect.define()
export const keepSourceFindings = StateEffect.define()
export const removeSourceFindings = StateEffect.define()

class SuggestionWidget extends WidgetType {
  constructor(id, text) {
    super()
    this.id = id
    this.text = text
  }

  eq(other) { return other.id === this.id && other.text === this.text }
  toDOM() { return suggestionElement(this.id, this.text) }
  ignoreEvent() { return true }
}

// A finding's decorations: its mark, and the widget of its suggestion.
function sourceDecorations(range, checker, name) {
  const mark = Decoration.mark({
    class: findingClass(range),
    attributes: { title: findingTitle(range.message, name) },
    checker, name, severity: range.severity, message: range.message, id: range.id, rule: range.rule, match: range.match, fixes: range.fixes, suggestion: range.suggestion,
  }).range(range.from, range.to)
  if (!hasSuggestion(range)) return [mark]
  return [mark, Decoration.widget({ widget: new SuggestionWidget(range.id, range.suggestion), side: 1, checker, id: range.id, isWidget: true }).range(range.to)]
}

// The findings of the source editor, as marks that move with edits.
export const sourceFindingsField = StateField.define({
  create: () => Decoration.none,
  update(decorations, transaction) {
    decorations = decorations.map(transaction.changes)
    for (const effect of transaction.effects) {
      if (effect.is(setSourceFindings)) {
        const { checker, name, ranges } = effect.value
        decorations = decorations.update({
          filter: (_from, _to, value) => value.spec.checker !== checker,
          add: ranges.flatMap(range => sourceDecorations(range, checker, name)),
          sort: true,
        })
      } else if (effect.is(keepSourceFindings)) {
        const keep = new Set(effect.value)
        decorations = decorations.update({ filter: (_from, _to, value) => keep.has(value.spec.checker) })
      } else if (effect.is(removeSourceFindings)) {
        const remove = new Set(effect.value)
        decorations = decorations.update({ filter: (_from, _to, value) => !remove.has(value.spec.id) })
      }
    }
    return decorations
  },
  provide: field => EditorView.decorations.from(field),
})

// The findings that a CodeMirror state shows, in document order.
export function sourceFindings(state) {
  const found = []
  state.field(sourceFindingsField, false)?.between(0, state.doc.length, (from, to, value) => {
    if (!value.spec.isWidget) found.push(findingOf(from, to, value.spec))
  })
  return found
}

// The transaction spec that fixes findings in CodeMirror, or null.
export function sourceFixSpec(state, edits) {
  const found = sourceFindings(state).map(finding => ({ ...finding, text: state.sliceDoc(finding.from, finding.to) }))
  const changes = fixChanges(found, edits)
  if (!changes.length) return null
  return {
    changes: changes.map(({ from, to, insert }) => ({ from, to, insert })),
    effects: removeSourceFindings.of(changes.map(change => change.id)),
  }
}

// MARK: Revealing a finding

// A click in the findings panel selects its finding in the editor while
// the panel keeps the keyboard focus. The editor then draws the selection
// faintly or not at all, so the revealed finding gets a mark of its own
// that flashes briefly. The mark goes when the selection or the text
// changes. Reduce Motion turns the flash off; see style.css.

// How far to scroll so that the range from `top` to `bottom` shows between
// `viewTop` and `viewBottom`: 0 when all of it shows, or else the distance
// that puts it in the middle, as Xcode does for an issue that is off screen.
export function revealScroll(top, bottom, viewTop, viewBottom, margin = 10) {
  if (top >= viewTop + margin && bottom <= viewBottom - margin) return 0
  return (top + bottom) / 2 - (viewTop + viewBottom) / 2
}

// Each reveal flashes again: the class alternates, so the animation restarts.
let reveals = 0
const revealedClass = () => `finding-revealed finding-flash-${reveals % 2}`

export const revealedKey = new PluginKey('revealedFinding')

// Milkdown: the mark of the revealed finding, { from, to, className } or null.
export function revealedFindingPlugin() {
  return new Plugin({
    key: revealedKey,
    state: {
      init: () => null,
      apply(transaction, value, _old, state) {
        const meta = transaction.getMeta(revealedKey)
        if (meta !== undefined) return meta
        if (!value || transaction.docChanged) return null
        const { from, to } = state.selection
        return from === value.from && to === value.to ? value : null
      },
    },
    props: {
      decorations(state) {
        const value = revealedKey.getState(state)
        return value ? ProseDecorationSet.create(state.doc, [ProseDecoration.inline(value.from, value.to, { class: value.className })]) : null
      },
    },
  })
}

// A finding that an editor shows: `target` is its id or the finding.
const shownFinding = (found, target) => typeof target === 'string' ? found.find(item => item.id === target) ?? null : target ?? null

// The finding and the transaction that selects and marks it, or null when
// Milkdown does not show it. `target` is the finding's id or the finding.
// `select` makes the selection, so this file needs no TextSelection.
export function proseRevealTransaction(state, target, select) {
  const finding = shownFinding(proseFindings(state), target)
  if (!finding) return null
  reveals += 1
  const transaction = select(state.tr, finding.from, finding.to)
    .setMeta(revealedKey, { from: finding.from, to: finding.to, className: revealedClass() })
  return { finding, transaction }
}

export const setRevealedFinding = StateEffect.define()

// The source editor: the mark of the revealed finding.
export const revealedFindingField = StateField.define({
  create: () => null,
  update(value, transaction) {
    for (const effect of transaction.effects) if (effect.is(setRevealedFinding)) return effect.value
    if (!value || transaction.docChanged) return null
    const { from, to } = transaction.state.selection.main
    return from === value.from && to === value.to ? value : null
  },
  provide: field => EditorView.decorations.from(field, value => value
    ? Decoration.set([Decoration.mark({ class: value.className }).range(value.from, value.to)])
    : Decoration.none),
})

// The finding and the transaction spec that selects and marks it in the
// source editor, or null. `target` is the finding's id or the finding.
export function sourceRevealSpec(state, target) {
  const finding = shownFinding(sourceFindings(state), target)
  if (!finding) return null
  reveals += 1
  return {
    finding,
    spec: {
      selection: { anchor: finding.from, head: finding.to },
      effects: setRevealedFinding.of({ from: finding.from, to: finding.to, className: revealedClass() }),
      userEvent: 'select.finding',
    },
  }
}
