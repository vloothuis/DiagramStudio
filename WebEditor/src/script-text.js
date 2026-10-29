// The text that a script from the Scripts menu reads, and the change that
// its output makes. A script reads the selection, or the whole document
// when nothing is selected, and its output replaces what it read. The app
// runs the script; see TextScripts.swift.
//
// The input reports where it is in the document: `firstLine` and
// `lastLine` count from 1 in the document's text. A selection that ends at
// the start of a line does not take in that line.
import { Slice } from '@milkdown/kit/prose/model'
import { Selection, TextSelection } from '@milkdown/kit/prose/state'
import { EditorSelection } from '@codemirror/state'

// The number of lines of a text. A line break at the end does not start
// another line, and an empty text has one line.
export function lineCount(text) {
  const breaks = (text.match(/\r\n|\r|\n/g) ?? []).length
  return Math.max(1, breaks + 1 - (/(\r\n|\r|\n)$/.test(text) ? 1 : 0))
}

// MARK: Source editor

// The input of a script in CodeMirror: the main selection, or the whole text.
export function sourceScriptInput(state) {
  const { from, to } = state.selection.main
  const text = state.sliceDoc()
  if (from === to) return { text, isSelection: false, firstLine: 1, lastLine: lineCount(text), from: 0, to: state.doc.length }
  const first = state.doc.lineAt(from)
  let last = state.doc.lineAt(to)
  if (to === last.from && to > from) last = state.doc.lineAt(to - 1)
  return { text: state.sliceDoc(from, to), isSelection: true, firstLine: first.number, lastLine: last.number, from, to }
}

// The transaction spec that puts a script's output in place of its input,
// or null when the output is the same. A selection stays on the new text.
export function sourceScriptChange(state, input, output) {
  if (output === input.text) return null
  const { from, to } = input
  const end = from + state.toText(output).length
  const selection = input.isSelection ? EditorSelection.single(from, end) : EditorSelection.cursor(Math.min(state.selection.main.head, end))
  return { changes: { from, to, insert: output }, selection, scrollIntoView: true }
}

// MARK: Markdown editor

// The document of Milkdown's schema with the given blocks.
const documentOf = (state, content) => state.schema.topNodeType.create(null, content)

// The Markdown of the top-level blocks before `index`, and the line where
// the block at `index` starts. Milkdown puts a blank line between blocks.
function blockStartLine(state, serialize, index) {
  if (index === 0) return 1
  const blocks = []
  for (let i = 0; i < index; i += 1) blocks.push(state.doc.child(i))
  return lineCount(serialize(documentOf(state, blocks))) + 2
}

// The input of a script in Milkdown. `markdown` is the document's text as
// the app has it. Nothing selected: the whole document. A selection in one
// paragraph or heading: its Markdown, or the plain text in a code block.
// A selection over more than one block: the whole blocks at the top level
// that it touches, such as a whole list or table.
export function markdownScriptInput(state, serialize, markdown) {
  const { selection, doc } = state
  const whole = { text: markdown, isSelection: false, firstLine: 1, lastLine: lineCount(markdown), mode: 'document', from: 0, to: doc.content.size }
  if (selection.empty || doc.childCount === 0) return whole
  const { $from, $to } = selection
  if ($from.sameParent($to) && $from.parent.isTextblock && $from.depth > 0) {
    const index = $from.index(0)
    const top = doc.child(index)
    const topStart = $from.before(1)
    const isCode = Boolean($from.parent.type.spec.code)
    const text = isCode
      ? doc.textBetween($from.pos, $to.pos)
      : serialize(documentOf(state, [state.schema.nodes.paragraph.create(null, $from.parent.content.cut($from.parentOffset, $to.parentOffset))]))
    let firstLine = blockStartLine(state, serialize, index)
    try {
      // The lines of the block before the selection.
      if (isCode) firstLine += 1 + (doc.textBetween($from.start(), $from.pos).match(/\n/g) ?? []).length
      else firstLine += lineCount(serialize(documentOf(state, [top.cut(0, $from.pos - topStart - 1)]))) - 1
    } catch { /* Milkdown cannot write some cut blocks; the block's first line stays. */ }
    return { text, isSelection: true, firstLine, lastLine: firstLine + lineCount(text) - 1, mode: isCode ? 'code' : 'inline', from: $from.pos, to: $to.pos }
  }
  const first = $from.index(0)
  const last = $to.depth > 0 ? $to.index(0) : Math.max(first, $to.index(0) - 1)
  if (first === 0 && last >= doc.childCount - 1) return { ...whole, isSelection: true }
  const blocks = []
  for (let i = first; i <= last; i += 1) blocks.push(doc.child(i))
  let from = 0
  for (let i = 0; i < first; i += 1) from += doc.child(i).nodeSize
  const to = from + blocks.reduce((size, block) => size + block.nodeSize, 0)
  const text = serialize(documentOf(state, blocks))
  const firstLine = blockStartLine(state, serialize, first)
  return { text, isSelection: true, firstLine, lastLine: firstLine + lineCount(text) - 1, mode: 'blocks', from, to }
}

// The transaction that puts a script's output in place of its input in
// Milkdown, or null when the document stays the same. `parse` reads
// Markdown into a document. Inline output joins the paragraph; output with
// more than one block splits it, as a paste does.
export function markdownScriptChange(state, input, output, parse) {
  if (output === input.text) return null
  const { tr } = state
  const { from, to } = input
  if (input.mode === 'code') {
    tr.replaceWith(from, to, output ? state.schema.text(output) : [])
    tr.setSelection(TextSelection.create(tr.doc, from, from + output.length))
  } else {
    const parsed = parse(output)
    if (!parsed || typeof parsed === 'string') return null
    if (input.mode === 'inline') {
      const single = parsed.childCount === 1 && parsed.firstChild.isTextblock ? parsed.firstChild : null
      if (single) tr.replaceWith(from, to, single.content)
      else tr.replaceRange(from, to, Slice.maxOpen(parsed.content))
      const end = tr.mapping.map(to, 1)
      tr.setSelection(TextSelection.between(tr.doc.resolve(from), tr.doc.resolve(Math.max(from, end))))
    } else {
      tr.replaceWith(from, to, parsed.content)
      const end = tr.mapping.map(to, 1)
      if (input.mode === 'document') tr.setSelection(Selection.near(tr.doc.resolve(Math.min(state.selection.from, tr.doc.content.size))))
      else tr.setSelection(TextSelection.between(tr.doc.resolve(from), tr.doc.resolve(Math.min(end, tr.doc.content.size)), -1))
    }
  }
  return tr.doc.eq(state.doc) ? null : tr.scrollIntoView()
}
