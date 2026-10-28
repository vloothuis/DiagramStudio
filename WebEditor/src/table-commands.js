// The table commands of the Markdown editor: insert, delete and move rows
// and columns, set a column's alignment, and the Tab and Return keys in a
// table. They are plain ProseMirror commands on Milkdown's GFM table nodes.
//
// A GFM table is a grid without merged cells. Its first row is the header,
// which GFM always has, so the header row cannot be deleted or moved, and no
// row can go above it. The alignment of a column is saved in the delimiter
// row, as `:-`, `:-:` or `-:`; Milkdown keeps it on each cell and writes the
// header cell's.
import { Selection, TextSelection } from '@milkdown/kit/prose/state'
import { CellSelection, TableMap, goToNextCell, isInTable, selectedRect } from '@milkdown/kit/prose/tables'

const types = schema => ({
  table: schema.nodes.table,
  headerRow: schema.nodes.table_header_row,
  row: schema.nodes.table_row,
  header: schema.nodes.table_header,
  cell: schema.nodes.table_cell,
})

// The table around the selection: the table node and its position, its map,
// the selected rectangle of rows and columns (`bottom` and `right` are
// exclusive), and the cell with the cursor with the cursor's offset in it.
function tableAt(state) {
  if (!isInTable(state)) return null
  const rect = selectedRect(state)
  const { selection } = state
  const head = selection instanceof CellSelection ? selection.$headCell.pos : selection.head
  const cellOffset = rect.map.findCell(cellPosAt(state.doc, head) - rect.tableStart)
  const cellPos = rect.tableStart + rect.map.map[cellOffset.top * rect.map.width + cellOffset.left]
  return {
    ...rect,
    pos: rect.tableStart - 1,
    row: cellOffset.top,
    column: cellOffset.left,
    offset: selection instanceof CellSelection ? 1 : Math.max(1, head - cellPos - 1),
  }
}

// The position of the cell that holds `pos`, or `pos` itself when it is the
// position of a cell.
export function cellPosAt(doc, pos) {
  const $pos = doc.resolve(pos)
  for (let depth = $pos.depth; depth > 0; depth -= 1) {
    const role = $pos.node(depth).type.spec.tableRole
    if (role === 'cell' || role === 'header_cell') return $pos.before(depth)
  }
  return pos
}

// The cells of the table, row by row.
function gridOf(table, map) {
  return Array.from({ length: map.height }, (_, row) =>
    Array.from({ length: map.width }, (_, column) => table.nodeAt(map.map[row * map.width + column])))
}

// The alignment of a column, as its header cell has it. Null is a column
// without alignment, `---`, which shows as left-aligned.
const columnAlignment = (grid, column) => grid[0][column].attrs.alignment ?? null

// A table node from a grid of cells. The first row becomes the header row
// with header cells; the other rows get body cells.
function buildTable(schema, table, grid) {
  const t = types(schema)
  const rows = grid.map((cells, index) => {
    const cellType = index === 0 ? t.header : t.cell
    const content = cells.map(cell => cell.type === cellType ? cell : cellType.create(cell.attrs, cell.content, cell.marks))
    return (index === 0 ? t.headerRow : t.row).create(null, content)
  })
  return table.type.create(table.attrs, rows)
}

const emptyCell = (schema, alignment, header = false) => types(schema)[header ? 'header' : 'cell'].createAndFill({ alignment })

// Replaces the table with one built from `grid` and puts the cursor in the
// cell at `row` and `column`, at `offset` in its text or at its end.
function replaceTable(state, context, grid, { row, column, offset = 1 }) {
  const table = buildTable(state.schema, context.table, grid)
  const tr = state.tr.replaceWith(context.pos, context.pos + context.table.nodeSize, table)
  const map = TableMap.get(table)
  const cellRow = Math.max(0, Math.min(row, map.height - 1))
  const cellColumn = Math.max(0, Math.min(column, map.width - 1))
  const cellPos = context.tableStart + map.map[cellRow * map.width + cellColumn]
  const cell = table.nodeAt(cellPos - context.tableStart)
  // Inside the cell's paragraph: the cell's position, plus one for the cell
  // and one for the paragraph.
  const paragraphEnd = cellPos + cell.content.size
  const target = Math.min(cellPos + 1 + offset, paragraphEnd)
  return tr.setSelection(TextSelection.near(tr.doc.resolve(target))).scrollIntoView()
}

// Whether each command can run, and the alignment of the selected columns,
// for the app's menus. Null outside a table.
export function tableState(state) {
  const context = tableAt(state)
  if (!context) return null
  const { top, bottom, left, right, map } = context
  const grid = gridOf(context.table, map)
  const alignments = new Set()
  for (let column = left; column < right; column += 1) alignments.add(columnAlignment(grid, column) ?? 'left')
  const bodyRows = map.height - 1
  const selectedBodyRows = bottom - Math.max(top, 1)
  return {
    rows: map.height,
    columns: map.width,
    row: context.row,
    column: context.column,
    canInsertRowAbove: top > 0,
    canDeleteRow: top > 0 && bodyRows - selectedBodyRows >= 1,
    canDeleteColumn: right - left < map.width,
    canMoveRowUp: top > 1,
    canMoveRowDown: top > 0 && bottom < map.height,
    canMoveColumnLeft: left > 0,
    canMoveColumnRight: right < map.width,
    alignment: alignments.size === 1 ? [...alignments][0] : '',
  }
}

// A command that changes the table around the selection. `change` gets the
// table and its grid and returns the new grid and the cell for the cursor,
// or null when it cannot run.
const tableCommand = change => (state, dispatch) => {
  const context = tableAt(state)
  if (!context) return false
  const result = change(context, gridOf(context.table, context.map), state.schema)
  if (!result) return false
  dispatch?.(replaceTable(state, context, result.grid, result.cursor))
  return true
}

function insertRow(atBottom) {
  return tableCommand(({ top, bottom, column }, grid, schema) => {
    const index = atBottom ? bottom : top
    if (index === 0) return null
    const cells = grid[0].map((_, columnIndex) => emptyCell(schema, columnAlignment(grid, columnIndex)))
    return { grid: [...grid.slice(0, index), cells, ...grid.slice(index)], cursor: { row: index, column } }
  })
}

function insertColumn(atRight) {
  return tableCommand(({ left, right, row }, grid, schema) => {
    const index = atRight ? right : left
    const next = grid.map((cells, rowIndex) => [...cells.slice(0, index), emptyCell(schema, null, rowIndex === 0), ...cells.slice(index)])
    return { grid: next, cursor: { row, column: index } }
  })
}

const deleteRow = tableCommand(({ top, bottom, column }, grid) => {
  if (top === 0 || grid.length - (bottom - top) < 2) return null
  return { grid: [...grid.slice(0, top), ...grid.slice(bottom)], cursor: { row: Math.min(top, grid.length - (bottom - top) - 1), column } }
})

const deleteColumn = tableCommand(({ left, right, row }, grid) => {
  const width = grid[0].length
  if (right - left >= width) return null
  return { grid: grid.map(cells => [...cells.slice(0, left), ...cells.slice(right)]), cursor: { row, column: Math.min(left, width - (right - left) - 1) } }
})

// Moves the selected rows one row up or down. The row they pass moves to
// the other side of them. The header row stays first.
function moveRows(direction) {
  return tableCommand(({ top, bottom, row, column, offset }, grid) => {
    if (top === 0 || (direction < 0 ? top < 2 : bottom >= grid.length)) return null
    const rows = [...grid]
    const block = rows.splice(top, bottom - top)
    rows.splice(top + direction, 0, ...block)
    return { grid: rows, cursor: { row: row + direction, column, offset } }
  })
}

function moveColumns(direction) {
  return tableCommand(({ left, right, row, column, offset }, grid) => {
    if (direction < 0 ? left < 1 : right >= grid[0].length) return null
    const next = grid.map((cells) => {
      const moved = [...cells]
      const block = moved.splice(left, right - left)
      moved.splice(left + direction, 0, ...block)
      return moved
    })
    return { grid: next, cursor: { row, column: column + direction, offset } }
  })
}

// Sets the alignment of the selected columns: 'left', 'center' or 'right'.
// Every cell of the column gets it, as the editor shows each cell's own.
function align(alignment) {
  return (state, dispatch) => {
    const context = tableAt(state)
    if (!context) return false
    const { map, tableStart, table, left, right } = context
    const tr = state.tr
    for (let row = 0; row < map.height; row += 1) {
      for (let column = left; column < right; column += 1) {
        const offset = map.map[row * map.width + column]
        const cell = table.nodeAt(offset)
        if (cell.attrs.alignment !== alignment) tr.setNodeMarkup(tableStart + offset, null, { ...cell.attrs, alignment })
      }
    }
    if (tr.docChanged) dispatch?.(tr)
    return true
  }
}

function deleteTable(state, dispatch) {
  const context = tableAt(state)
  if (!context) return false
  if (dispatch) {
    const tr = state.tr.delete(context.pos, context.pos + context.table.nodeSize)
    dispatch(tr.setSelection(Selection.near(tr.doc.resolve(Math.min(context.pos, tr.doc.content.size)))).scrollIntoView())
  }
  return true
}

// Parses a table size such as "3x4", columns by rows with the header row.
export function tableSize(payload) {
  const match = /^(\d+)x(\d+)$/.exec(String(payload ?? ''))
  const clamp = value => Math.max(1, Math.min(20, value))
  return match ? { columns: clamp(Number(match[1])), rows: Math.max(2, clamp(Number(match[2]))) } : { columns: 3, rows: 3 }
}

// Inserts an empty table without column alignments, `---`, and puts the
// cursor in its first header cell. A table cannot go inside a table.
export function insertTable(payload) {
  return (state, dispatch) => {
    if (isInTable(state)) return false
    const { columns, rows } = tableSize(payload)
    const t = types(state.schema)
    if (!t.table) return false
    const grid = Array.from({ length: rows }, (_, row) => Array.from({ length: columns }, () => emptyCell(state.schema, null, row === 0)))
    const table = buildTable(state.schema, { type: t.table, attrs: null }, grid)
    if (dispatch) {
      const tr = state.tr.replaceSelectionWith(table)
      // The table may land after the paragraph with the cursor.
      let tablePos = null
      tr.doc.descendants((node, pos) => {
        if (tablePos === null && node === table) tablePos = pos
        return tablePos === null
      })
      const selection = Selection.findFrom(tr.doc.resolve(tablePos ?? state.selection.from), 1, true)
      if (selection) tr.setSelection(selection)
      dispatch(tr.scrollIntoView())
    }
    return true
  }
}

// The commands that the app sends, by name.
export const tableCommands = {
  insertRowAbove: insertRow(false),
  insertRowBelow: insertRow(true),
  insertColumnLeft: insertColumn(false),
  insertColumnRight: insertColumn(true),
  deleteRow,
  deleteColumn,
  deleteTable,
  moveRowUp: moveRows(-1),
  moveRowDown: moveRows(1),
  moveColumnLeft: moveColumns(-1),
  moveColumnRight: moveColumns(1),
  alignLeft: align('left'),
  alignCenter: align('center'),
  alignRight: align('right'),
}

// Whether the cursor is in the last cell of its table.
export function inLastCell(state) {
  const context = tableAt(state)
  return !!context && !(state.selection instanceof CellSelection) && context.row === context.map.height - 1 && context.column === context.map.width - 1
}

// Tab goes to the next cell and selects its text, as in Numbers. In the last
// cell it adds a row and goes to the row's first cell; see `inLastCell`.
// Tab never leaves the table.
export function nextCell(state, dispatch) {
  if (!isInTable(state)) return false
  if (goToNextCell(1)(state, dispatch)) return true
  if (!inLastCell(state)) return true
  const context = tableAt(state)
  const grid = gridOf(context.table, context.map)
  const cells = grid[0].map((_, column) => emptyCell(state.schema, columnAlignment(grid, column)))
  dispatch?.(replaceTable(state, context, [...grid, cells], { row: grid.length, column: 0 }))
  return true
}

// Shift-Tab goes to the previous cell, and stays in the first cell.
export function previousCell(state, dispatch) {
  if (!isInTable(state)) return false
  goToNextCell(-1)(state, dispatch)
  return true
}

// Return goes to the cell below, with the cursor at the end of its text, as
// in Numbers. This also works when text in one cell is selected, as after
// Tab. In the last row, or with several cells selected, it lets the editor
// leave the table.
export function cellBelow(state, dispatch) {
  const context = tableAt(state)
  if (!context || state.selection instanceof CellSelection || context.row >= context.map.height - 1) return false
  if (cellPosAt(state.doc, state.selection.from) !== cellPosAt(state.doc, state.selection.to)) return false
  const cellPos = context.tableStart + context.map.map[(context.row + 1) * context.map.width + context.column]
  const cell = state.doc.nodeAt(cellPos)
  dispatch?.(state.tr.setSelection(TextSelection.near(state.doc.resolve(cellPos + cell.content.size))).scrollIntoView())
  return true
}
