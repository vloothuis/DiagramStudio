import assert from 'node:assert/strict'
import test from 'node:test'
import { EditorState } from '@codemirror/state'
import { history, redo, redoDepth, undo, undoDepth } from '@codemirror/commands'
import { Schema } from '@milkdown/kit/prose/model'
import { EditorState as ProseState } from '@milkdown/kit/prose/state'
import { closeHistory, history as proseHistory, undo as proseUndo, undoDepth as proseUndoDepth } from '@milkdown/kit/prose/history'
import { changeNameMeta, codeMirrorChangeName, commandChangeName, createDiagramChanges, createPendingName, createUndoNames, inputChangeName, keyChangeName, proseMirrorChangeName } from '../src/undo-history.js'

// A CodeMirror editor without a view. It records the names of its changes
// as the source editor does.
function codeMirrorEditor(text) {
  const names = createUndoNames()
  let state = EditorState.create({ doc: text, extensions: history() })
  const apply = (transaction) => {
    const kind = transaction.isUserEvent('undo') ? 'undo' : transaction.isUserEvent('redo') ? 'redo' : 'edit'
    const previousUndoDepth = undoDepth(state)
    state = transaction.state
    names.record(kind, codeMirrorChangeName(transaction), { undoDepth: undoDepth(state), redoDepth: redoDepth(state), previousUndoDepth })
  }
  return {
    insert(text, userEvent) { apply(state.update({ changes: { from: state.doc.length, insert: text }, userEvent })) },
    undo() { undo({ state, dispatch: apply }) },
    redo() { redo({ state, dispatch: apply }) },
    get text() { return state.doc.toString() },
    get menu() { return names.state(undoDepth(state), redoDepth(state)) },
  }
}

test('Undo and Redo are named after the change they undo or redo', () => {
  const editor = codeMirrorEditor('a')
  assert.deepEqual(editor.menu, { canUndo: false, canRedo: false, undoName: '', redoName: '' })
  editor.insert('b', 'input.type')
  editor.insert('c', 'input.paste')
  assert.deepEqual(editor.menu, { canUndo: true, canRedo: false, undoName: 'Paste', redoName: '' })
  editor.undo()
  assert.equal(editor.text, 'ab')
  assert.deepEqual(editor.menu, { canUndo: true, canRedo: true, undoName: 'Typing', redoName: 'Paste' })
  editor.undo()
  assert.deepEqual(editor.menu, { canUndo: false, canRedo: true, undoName: '', redoName: 'Typing' })
  editor.redo()
  assert.equal(editor.text, 'ab')
  assert.deepEqual(editor.menu, { canUndo: true, canRedo: true, undoName: 'Typing', redoName: 'Paste' })
  editor.insert('d', 'delete.cut')
  assert.deepEqual(editor.menu, { canUndo: true, canRedo: false, undoName: 'Cut', redoName: '' })
})

test('A change without a known name leaves the menu item unnamed', () => {
  const editor = codeMirrorEditor('a')
  editor.insert('b', 'move.line')
  assert.equal(editor.menu.undoName, '')
})

test('Names follow the history when it has more steps than names', () => {
  const names = createUndoNames()
  names.record('edit', 'Typing', { undoDepth: 1, redoDepth: 0, previousUndoDepth: 0 })
  assert.deepEqual(names.state(3, 0), { canUndo: true, canRedo: false, undoName: 'Typing', redoName: '' })
  names.record('undo', '', { undoDepth: 2, redoDepth: 1, previousUndoDepth: 3 })
  assert.deepEqual(names.state(2, 1), { canUndo: true, canRedo: true, undoName: '', redoName: 'Typing' })
  names.reset()
  assert.deepEqual(names.state(0, 0), { canUndo: false, canRedo: false, undoName: '', redoName: '' })
})

const schema = new Schema({
  nodes: {
    doc: { content: 'block+' },
    paragraph: { content: 'text*', group: 'block' },
    code_block: { content: 'text*', group: 'block', code: true },
    text: {},
  },
})

test('ProseMirror changes are named by their origin', () => {
  const state = ProseState.create({ schema })
  const tr = () => state.tr.insertText('x', 1)
  assert.equal(proseMirrorChangeName(tr(), true), 'Typing')
  assert.equal(proseMirrorChangeName(tr(), false), '')
  assert.equal(proseMirrorChangeName(tr().setMeta('uiEvent', 'paste'), false), 'Paste')
  assert.equal(proseMirrorChangeName(tr().setMeta('uiEvent', 'cut'), true), 'Cut')
  assert.equal(proseMirrorChangeName(tr().setMeta('uiEvent', 'drop'), true), '')
})

test('Changes from one visit to a diagram are one undo step', () => {
  const doc = schema.node('doc', null, [schema.node('paragraph', null, [schema.text('intro')]), schema.node('code_block', null, [schema.text('A')])])
  let state = ProseState.create({ doc, plugins: [proseHistory()] })
  const diagramChange = createDiagramChanges()
  const setCode = (code, session) => {
    const position = state.doc.child(0).nodeSize
    const block = state.doc.child(1)
    const transaction = diagramChange(state.tr.replaceWith(position, position + block.nodeSize, block.type.create(null, schema.text(code))), session)
    assert.equal(proseMirrorChangeName(transaction, true), 'Diagram Change')
    state = state.apply(transaction)
  }
  const code = () => state.doc.child(1).textContent
  const undoOnce = () => proseUndo(state, transaction => { state = state.apply(transaction) })

  setCode('AB', 1)
  setCode('ABC', 1)
  setCode('AB', 1)
  setCode('ABD', 1)
  assert.equal(proseUndoDepth(state), 1)
  setCode('X', 2)
  assert.equal(proseUndoDepth(state), 2)
  undoOnce()
  assert.equal(code(), 'ABD')
  undoOnce()
  assert.equal(code(), 'A')
})

test('Paste, Cut, Edit > Delete and formatting have their own names', () => {
  assert.equal(inputChangeName('insertFromPaste'), 'Paste')
  assert.equal(inputChangeName('deleteByCut'), 'Cut')
  assert.equal(inputChangeName('deleteContent'), 'Delete')
  assert.equal(inputChangeName('deleteContentBackward'), '')
  assert.equal(inputChangeName('insertText'), '')
  assert.equal(keyChangeName({ metaKey: true, key: 'b' }), 'Bold')
  assert.equal(keyChangeName({ metaKey: true, key: 'i' }), 'Italic')
  assert.equal(keyChangeName({ metaKey: true, shiftKey: true, key: 'B' }), '')
  assert.equal(keyChangeName({ ctrlKey: true, key: 'b' }), '')
  assert.equal(commandChangeName('bold'), 'Bold')
  assert.equal(commandChangeName('heading'), 'Paragraph Style')
  assert.equal(commandChangeName('insertMermaid'), 'Insert Diagram')
  assert.equal(commandChangeName('unknown'), '')
})

test('A pending name names the next change, and only that one', () => {
  const later = []
  const pending = createPendingName(action => later.push(action))
  const state = ProseState.create({ schema })
  pending.set('Paste')
  assert.equal(proseMirrorChangeName(state.tr.insertText('x', 1), true, pending.take()), 'Paste')
  assert.equal(proseMirrorChangeName(state.tr.insertText('y', 1), true, pending.take()), 'Typing')
  // Without a change, the name ends after a moment.
  pending.set('Bold')
  later.forEach(action => action())
  assert.equal(pending.take(), '')
})

// A Markdown editor without a view that names its steps as the app's
// editor does: a named change closes the step before and after it.
function namedMarkdownEditor() {
  const names = createUndoNames()
  const doc = schema.node('doc', null, [schema.node('paragraph', null, [schema.text('a')])])
  let state = ProseState.create({ doc, plugins: [proseHistory()] })
  const apply = (transaction, kind = 'edit') => {
    const previousUndoDepth = proseUndoDepth(state)
    state = state.apply(transaction)
    names.record(kind, proseMirrorChangeName(transaction, true), { undoDepth: proseUndoDepth(state), redoDepth: 0, previousUndoDepth })
  }
  return {
    type(text) { apply(state.tr.insertText(text, state.doc.content.size - 1)) },
    paste(text) {
      state = state.apply(closeHistory(state.tr))
      apply(state.tr.insertText(text, state.doc.content.size - 1).setMeta(changeNameMeta, 'Paste'))
      state = state.apply(closeHistory(state.tr))
    },
    undo() { proseUndo(state, transaction => apply(transaction, 'undo')) },
    get text() { return state.doc.textContent },
    get undoName() { return names.state(proseUndoDepth(state), 0).undoName },
  }
}

test('A paste right after typing is its own undo step', () => {
  const editor = namedMarkdownEditor()
  editor.type('b')
  editor.paste('PASTED')
  assert.equal(editor.undoName, 'Paste')
  editor.type('c')
  assert.equal(editor.undoName, 'Typing')
  editor.undo()
  assert.equal(editor.text, 'abPASTED')
  assert.equal(editor.undoName, 'Paste')
  editor.undo()
  assert.equal(editor.text, 'ab')
  assert.equal(editor.undoName, 'Typing')
})
