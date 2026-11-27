// Add Comment: the Markdown range of the editor's selection, so the app
// can anchor a comment to it. See docs/comments-design.md and
// CommentSession.swift.
import { markdownPositions } from './findings.js'

// The Markdown range of the document range from..to, with `map` from
// `markdownPositions`. The start is the offset of the first selected
// character and the end follows the last one, so a selection that ends a
// link does not take in its target. Returns null when the map has no
// offset for some selected character, as when the Markdown has the text
// in another form.
export function markdownRange(map, from, to, length) {
  const { markdown, positions } = map
  let start = Infinity, end = -Infinity, count = 0
  for (let index = 0; index < positions.length; index += 1) {
    if (positions[index] < from || positions[index] >= to) continue
    start = Math.min(start, markdown[index])
    end = Math.max(end, markdown[index] + 1)
    count += 1
  }
  if (!count || count !== length) return null
  return { from: start, to: end }
}

// The selection of a Milkdown state for a comment: { from, to } in
// `text`, or { quote } when the map cannot place it, or { refused: true }
// for an empty selection or a selection of a node or of table cells.
export function commentSelection(state, text, blockText, isCellSelection) {
  const { selection } = state
  if (selection.empty || selection.node || isCellSelection(selection)) return { refused: true }
  const quote = state.doc.textBetween(selection.from, selection.to, '\n', '')
  if (!quote.trim()) return { refused: true }
  const length = state.doc.textBetween(selection.from, selection.to, '', '').length
  const range = markdownRange(markdownPositions(state.doc, text, blockText), selection.from, selection.to, length)
  return range ?? { quote }
}
