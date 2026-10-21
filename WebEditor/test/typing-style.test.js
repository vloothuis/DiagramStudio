import assert from 'node:assert/strict'
import test from 'node:test'
import { Schema } from '@milkdown/kit/prose/model'
import { EditorState, TextSelection } from '@milkdown/kit/prose/state'
import { toggleMark } from '@milkdown/kit/prose/commands'
import { typingStylePlugin } from '../src/typing-style.js'

const schema = new Schema({
  nodes: { doc: { content: 'paragraph+' }, paragraph: { content: 'text*' }, text: {} },
  marks: { strong: {} },
})

// "hello world" with the cursor after "hel" and bold turned on, as ⌘B does.
function boldAtCursor() {
  const doc = schema.node('doc', null, [schema.node('paragraph', null, schema.text('hello world'))])
  let state = EditorState.create({ doc, plugins: [typingStylePlugin()] })
  state = state.apply(state.tr.setSelection(TextSelection.create(doc, 4)))
  toggleMark(schema.marks.strong)(state, tr => { state = state.apply(tr) })
  return state
}

const bold = state => (state.storedMarks || []).some(mark => mark.type === schema.marks.strong)

test('⌘B with no selection sets the typing style, not the word', () => {
  const state = boldAtCursor()
  assert.ok(bold(state))
  assert.equal(state.doc.rangeHasMark(0, state.doc.content.size, schema.marks.strong), false)
})

test('the typing style stays when the same cursor is set again', () => {
  let state = boldAtCursor()
  state = state.apply(state.tr.setSelection(TextSelection.create(state.doc, 4)))
  assert.ok(bold(state))
  state = state.apply(state.tr.insertText('XY'))
  assert.ok(state.doc.rangeHasMark(4, 6, schema.marks.strong))
  assert.equal(state.doc.rangeHasMark(6, 8, schema.marks.strong), false)
})

test('the typing style ends when the cursor moves', () => {
  let state = boldAtCursor()
  state = state.apply(state.tr.setSelection(TextSelection.create(state.doc, 2)))
  assert.equal(bold(state), false)
})

test('⌘B again turns the typing style off', () => {
  let state = boldAtCursor()
  toggleMark(schema.marks.strong)(state, tr => { state = state.apply(tr) })
  assert.equal(bold(state), false)
  state = state.apply(state.tr.insertText('X'))
  assert.equal(state.doc.rangeHasMark(0, state.doc.content.size, schema.marks.strong), false)
})
