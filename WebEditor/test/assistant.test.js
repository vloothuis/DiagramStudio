import assert from 'node:assert/strict'
import test from 'node:test'
import { EditorState as ProseState, TextSelection } from '@milkdown/kit/prose/state'
import { EditorState } from '@codemirror/state'
import { atParagraphEnd, ghostInsertText, ghostTextInput, ghostTextKey, ghostTextPlugin, occurrenceNear, proseContext, proseReplacement, sourceContext, sourceReplacement } from '../src/assistant.js'
import { milkdown } from './milkdown-headless.js'

const { parse } = await milkdown()

// A Milkdown state of Markdown, with the selection from the first `from`
// text to the end of the first `to` text, or a cursor at the end of `from`.
function state(markdown, from, to, plugins = []) {
  const doc = parse(markdown)
  let start = 0, end = 0
  doc.descendants((node, position) => {
    if (!node.isText) return
    const index = node.text.indexOf(from)
    if (index >= 0 && !start) {
      start = position + index
      end = to === undefined ? start + from.length : 0
    }
    if (to !== undefined && !end) {
      const toIndex = node.text.indexOf(to)
      if (toIndex >= 0) end = position + toIndex + to.length
    }
  })
  const base = ProseState.create({ doc, plugins })
  return base.apply(base.tr.setSelection(TextSelection.create(doc, start, end)))
}

test('finds the paragraph around a selection, with its offsets', () => {
  const current = state('First paragraph.\n\nA **bold** word here.\n', 'word')
  const context = proseContext(current.doc, current.selection.from, current.selection.to)
  assert.equal(context.paragraph, 'A bold word here.')
  assert.equal(context.text, 'word')
  assert.equal(context.paragraph.slice(context.from, context.to), 'word')
})

test('gives no context for a selection over two paragraphs', () => {
  const current = state('One here.\n\nTwo there.\n', 'here', 'there')
  assert.equal(proseContext(current.doc, current.selection.from, current.selection.to), null)
})

test('picks the occurrence that holds the range, or the nearest', () => {
  assert.equal(occurrenceNear('a cat and a cat', 'cat', 12, 15), 12)
  assert.equal(occurrenceNear('a cat and a cat', 'cat', 7), 2)
  assert.equal(occurrenceNear('a dog', 'cat', 0), -1)
})

test('replaces text in the paragraph and keeps the marks at its start', () => {
  const current = state('Use the **fast** path now.\n', 'fast')
  const transaction = proseReplacement(current, current.selection.from, current.selection.to, 'fast', 'quick')
  const next = current.apply(transaction)
  assert.equal(next.doc.textContent, 'Use the quick path now.')
  let bold = ''
  next.doc.descendants(node => { if (node.isText && node.marks.length) bold += node.text })
  assert.equal(bold, 'quick')
  assert.equal(next.doc.textBetween(next.selection.from, next.selection.to), 'quick')
})

test('replaces a whole sentence around a finding', () => {
  const current = state('It was done by the team. Then we left.\n', 'done')
  const transaction = proseReplacement(current, current.selection.from, current.selection.to, 'It was done by the team.', 'The team did it.')
  assert.equal(current.apply(transaction).doc.textContent, 'The team did it. Then we left.')
})

test('replaces nothing when the paragraph changed', () => {
  const current = state('Some text here.\n', 'text')
  assert.equal(proseReplacement(current, current.selection.from, current.selection.to, 'missing', 'x'), null)
})

test('finds and replaces in a line of the source editor', () => {
  const source = EditorState.create({ doc: 'first line\nA -> B : call\n', selection: { anchor: 13, head: 14 } })
  const context = sourceContext(source, 13, 14)
  assert.equal(context.paragraph, 'A -> B : call')
  assert.equal(context.text, '-')
  const spec = sourceReplacement(source, 11, 24, 'call', 'request')
  assert.equal(source.update(spec).state.sliceDoc(), 'first line\nA -> B : request\n')
})

test('gives the text around the cursor for ghost text', () => {
  const current = state('Earlier text.\n\nWe start with\n', 'with')
  const cursor = current.apply(current.tr.setSelection(TextSelection.create(current.doc, current.selection.to)))
  const input = ghostTextInput(cursor)
  assert.equal(input.before, 'Earlier text.\nWe start with')
  assert.equal(input.after, '')
  assert.equal(ghostTextInput(current), null)
})

test('asks for ghost text only at the end of a paragraph with text', () => {
  const current = state('This paragraph has enough text in it\n', 'it')
  const end = current.apply(current.tr.setSelection(TextSelection.create(current.doc, current.selection.to)))
  assert.equal(atParagraphEnd(end), true)
  const middle = current.apply(current.tr.setSelection(TextSelection.create(current.doc, 3)))
  assert.equal(atParagraphEnd(middle), false)
})

test('puts a space before accepted ghost text after a word', () => {
  const current = state('We start with\n', 'with')
  const end = current.apply(current.tr.setSelection(TextSelection.create(current.doc, current.selection.to)))
  assert.equal(ghostInsertText(end, 'the setup'), ' the setup')
  assert.equal(ghostInsertText(end, ', then'), ', then')
})

test('removes ghost text when the document or the selection changes', () => {
  const plugin = ghostTextPlugin({ mode: () => 'tab', pauses: () => false, onPause: () => {}, accept: () => {} })
  const current = state('Some words\n', 'words', undefined, [plugin])
  const end = current.apply(current.tr.setSelection(TextSelection.create(current.doc, current.selection.to)))
  const shown = end.apply(end.tr.setMeta(ghostTextKey, { position: end.selection.head, text: 'and more' }))
  assert.deepEqual(ghostTextKey.getState(shown), { position: end.selection.head, text: 'and more' })
  assert.equal(ghostTextKey.getState(shown.apply(shown.tr.insertText('x'))), null)
  assert.equal(ghostTextKey.getState(shown.apply(shown.tr.setSelection(TextSelection.create(shown.doc, 1)))), null)
})
