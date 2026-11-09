// Undo support for the two editors. Each editor keeps its own undo history.
// This names its steps for the Edit menu, as in "Undo Typing", and makes the
// diagram inspector's changes one undo step in the Markdown editor.
import { closeHistory } from '@milkdown/kit/prose/history'

// The names of the steps in an editor's undo and redo stacks, newest last.
// The editor's history decides the steps; the names follow its depths, so a
// step without a known name gets an empty name.
export function createUndoNames() {
  let undoNames = []
  let redoNames = []
  const fit = (names, depth) => {
    const kept = names.slice(Math.max(0, names.length - depth))
    return [...Array(depth - kept.length).fill(''), ...kept]
  }
  return {
    // Records a change. `kind` is 'undo', 'redo' or 'edit'. An edit that
    // made the undo stack deeper started a new step called `name`.
    record(kind, name, { undoDepth, redoDepth, previousUndoDepth }) {
      if (kind === 'undo' && undoNames.length) redoNames.push(undoNames.pop())
      else if (kind === 'redo' && redoNames.length) undoNames.push(redoNames.pop())
      else if (kind === 'edit' && undoDepth > previousUndoDepth) undoNames.push(name)
      undoNames = fit(undoNames, undoDepth)
      redoNames = fit(redoNames, redoDepth)
    },
    reset() {
      undoNames = []
      redoNames = []
    },
    // What the app needs for the Edit menu's Undo and Redo items.
    state(undoDepth, redoDepth) {
      undoNames = fit(undoNames, undoDepth)
      redoNames = fit(redoNames, redoDepth)
      return { canUndo: undoDepth > 0, canRedo: redoDepth > 0, undoName: undoNames.at(-1) ?? '', redoName: redoNames.at(-1) ?? '' }
    },
  }
}

// The name of a CodeMirror change, from the user event of its transaction.
export function codeMirrorChangeName(transaction) {
  if (transaction.isUserEvent('input.paste')) return 'Paste'
  if (transaction.isUserEvent('delete.cut')) return 'Cut'
  if (transaction.isUserEvent('input.replace.all')) return 'Replace All'
  if (transaction.isUserEvent('input.replace')) return 'Replace'
  if (transaction.isUserEvent('input') || transaction.isUserEvent('delete')) return 'Typing'
  return ''
}

// The transaction meta that names a ProseMirror change.
export const changeNameMeta = 'diagramStudioChangeName'

// The name of a ProseMirror change. `typing` tells whether the change came
// from typing rather than a command key or a toolbar command. `pending` is
// the name that the event or command that made the change gave it.
export function proseMirrorChangeName(transaction, typing, pending = '') {
  const name = transaction.getMeta(changeNameMeta)
  if (typeof name === 'string') return name
  if (pending) return pending
  const event = transaction.getMeta('uiEvent')
  if (event === 'paste') return 'Paste'
  if (event === 'cut') return 'Cut'
  return typing && !event ? 'Typing' : ''
}

// Prepares the Markdown editor's transactions for changes from the diagram
// inspector. All changes in one visit to a diagram, named by `session`, join
// one undo step: the first one closes the previous step, and all of them get
// the time of the first, so the history does not split them by time.
export function createDiagramChanges() {
  let currentSession = null
  let time = 0
  return (transaction, session) => {
    if (session !== currentSession) {
      currentSession = session
      time = Date.now()
      transaction = closeHistory(transaction)
    }
    return transaction.setTime(time).setMeta(changeNameMeta, 'Diagram Change')
  }
}

// The names of the Markdown editor's formatting commands, from the toolbar
// and the keys, as in Pages: "Undo Bold".
const commandNames = {
  bold: 'Bold', italic: 'Italic', strikethrough: 'Strikethrough', inlineCode: 'Code', link: 'Link',
  heading: 'Paragraph Style', paragraph: 'Paragraph Style', codeBlock: 'Paragraph Style',
  bulletList: 'List', orderedList: 'List', taskList: 'List', quote: 'Block Quote',
  horizontalRule: 'Horizontal Line', insertTable: 'Insert Table', insertPlantUML: 'Insert Diagram', insertMermaid: 'Insert Diagram', insertDiagram: 'Insert Diagram',
  insertRowAbove: 'Insert Row', insertRowBelow: 'Insert Row', insertColumnLeft: 'Insert Column', insertColumnRight: 'Insert Column',
  deleteRow: 'Delete Row', deleteColumn: 'Delete Column', deleteTable: 'Delete Table',
  moveRowUp: 'Move Row', moveRowDown: 'Move Row', moveColumnLeft: 'Move Column', moveColumnRight: 'Move Column',
  alignLeft: 'Align Left', alignCenter: 'Align Centre', alignRight: 'Align Right',
  smartQuotes: 'Smart Quotes', straightQuotes: 'Straight Quotes',
}

// The name of a change that a command of the Markdown editor makes.
export function commandChangeName(command) {
  return commandNames[command] ?? ''
}

// The name of a change that a key with ⌘ makes, such as Bold for ⌘B.
export function keyChangeName(event) {
  if (!event.metaKey || event.ctrlKey || event.altKey || event.shiftKey) return ''
  return { b: 'Bold', i: 'Italic' }[String(event.key).toLowerCase()] ?? ''
}

// The name of a change from one of WebKit's input events. Edit > Delete
// deletes the selection with `deleteContent`; the Delete key deletes in a
// direction and counts as typing, as in TextEdit.
export function inputChangeName(inputType) {
  return { insertFromPaste: 'Paste', deleteByCut: 'Cut', deleteContent: 'Delete' }[inputType] ?? ''
}

// The name for the next change, which an event or a command gives before
// the change happens. It lasts until the change or, when there is none,
// for a moment.
export function createPendingName(later = action => setTimeout(action, 100)) {
  let name = ''
  let generation = 0
  return {
    set(value) {
      name = value
      const current = generation += 1
      later(() => { if (generation === current) name = '' })
    },
    take() {
      const value = name
      name = ''
      return value
    },
  }
}
