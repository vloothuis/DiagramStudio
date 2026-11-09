import assert from 'node:assert/strict'
import test from 'node:test'
import { EditorState, TextSelection } from '@milkdown/kit/prose/state'
import { listAt, listState, toggleList } from '../src/list-commands.js'
import { milkdown } from './milkdown-headless.js'

const { parse, serialize } = await milkdown()

// An editor state of the Markdown, with the cursor at the start of the
// first text that contains `text`.
function editor(markdown, text) {
  const doc = parse(markdown)
  let pos = null
  doc.descendants((node, nodePos) => {
    if (pos !== null) return false
    if (node.isText && node.text.includes(text)) pos = nodePos + node.text.indexOf(text)
  })
  const state = EditorState.create({ doc })
  return state.apply(state.tr.setSelection(TextSelection.create(doc, pos)))
}

function run(state, command) {
  let next = null
  const ran = command(state, (tr) => { next = state.apply(tr) })
  return ran ? next ?? state : null
}

// The Markdown after a round trip through the parser, as the editor saves it.
const markdownOf = state => serialize(parse(serialize(state.doc)))

test('a bullet list becomes a numbered list and back', () => {
  const bullets = editor('- one\n- two\n- three\n', 'two')
  assert.deepEqual(listState(bullets), { bulletList: true, orderedList: false, taskList: false })

  const numbered = run(bullets, toggleList('ordered'))
  assert.equal(markdownOf(numbered), '1. one\n2. two\n3. three\n')
  assert.deepEqual(listState(numbered), { bulletList: false, orderedList: true, taskList: false })
  numbered.doc.firstChild.forEach((item, _offset, index) => {
    assert.equal(item.attrs.listType, 'ordered')
    assert.equal(item.attrs.label, `${index + 1}.`)
  })

  const back = run(numbered, toggleList('bullet'))
  assert.equal(markdownOf(back), '* one\n* two\n* three\n')
  back.doc.firstChild.forEach((item) => assert.equal(item.attrs.listType, 'bullet'))
})

test('a list becomes a task list, and a task list a numbered list', () => {
  const tasks = run(editor('- one\n- two\n', 'one'), toggleList('task'))
  assert.equal(markdownOf(tasks), '* [ ] one\n* [ ] two\n')
  assert.deepEqual(listState(tasks), { bulletList: false, orderedList: false, taskList: true })

  const checked = editor('- [x] done\n- [ ] open\n', 'open')
  assert.equal(markdownOf(run(checked, toggleList('ordered'))), '1. done\n2. open\n')
})

test('the button of the list\'s own kind ends the list for the selected item', () => {
  const state = run(editor('1. one\n2. two\n', 'two'), toggleList('ordered'))
  assert.equal(markdownOf(state), '1. one\n\ntwo\n')
})

test('only the innermost list changes', () => {
  const state = run(editor('- outer\n  - inner\n', 'inner'), toggleList('ordered'))
  assert.equal(markdownOf(state), '* outer\n  1. inner\n')
})

test('outside a list the command does not run', () => {
  const state = editor('Text\n', 'Text')
  assert.equal(listAt(state), null)
  assert.equal(toggleList('ordered')(state), false)
  assert.deepEqual(listState(state), { bulletList: false, orderedList: false, taskList: false })
})
