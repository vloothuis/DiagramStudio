import assert from 'node:assert/strict'
import test from 'node:test'
import { EditorSelection, EditorState } from '@codemirror/state'
import { Schema } from '@milkdown/kit/prose/model'
import { EditorState as ProseState, TextSelection } from '@milkdown/kit/prose/state'
import { codeMirrorKill, codeMirrorYank, createKillRing, proseMirrorKill, proseMirrorKillBindings, proseMirrorYank } from '../src/kill-ring.js'

// A CodeMirror state with the cursor at the `|`.
function codeMirrorState(text) {
  const head = text.indexOf('|')
  return EditorState.create({ doc: text.slice(0, head) + text.slice(head + 1), selection: EditorSelection.cursor(head) })
}

const show = state => {
  const head = state.selection.main.head
  return state.sliceDoc(0, head) + '|' + state.sliceDoc(head)
}

test('CodeMirror ⌃K deletes to the end of the line', () => {
  const result = codeMirrorKill(codeMirrorState('one t|wo\nthree'))
  assert.equal(result.text, 'wo')
  assert.equal(show(result.transaction.state), 'one t|\nthree')
})

test('CodeMirror ⌃K at the end of a line deletes the line break', () => {
  const result = codeMirrorKill(codeMirrorState('one|\nthree'))
  assert.equal(result.text, '\n')
  assert.equal(show(result.transaction.state), 'one|three')
  assert.equal(codeMirrorKill(codeMirrorState('one|')), null)
})

test('CodeMirror ⌃K deletes a selection', () => {
  const state = EditorState.create({ doc: 'one two', selection: EditorSelection.range(1, 5) })
  const result = codeMirrorKill(state)
  assert.equal(result.text, 'ne t')
  assert.equal(show(result.transaction.state), 'o|wo')
})

test('CodeMirror ⌃Y inserts the killed text', () => {
  assert.equal(show(codeMirrorYank(codeMirrorState('a|b'), 'x\ny').state), 'ax\ny|b')
  assert.equal(codeMirrorYank(codeMirrorState('a|b'), ''), null)
})

test('kills in a row add to the same text', () => {
  const ring = createKillRing()
  let state = codeMirrorState('ab| cd\nef')
  for (let count = 0; count < 3; count += 1) {
    const result = codeMirrorKill(state)
    ring.kill(result.text, state, result.transaction.state)
    state = result.transaction.state
  }
  assert.equal(ring.text, ' cd\nef')
  assert.equal(show(codeMirrorYank(state, ring.text).state), 'ab cd\nef|')
})

test('a kill after another change starts new text', () => {
  const ring = createKillRing()
  const first = codeMirrorState('ab|c')
  const killed = codeMirrorKill(first)
  ring.kill(killed.text, first, killed.transaction.state)
  const moved = killed.transaction.state.update({ selection: { anchor: 0 } }).state
  const again = codeMirrorKill(moved)
  ring.kill(again.text, moved, again.transaction.state)
  assert.equal(ring.text, 'ab')
})

const schema = new Schema({
  nodes: {
    doc: { content: 'block+' },
    paragraph: { group: 'block', content: 'text*' },
    code_block: { group: 'block', content: 'text*', code: true },
    text: {},
  },
})

// A ProseMirror document of paragraphs, or code blocks for lines that start
// with ```, with the cursor at the `|`.
function proseState(lines) {
  let cursor = 0
  let position = 0
  const blocks = lines.map(line => {
    const isCode = line.startsWith('```')
    const text = (isCode ? line.slice(3) : line).replace(/\\n/g, '\n')
    const head = text.indexOf('|')
    if (head >= 0) cursor = position + 1 + head
    const content = text.replace('|', '')
    position += content.length + 2
    return (isCode ? schema.nodes.code_block : schema.nodes.paragraph).create(null, content ? schema.text(content) : null)
  })
  const doc = schema.nodes.doc.create(null, blocks)
  return ProseState.create({ doc, selection: TextSelection.create(doc, cursor) })
}

const showProse = state => {
  const blocks = []
  state.doc.forEach((node, offset) => {
    let text = node.textContent
    const head = state.selection.head - offset - 1
    if (head >= 0 && head <= node.content.size) text = text.slice(0, head) + '|' + text.slice(head)
    blocks.push((node.type.spec.code ? '```' : '') + text.replace(/\n/g, '\\n'))
  })
  return blocks
}

test('ProseMirror ⌃K deletes to the end of the paragraph', () => {
  const state = proseState(['one t|wo', 'three'])
  const result = proseMirrorKill(state)
  assert.equal(result.text, 'wo')
  assert.deepEqual(showProse(state.apply(result.transaction)), ['one t|', 'three'])
})

test('ProseMirror ⌃K at the end of a paragraph joins the next one', () => {
  const state = proseState(['one|', 'three'])
  const result = proseMirrorKill(state)
  assert.equal(result.text, '\n')
  assert.deepEqual(showProse(state.apply(result.transaction)), ['one|three'])
  assert.equal(proseMirrorKill(proseState(['one|'])), null)
})

test('ProseMirror ⌃K in a code block deletes to the end of the line', () => {
  let state = proseState(['```a|b\\ncd'])
  let result = proseMirrorKill(state)
  assert.equal(result.text, 'b')
  state = state.apply(result.transaction)
  assert.deepEqual(showProse(state), ['```a|\\ncd'])
  result = proseMirrorKill(state)
  assert.equal(result.text, '\n')
  assert.deepEqual(showProse(state.apply(result.transaction)), ['```a|cd'])
})

test('ProseMirror ⌃Y starts a paragraph at each line break', () => {
  const state = proseState(['ab|', 'z'])
  assert.deepEqual(showProse(state.apply(proseMirrorYank(state, ' cd\nef'))), ['ab cd', 'ef|', 'z'])
  assert.deepEqual(showProse(state.apply(proseMirrorYank(state, 'x'))), ['abx|', 'z'])
  const code = proseState(['```a|'])
  assert.deepEqual(showProse(code.apply(proseMirrorYank(code, 'x\ny'))), ['```ax\\ny|'])
})

test('ProseMirror bindings kill in a row and yank', () => {
  const ring = createKillRing()
  const bindings = proseMirrorKillBindings(ring)
  const view = { state: proseState(['ab| cd', 'ef']) }
  const dispatch = transaction => { view.state = view.state.apply(transaction) }
  for (let count = 0; count < 3; count += 1) bindings['Ctrl-k'](view.state, dispatch, view)
  assert.deepEqual(showProse(view.state), ['ab|'])
  bindings['Ctrl-y'](view.state, dispatch, view)
  assert.deepEqual(showProse(view.state), ['ab cd', 'ef|'])
})
