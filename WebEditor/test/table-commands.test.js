import assert from 'node:assert/strict'
import test from 'node:test'
import { EditorState, TextSelection } from '@milkdown/kit/prose/state'
import { CellSelection } from '@milkdown/kit/prose/tables'
import { cellBelow, inLastCell, insertTable, nextCell, previousCell, tableCommands, tableSize, tableState } from '../src/table-commands.js'
import { history, undo, undoDepth } from '@milkdown/kit/prose/history'
import { commandChangeName } from '../src/undo-history.js'
import { tableControl, tableDragChange, tableStrings } from '../src/table-controls.js'
import { milkdown } from './milkdown-headless.js'

const { parse, serialize } = await milkdown()

const table = '| A | B | C |\n| - | - | - |\n| 1 | 2 | 3 |\n| 4 | 5 | 6 |\n'

// The position in the text of the cell at a row and column, at `offset`
// characters into its text.
function cellText(doc, row, column, offset = 0) {
  let found = null
  doc.descendants((node, pos) => {
    if (found !== null) return false
    if (node.type.name !== 'table') return true
    const rowNode = node.child(row)
    let cellPos = pos + 1
    for (let index = 0; index < row; index += 1) cellPos += node.child(index).nodeSize
    cellPos += 1
    for (let index = 0; index < column; index += 1) cellPos += rowNode.child(index).nodeSize
    found = cellPos + 2 + offset
    return false
  })
  return found
}

// An editor state of the Markdown, with the cursor in a cell.
function editor(markdown, row = 1, column = 0, offset = 0) {
  const doc = parse(markdown)
  const state = EditorState.create({ doc })
  return state.apply(state.tr.setSelection(TextSelection.create(doc, cellText(doc, row, column, offset))))
}

// Runs a command and returns the new state, or null when it cannot run.
function run(state, command) {
  let next = null
  const ran = command(state, (tr) => { next = state.apply(tr) })
  return ran ? next ?? state : null
}

const markdownOf = state => serialize(state.doc)
// The text of the cell with the cursor.
const cursorCell = state => state.selection.$head.parent.textContent

test('inserts rows above and below with the column alignments', () => {
  const aligned = '| A | B |\n| :-: | -: |\n| 1 | 2 |\n'
  let state = run(editor(aligned, 1, 1), tableCommands.insertRowAbove)
  assert.equal(markdownOf(state), '|  A  |  B |\n| :-: | -: |\n|     |    |\n|  1  |  2 |\n')
  assert.equal(cursorCell(state), '')
  assert.deepEqual([tableState(state).row, tableState(state).column], [1, 1])
  state = run(editor(aligned, 1, 0), tableCommands.insertRowBelow)
  assert.equal(markdownOf(state), '|  A  |  B |\n| :-: | -: |\n|  1  |  2 |\n|     |    |\n')
  assert.equal(tableState(state).row, 2)
})

test('inserts a row below the header, but not above it', () => {
  assert.equal(run(editor(table, 0, 0), tableCommands.insertRowAbove), null)
  const state = run(editor(table, 0, 0), tableCommands.insertRowBelow)
  assert.equal(markdownOf(state), '| A | B | C |\n| - | - | - |\n|   |   |   |\n| 1 | 2 | 3 |\n| 4 | 5 | 6 |\n')
})

test('inserts columns to the left and right without an alignment', () => {
  let state = run(editor(table, 1, 1), tableCommands.insertColumnLeft)
  assert.equal(markdownOf(state), '| A |   | B | C |\n| - | - | - | - |\n| 1 |   | 2 | 3 |\n| 4 |   | 5 | 6 |\n')
  assert.deepEqual([tableState(state).row, tableState(state).column], [1, 1])
  state = run(editor(table, 2, 2), tableCommands.insertColumnRight)
  assert.equal(markdownOf(state), '| A | B | C |   |\n| - | - | - | - |\n| 1 | 2 | 3 |   |\n| 4 | 5 | 6 |   |\n')
  assert.deepEqual([tableState(state).row, tableState(state).column], [2, 3])
})

test('deletes a row and keeps the cursor in the same column', () => {
  const state = run(editor(table, 1, 2), tableCommands.deleteRow)
  assert.equal(markdownOf(state), '| A | B | C |\n| - | - | - |\n| 4 | 5 | 6 |\n')
  assert.equal(cursorCell(state), '6')
  const last = run(editor(table, 2, 0), tableCommands.deleteRow)
  assert.equal(cursorCell(last), '1')
})

test('does not delete the header row or the last body row', () => {
  assert.equal(run(editor(table, 0, 0), tableCommands.deleteRow), null)
  assert.equal(run(editor('| A |\n| - |\n| 1 |\n'), tableCommands.deleteRow), null)
  assert.equal(tableState(editor('| A |\n| - |\n| 1 |\n')).canDeleteRow, false)
})

test('deletes a column, but not the last one', () => {
  const state = run(editor(table, 1, 0), tableCommands.deleteColumn)
  assert.equal(markdownOf(state), '| B | C |\n| - | - |\n| 2 | 3 |\n| 5 | 6 |\n')
  assert.equal(cursorCell(state), '2')
  assert.equal(run(editor('| A |\n| - |\n| 1 |\n'), tableCommands.deleteColumn), null)
})

test('deletes rows and columns of a cell selection', () => {
  let state = editor(table)
  const doc = state.doc
  const $anchor = doc.resolve(cellText(doc, 1, 0) - 2)
  const $head = doc.resolve(cellText(doc, 2, 1) - 2)
  state = state.apply(state.tr.setSelection(new CellSelection($anchor, $head)))
  assert.equal(tableState(state).canDeleteRow, false)
  assert.equal(markdownOf(run(state, tableCommands.deleteColumn)), '| C |\n| - |\n| 3 |\n| 6 |\n')
})

test('deletes the table', () => {
  const state = run(editor(`Before\n\n${table}\nAfter\n`), tableCommands.deleteTable)
  assert.equal(markdownOf(state), 'Before\n\nAfter\n')
  const only = run(editor(table), tableCommands.deleteTable)
  assert.equal(markdownOf(only), '')
  assert.equal(tableState(only), null)
})

test('moves rows up and down below the header', () => {
  let state = run(editor(table, 2, 1, 1), tableCommands.moveRowUp)
  assert.equal(markdownOf(state), '| A | B | C |\n| - | - | - |\n| 4 | 5 | 6 |\n| 1 | 2 | 3 |\n')
  assert.equal(cursorCell(state), '5')
  assert.equal(state.selection.head, cellText(state.doc, 1, 1, 1))
  state = run(state, tableCommands.moveRowDown)
  assert.equal(markdownOf(state), table)
  assert.equal(run(editor(table, 1, 0), tableCommands.moveRowUp), null)
  assert.equal(run(editor(table, 2, 0), tableCommands.moveRowDown), null)
  assert.equal(run(editor(table, 0, 0), tableCommands.moveRowDown), null)
})

test('moves columns with their alignment', () => {
  const aligned = '| A | B |\n| :-: | -: |\n| 1 | 2 |\n'
  const state = run(editor(aligned, 1, 0), tableCommands.moveColumnRight)
  assert.equal(markdownOf(state), '|  B |  A  |\n| -: | :-: |\n|  2 |  1  |\n')
  assert.equal(cursorCell(state), '1')
  assert.equal(markdownOf(run(state, tableCommands.moveColumnLeft)), serialize(parse(aligned)))
  assert.equal(run(editor(aligned, 1, 0), tableCommands.moveColumnLeft), null)
  assert.equal(run(editor(aligned, 1, 1), tableCommands.moveColumnRight), null)
})

test('sets the alignment of a column and saves it in the delimiter row', () => {
  let state = run(editor(table, 2, 1), tableCommands.alignCenter)
  assert.equal(markdownOf(state), '| A |  B  | C |\n| - | :-: | - |\n| 1 |  2  | 3 |\n| 4 |  5  | 6 |\n')
  assert.equal(tableState(state).alignment, 'center')
  state = run(state, tableCommands.alignRight)
  assert.equal(markdownOf(state), '| A |  B | C |\n| - | -: | - |\n| 1 |  2 | 3 |\n| 4 |  5 | 6 |\n')
  state = run(state, tableCommands.alignLeft)
  assert.equal(markdownOf(state), '| A | B  | C |\n| - | :- | - |\n| 1 | 2  | 3 |\n| 4 | 5  | 6 |\n')
  // An unaligned column shows as left-aligned.
  assert.equal(tableState(editor(table)).alignment, 'left')
})

test('alignment survives a round trip through the Markdown', () => {
  let state = run(editor(table, 1, 0), tableCommands.alignRight)
  state = run(state, tableCommands.moveColumnRight)
  const saved = markdownOf(state)
  assert.equal(saved, '| B |  A | C |\n| - | -: | - |\n| 2 |  1 | 3 |\n| 5 |  4 | 6 |\n')
  const reopened = editor(saved, 1, 1)
  assert.equal(tableState(reopened).alignment, 'right')
  assert.equal(serialize(reopened.doc), saved)
})

test('reports what can run at the cursor', () => {
  assert.equal(tableState(EditorState.create({ doc: parse('Text\n') })), null)
  assert.deepEqual(tableState(editor(table, 0, 0)), {
    rows: 3, columns: 3, row: 0, column: 0,
    canInsertRowAbove: false, canDeleteRow: false, canDeleteColumn: true,
    canMoveRowUp: false, canMoveRowDown: false, canMoveColumnLeft: false, canMoveColumnRight: true,
    alignment: 'left',
  })
  assert.deepEqual(tableState(editor(table, 2, 2)), {
    rows: 3, columns: 3, row: 2, column: 2,
    canInsertRowAbove: true, canDeleteRow: true, canDeleteColumn: true,
    canMoveRowUp: true, canMoveRowDown: false, canMoveColumnLeft: true, canMoveColumnRight: false,
    alignment: 'left',
  })
})

test('inserts a table of a chosen size, but not inside a table', () => {
  assert.deepEqual(tableSize('4x2'), { columns: 4, rows: 2 })
  assert.deepEqual(tableSize(''), { columns: 3, rows: 3 })
  assert.deepEqual(tableSize('2x1'), { columns: 2, rows: 2 })
  const doc = parse('Before\n\n\n')
  let state = EditorState.create({ doc })
  state = state.apply(state.tr.setSelection(TextSelection.atEnd(state.doc)))
  state = run(state, insertTable('2x3'))
  assert.equal(markdownOf(state), 'Before\n\n|   |   |\n| - | - |\n|   |   |\n|   |   |\n')
  assert.deepEqual([tableState(state).row, tableState(state).column], [0, 0])
  assert.equal(run(state, insertTable('2x2')), null)
})

test('Tab and Shift-Tab move between cells, and Tab in the last cell adds a row', () => {
  let state = run(editor(table, 1, 2), nextCell)
  assert.equal(cursorCell(state), '4')
  state = run(state, previousCell)
  assert.equal(cursorCell(state), '3')
  assert.equal(inLastCell(editor(table, 2, 1)), false)
  assert.equal(inLastCell(editor(table, 2, 2)), true)
  state = run(editor(table, 2, 2), nextCell)
  assert.equal(markdownOf(state), `${table}|   |   |   |\n`)
  assert.deepEqual([tableState(state).row, tableState(state).column], [3, 0])
  // Shift-Tab in the first cell stays there.
  state = editor(table, 0, 0)
  assert.equal(run(state, previousCell).selection.head, state.selection.head)
  assert.equal(run(EditorState.create({ doc: parse('Text\n') }), nextCell), null)
})

test('Return goes to the cell below, and leaves the table from the last row', () => {
  const state = run(editor(table, 1, 1), cellBelow)
  assert.equal(cursorCell(state), '5')
  assert.equal(state.selection.head, cellText(state.doc, 2, 1, 1))
  assert.equal(run(editor(table, 2, 1), cellBelow), null)
  // After Tab, which selects the text of the next cell.
  const tabbed = run(editor(table, 0, 0), nextCell)
  assert.equal(tabbed.selection.empty, false)
  assert.equal(cursorCell(run(tabbed, cellBelow)), '2')
})

test('each command is one undo step with a name', () => {
  for (const name of [...Object.keys(tableCommands), 'insertTable']) assert.notEqual(commandChangeName(name), '', name)
  assert.equal(commandChangeName('insertRowAbove'), 'Insert Row')
  assert.equal(commandChangeName('deleteColumn'), 'Delete Column')
  assert.equal(commandChangeName('alignCenter'), 'Align Centre')
  for (const [name, row, column] of [['insertRowBelow', 1, 0], ['deleteRow', 1, 0], ['moveColumnRight', 1, 0], ['alignRight', 1, 1], ['deleteTable', 1, 0]]) {
    const start = editor(table, row, column)
    let state = EditorState.create({ doc: start.doc, selection: start.selection, plugins: [history()] })
    state = run(state, tableCommands[name])
    assert.equal(undoDepth(state), 1, name)
    undo(state, (tr) => { state = state.apply(tr) })
    assert.equal(markdownOf(state), table, name)
  }
})

test('names the buttons of Crepe\'s table controls and their undo steps', () => {
  assert.deepEqual(tableControl('col-drag-handle', 1), { key: 'alignCenter', change: 'Align Centre' })
  assert.deepEqual(tableControl('col-drag-handle', 3), { key: 'deleteColumn', change: 'Delete Column' })
  assert.deepEqual(tableControl('row-drag-handle', 0), { key: 'deleteRow', change: 'Delete Row' })
  assert.deepEqual(tableControl('x-line-drag-handle', 0), { key: 'insertRow', change: 'Insert Row' })
  assert.equal(tableControl('row-drag-handle', 1), null)
  assert.equal(tableDragChange('col-drag-handle'), 'Move Column')
  assert.equal(tableStrings({ alignCenter: 'Centrer' }).alignCenter, 'Centrer')
  assert.equal(tableStrings({}).deleteRow, 'Delete Row')
})
