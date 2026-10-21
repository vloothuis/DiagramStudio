// The kill ring of Cocoa text: ⌃K deletes to the end of the line and keeps
// the text, and ⌃Y inserts it again. Kills in a row add to the same text.
// WebKit has a kill ring of its own, but JavaScript cannot read it, and
// ProseMirror loses the line breaks when WebKit yanks more than one line. So
// both editors handle ⌃K and ⌃Y here. The text stays in the page; the
// system's kill ring does not see it.
import { EditorSelection } from '@codemirror/state'
import { joinForward } from '@milkdown/kit/prose/commands'
import { Fragment, Slice } from '@milkdown/kit/prose/model'

export function createKillRing() {
  let text = ''
  // The editor state after the last kill. A kill from that state follows it
  // directly, so its text is added to the text before.
  let stateAfterKill = null
  return {
    get text() { return text },
    kill(killed, stateBefore, stateAfter) {
      text = stateBefore === stateAfterKill ? text + killed : killed
      stateAfterKill = stateAfter
    },
  }
}

// CodeMirror: deletes each selection, or from each cursor to the end of its
// line. A cursor at the end of a line deletes the line break.
export function codeMirrorKill(state) {
  const killed = []
  const spec = state.changeByRange(range => {
    let { from, to } = range
    if (range.empty) {
      const line = state.doc.lineAt(from)
      to = from < line.to ? line.to : line.number < state.doc.lines ? state.doc.line(line.number + 1).from : from
    }
    if (from < to) killed.push(state.sliceDoc(from, to))
    return { changes: { from, to }, range: EditorSelection.cursor(from) }
  })
  if (!killed.length) return null
  return { text: killed.join(state.lineBreak), transaction: state.update(spec, { scrollIntoView: true, userEvent: 'delete.forward' }) }
}

export function codeMirrorYank(state, text) {
  if (!text) return null
  return state.update(state.replaceSelection(text), { scrollIntoView: true, userEvent: 'input' })
}

// The ⌃K and ⌃Y bindings for a CodeMirror editor.
export function codeMirrorKillKeymap(ring) {
  return [
    { key: 'Ctrl-k', run(view) {
      const result = codeMirrorKill(view.state)
      if (!result) return true
      const before = view.state
      view.dispatch(result.transaction)
      ring.kill(result.text, before, view.state)
      return true
    } },
    { key: 'Ctrl-y', run(view) {
      const transaction = codeMirrorYank(view.state, ring.text)
      if (transaction) view.dispatch(transaction)
      return true
    } },
  ]
}

// ProseMirror: deletes the selection, or to the end of the paragraph. In a
// code block it deletes to the end of the line. At the end of a paragraph it
// joins the next one, as Cocoa deletes the paragraph break.
export function proseMirrorKill(state) {
  const { selection } = state
  if (!selection.empty) {
    return { text: state.doc.textBetween(selection.from, selection.to, '\n'), transaction: state.tr.deleteSelection().scrollIntoView() }
  }
  const { $head } = selection
  if (!$head.parent.isTextblock) return null
  let end = $head.end()
  if ($head.parent.type.spec.code) {
    const newline = $head.parent.textContent.indexOf('\n', $head.parentOffset)
    if (newline >= 0) end = $head.start() + Math.max(newline, $head.parentOffset + 1)
  }
  if ($head.pos < end) {
    return { text: state.doc.textBetween($head.pos, end, '\n'), transaction: state.tr.delete($head.pos, end).scrollIntoView() }
  }
  let transaction = null
  joinForward(state, tr => { transaction = tr.scrollIntoView() })
  return transaction && { text: '\n', transaction }
}

// Inserts the text. Line breaks start new paragraphs, except in a code block.
export function proseMirrorYank(state, text) {
  if (!text) return null
  const { $from } = state.selection
  if (!text.includes('\n') || $from.parent.type.spec.code) return state.tr.insertText(text).scrollIntoView()
  const { schema } = state
  const paragraphs = text.split('\n').map(line => schema.nodes.paragraph.create(null, line ? schema.text(line) : null))
  return state.tr.replaceSelection(new Slice(Fragment.from(paragraphs), 1, 1)).scrollIntoView()
}

// The ⌃K and ⌃Y bindings for a ProseMirror keymap.
export function proseMirrorKillBindings(ring) {
  return {
    'Ctrl-k': (state, dispatch, view) => {
      const result = proseMirrorKill(state)
      if (result && dispatch) {
        dispatch(result.transaction)
        ring.kill(result.text, state, view ? view.state : null)
      }
      return true
    },
    'Ctrl-y': (state, dispatch) => {
      const transaction = proseMirrorYank(state, ring.text)
      if (transaction && dispatch) dispatch(transaction)
      return true
    },
  }
}
