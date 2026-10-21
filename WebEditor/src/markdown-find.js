// Find and replace in the Markdown editor's ProseMirror document. The bar in
// find-bar.js calls these through the editor's adapter. `editor` is
// anything with `state` and `dispatch`, such as an EditorView.
import { closeHistory } from '@milkdown/kit/prose/history'
import { TextSelection } from '@milkdown/kit/prose/state'
import { SearchQuery, getSearchState, replaceAll, replaceNext, search, setSearchState } from 'prosemirror-search'
import { changeNameMeta } from './undo-history.js'

export { search as markdownSearch }

// Returns the ProseMirror query for a find bar query. Diagram fences are
// left out: the editor shows them as rendered diagrams, so a match there
// could be neither seen nor selected. `isHidden` tells whether a text block
// is such a fence. The inspector's source editor finds text in a diagram.
export function markdownQuery({ search, replace, caseSensitive, wholeWord }, isHidden = () => false) {
  return new SearchQuery({
    search,
    replace,
    caseSensitive,
    wholeWord,
    literal: true,
    filter: (state, result) => !isHidden(state.doc.resolve(result.from).parent),
  })
}

// Makes `query` the editor's query, which highlights its matches. An empty
// query removes the highlights.
export function setMarkdownQuery(editor, query) {
  editor.dispatch(setSearchState(editor.state.tr, query))
}

// The match after the selection, or before it when `direction` is -1. The
// search wraps around the document. `from` 'start' searches from the start
// of the selection, so a selected match is found again.
export function markdownMatch(state, query, direction, from) {
  if (!query.valid) return null
  const { from: start, to: end } = state.selection
  const size = state.doc.content.size
  if (direction > 0) {
    const position = from === 'start' ? start : end
    return query.findNext(state, position, size) ?? query.findNext(state, 0, position)
  }
  return query.findPrev(state, start, 0) ?? query.findPrev(state, size, end)
}

// Selects the next or previous match and scrolls to it. Returns whether
// there was one.
export function findInMarkdown(editor, query, direction, from) {
  const match = markdownMatch(editor.state, query, direction, from)
  if (!match) return false
  editor.dispatch(editor.state.tr.setSelection(TextSelection.create(editor.state.doc, match.from, match.to)).scrollIntoView())
  return true
}

// The matches of `query`, and the number of the selected one or 0.
export function markdownFindStatus(state, query, limit = 10000) {
  let count = 0
  let current = 0
  if (!query.valid) return { count, current }
  const { from, to } = state.selection
  for (let position = 0; count < limit;) {
    const match = query.findNext(state, position)
    if (!match) break
    count += 1
    if (match.from === from && match.to === to) current = count
    position = Math.max(match.to, position + 1)
  }
  return { count, current }
}

// A dispatch that makes a change its own undo step called `name`. The step
// does not join the change before it, nor the typing after it.
function isolatedDispatch(editor, name) {
  return (transaction) => {
    if (!transaction.docChanged) return editor.dispatch(transaction)
    editor.dispatch(closeHistory(transaction).setMeta(changeNameMeta, name))
    editor.dispatch(closeHistory(editor.state.tr))
  }
}

// Replaces the selected match and selects the next one, or selects the next
// match when none is selected. Uses the editor's query.
export function replaceInMarkdown(editor) {
  if (!getSearchState(editor.state)?.query.valid) return false
  return replaceNext(editor.state, isolatedDispatch(editor, 'Replace'))
}

// Replaces every match of the editor's query, as one undo step.
export function replaceAllInMarkdown(editor) {
  if (!getSearchState(editor.state)?.query.valid) return false
  return replaceAll(editor.state, isolatedDispatch(editor, 'Replace All'))
}
