import assert from 'node:assert/strict'
import test from 'node:test'
import { Schema } from '@milkdown/kit/prose/model'
import { EditorState, TextSelection } from '@milkdown/kit/prose/state'
import { history, undo, undoDepth } from '@milkdown/kit/prose/history'
import { createFindQuery, createFinder, findStatus } from '../src/find-bar.js'
import { findInMarkdown, markdownFindStatus, markdownQuery, markdownSearch, replaceAllInMarkdown, replaceInMarkdown, setMarkdownQuery } from '../src/markdown-find.js'
import { EditorState as CodeMirrorState } from '@codemirror/state'
import { changeNameMeta, codeMirrorChangeName } from '../src/undo-history.js'

const schema = new Schema({
  nodes: {
    doc: { content: 'block+' },
    paragraph: { group: 'block', content: 'text*' },
    code_block: { group: 'block', content: 'text*', code: true, attrs: { language: { default: '' } } },
    text: {},
  },
})
const isDiagram = node => node.type.name === 'code_block' && node.attrs.language === 'plantuml'

// A ProseMirror editor without a view, with the search and history plugins.
// It records the names of the changes, as the Markdown editor does.
function markdownEditor(...blocks) {
  const doc = schema.node('doc', null, blocks.map(([type, text, language]) =>
    schema.node(type, type === 'code_block' ? { language } : null, text ? schema.text(text) : null)))
  const names = []
  let state = EditorState.create({ doc, plugins: [history(), markdownSearch()] })
  return {
    get state() { return state },
    dispatch(transaction) {
      if (transaction.docChanged) names.push(transaction.getMeta(changeNameMeta))
      state = state.apply(transaction)
    },
    select(from, to = from) { this.dispatch(state.tr.setSelection(TextSelection.create(state.doc, from, to))) },
    get selected() { return state.doc.textBetween(state.selection.from, state.selection.to) },
    get text() { return state.doc.textBetween(0, state.doc.content.size, '\n') },
    names,
  }
}

const query = (search, options = {}) => markdownQuery({ ...createFindQuery(), search, ...options }, isDiagram)

test('The status names the selected match or counts them', () => {
  assert.equal(findStatus({ count: 0, current: 0 }, ''), '')
  assert.equal(findStatus({ count: 0, current: 0 }, 'x'), 'Not found')
  assert.equal(findStatus({ count: 1, current: 0 }, 'x'), '1 match')
  assert.equal(findStatus({ count: 5, current: 0 }, 'x'), '5 matches')
  assert.equal(findStatus({ count: 5, current: 2 }, 'x'), '2 of 5')
})

test('Find ignores case by default and wraps around', () => {
  const editor = markdownEditor(['paragraph', 'Apple pie and apple tart'])
  const apple = query('apple')
  assert.equal(findInMarkdown(editor, apple, 1), true)
  assert.equal(editor.state.selection.from, 1)
  assert.deepEqual(markdownFindStatus(editor.state, apple), { count: 2, current: 1 })
  findInMarkdown(editor, apple, 1)
  assert.equal(editor.state.selection.from, 15)
  findInMarkdown(editor, apple, 1)
  assert.equal(editor.state.selection.from, 1)
  findInMarkdown(editor, apple, -1)
  assert.equal(editor.state.selection.from, 15)
  assert.equal(findInMarkdown(editor, query('apple', { caseSensitive: true }), 1), true)
  assert.equal(editor.selected, 'apple')
  assert.deepEqual(markdownFindStatus(editor.state, query('Apple', { caseSensitive: true })), { count: 1, current: 0 })
})

test('Whole words leave out matches inside words', () => {
  const editor = markdownEditor(['paragraph', 'cat category cat'])
  assert.equal(markdownFindStatus(editor.state, query('cat')).count, 3)
  assert.equal(markdownFindStatus(editor.state, query('cat', { wholeWord: true })).count, 2)
})

test('Find searches from the start of the selection while typing', () => {
  const editor = markdownEditor(['paragraph', 'one two three'])
  editor.select(5, 8)
  findInMarkdown(editor, query('tw'), 1, 'start')
  assert.equal(editor.selected, 'tw')
  findInMarkdown(editor, query('two'), 1, 'start')
  assert.equal(editor.selected, 'two')
})

test('Find leaves out diagram fences but finds code blocks', () => {
  const editor = markdownEditor(['paragraph', 'Alice'], ['code_block', 'Alice -> Bob', 'plantuml'], ['code_block', 'Alice()', 'js'])
  assert.equal(markdownFindStatus(editor.state, query('alice')).count, 2)
  findInMarkdown(editor, query('bob'), 1)
  assert.equal(editor.state.selection.empty, true)
})

test('Replace and Replace All are one undo step each', () => {
  const editor = markdownEditor(['paragraph', 'a cat, a cat, a cat'])
  setMarkdownQuery(editor, query('cat', { replace: 'dog' }))
  // The first Replace selects the first match; the next one replaces it.
  replaceInMarkdown(editor)
  assert.equal(editor.selected, 'cat')
  replaceInMarkdown(editor)
  replaceInMarkdown(editor)
  assert.equal(editor.text, 'a dog, a dog, a cat')
  assert.equal(undoDepth(editor.state), 2)
  undo(editor.state, editor.dispatch.bind(editor))
  assert.equal(editor.text, 'a dog, a cat, a cat')
  replaceAllInMarkdown(editor)
  assert.equal(editor.text, 'a dog, a dog, a dog')
  undo(editor.state, editor.dispatch.bind(editor))
  assert.equal(editor.text, 'a dog, a cat, a cat')
  assert.deepEqual(editor.names.filter(Boolean), ['Replace', 'Replace', 'Replace All'])
})

test('CodeMirror replaces are named Replace and Replace All', () => {
  const state = CodeMirrorState.create({ doc: 'a' })
  const change = userEvent => state.update({ changes: { from: 0, to: 1, insert: 'b' }, userEvent })
  assert.equal(codeMirrorChangeName(change('input.replace')), 'Replace')
  assert.equal(codeMirrorChangeName(change('input.replace.all')), 'Replace All')
})

test('Replace All keeps diagram fences', () => {
  const editor = markdownEditor(['paragraph', 'Alice'], ['code_block', 'Alice -> Bob', 'plantuml'])
  setMarkdownQuery(editor, query('Alice', { replace: 'Carol' }))
  replaceAllInMarkdown(editor)
  assert.equal(editor.text, 'Carol\nAlice -> Bob')
})

// An editor for the finder that records what it was asked to do.
function fakeEditor(selection = '') {
  const calls = []
  return {
    calls,
    showBar() { calls.push('showBar') },
    hideBar() { calls.push('hideBar') },
    setQuery(query, open) { calls.push(['setQuery', query.search, open]) },
    find(direction, from) { calls.push(['find', direction, from]); return true },
    replace() { calls.push('replace') },
    replaceAll() { calls.push('replaceAll') },
    status: () => ({ count: 0, current: 0 }),
    selectedText: () => selection,
    revealSelection() { calls.push('reveal') },
    focus() { calls.push('focus') },
  }
}

test('Use Selection for Find takes the selection and shares it', () => {
  const editor = fakeEditor('pear')
  const finder = createFinder(editor)
  assert.equal(finder.perform('useSelection'), 'pear')
  assert.deepEqual(editor.calls, [['setQuery', 'pear', false]])
  finder.perform('next')
  assert.deepEqual(editor.calls.at(-1), ['find', 1, undefined])
  finder.perform('previous')
  assert.deepEqual(editor.calls.at(-1), ['find', -1, undefined])
  finder.perform('jumpToSelection')
  assert.equal(editor.calls.at(-1), 'reveal')
  assert.equal(createFinder(fakeEditor('')).perform('useSelection'), null)
})

test('A search string shared by another app replaces the finder\'s once', () => {
  const editor = fakeEditor()
  const finder = createFinder(editor)
  finder.perform('next', 'plum')
  assert.deepEqual(editor.calls, [['setQuery', 'plum', false], ['find', 1, undefined]])
  editor.calls.length = 0
  finder.perform('next', 'plum')
  assert.deepEqual(editor.calls, [['find', 1, undefined]])
})
