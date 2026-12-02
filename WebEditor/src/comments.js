// Add Comment: the Markdown range of the editor's selection, so the app
// can anchor a comment to it. See docs/comments-design.md and
// CommentSession.swift.
import { markdownPositions } from './findings.js'

// The Markdown range of the document range from..to, with `map` from
// `markdownPositions`. The start is the offset of the first selected
// character and the end follows the last one, so a selection that ends a
// link does not take in its target. Returns null when the map has no
// offset for some selected character, as when the Markdown has the text
// in another form: the number of mapped characters must equal `length`,
// the number of selected characters.
export function markdownRange(map, from, to, length) {
  const span = markdownSpan(map, from, to)
  if (!span || span.count !== length) return null
  return { from: span.from, to: span.to }
}

// The Markdown offsets of the mapped characters between document
// positions from..to: { from, to, count }, or null when there are none.
export function markdownSpan(map, from, to) {
  const { markdown, positions } = map
  let start = Infinity, end = -Infinity, count = 0
  for (let index = 0; index < positions.length; index += 1) {
    if (positions[index] < from || positions[index] >= to) continue
    start = Math.min(start, markdown[index])
    end = Math.max(end, markdown[index] + 1)
    count += 1
  }
  return count ? { from: start, to: end, count } : null
}

// The selection of a Milkdown state for a comment: { from, to } in
// `text`; or { quote, scope } when the map cannot place it, where scope
// is the Markdown range of the selection's blocks, in which the app looks
// for the quote; or { refused: true } for an empty selection or a
// selection of a node or of table cells.
export function commentSelection(state, text, blockText, isCellSelection) {
  const { selection } = state
  if (selection.empty || selection.node || isCellSelection(selection)) return { refused: true }
  const quote = state.doc.textBetween(selection.from, selection.to, '\n', '')
  if (!quote.trim()) return { refused: true }
  const length = state.doc.textBetween(selection.from, selection.to, '', '').length
  const map = markdownPositions(state.doc, text, blockText)
  const range = markdownRange(map, selection.from, selection.to, length)
  if (range) return range
  const blocks = markdownSpan(map, selection.$from.start(), selection.$to.end())
  return blocks ? { quote, scope: { from: blocks.from, to: blocks.to } } : { quote }
}
