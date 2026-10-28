import assert from 'node:assert/strict'
import test from 'node:test'
import { EditorState, TextSelection } from '@milkdown/kit/prose/state'
import { createTableSource, topLevelTables } from '../src/table-source.js'
import { tableCommands } from '../src/table-commands.js'
import { milkdown } from './milkdown-headless.js'

const { remark, parse, serialize } = await milkdown()
const normalize = text => serialize(parse(text))

const file = '# Notes\n\n|Name|Size|\n|:--|--:|\n|a|1|\n\nText\n\n| X | Y |\n|---|---|\n| 1 | 2 |\n\n> |In|quote|\n> |-|-|\n> |q|r|\n'

// The document of the file after an edit in its heading, as
// Milkdown writes it.
function editedText(edit = state => state.tr.insertText('!', 6)) {
  let state = EditorState.create({ doc: parse(file) })
  state = state.apply(edit(state))
  return serialize(state.doc)
}

test('finds the tables at the top level', () => {
  assert.deepEqual(topLevelTables(file, remark), ['|Name|Size|\n|:--|--:|\n|a|1|', '| X | Y |\n|---|---|\n| 1 | 2 |'])
})

test('Milkdown pads the cells of every table when it saves', () => {
  const saved = editedText()
  assert.match(saved, /\| Name \| Size \|/)
  assert.equal(normalize(saved), saved)
})

test('an edit elsewhere keeps the text of the tables', () => {
  const source = createTableSource(normalize)
  source.remember(file, remark)
  const saved = source.restore(editedText())
  assert.ok(saved.startsWith('# Notes!\n\n|Name|Size|\n|:--|--:|\n|a|1|\n\nText\n\n| X | Y |\n|---|---|\n| 1 | 2 |\n'))
  // The document is the same as Milkdown's.
  assert.ok(parse(saved).eq(parse(editedText())))
})

test('an edited table takes Milkdown form, and the others keep theirs', () => {
  const source = createTableSource(normalize)
  source.remember(file, remark)
  const saved = source.restore(editedText((state) => {
    let cell = null
    state.doc.descendants((node, pos) => {
      if (cell === null && node.type.name === 'table_cell') cell = pos
      return cell === null
    })
    const selected = state.apply(state.tr.setSelection(TextSelection.create(state.doc, cell + 2)))
    let tr = null
    tableCommands.alignCenter(selected, (transaction) => { tr = transaction })
    return tr
  }))
  assert.match(saved, /\| Name \| Size \|\n\| :--: \| ---: \|/)
  assert.match(saved, /\n\| X \| Y \|\n\|---\|---\|\n\| 1 \| 2 \|\n/)
})

test('a table with a new last row takes Milkdown form', () => {
  const source = createTableSource(normalize)
  source.remember(file, remark)
  const saved = source.restore(editedText((state) => {
    let cell = null
    state.doc.descendants((node, pos) => {
      if (node.type.name === 'table_cell' && node.textContent === '1' && cell === null) cell = pos
      return true
    })
    const selected = state.apply(state.tr.setSelection(TextSelection.create(state.doc, cell + 2)))
    let tr = null
    tableCommands.insertRowBelow(selected, (transaction) => { tr = transaction })
    return tr
  }))
  // The first rows are as before, but the table is not untouched.
  assert.match(saved, /\| Name \| Size \|\n\| :--- \| ---: \|\n\| a {4}\| {4}1 \|\n\| {6}\| {6}\|\n/)
  assert.doesNotMatch(saved, /\|Name\|Size\|/)
})

test('a table in Milkdown form stays as it is', () => {
  const source = createTableSource(normalize)
  const markdown = '| A | B |\n| - | - |\n| 1 | 2 |\n'
  source.remember(markdown, remark)
  assert.equal(source.restore(markdown), markdown)
  assert.equal(source.restore(`${markdown}\nMore\n`), `${markdown}\nMore\n`)
})
