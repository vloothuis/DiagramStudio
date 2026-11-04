// The editor's part of the app's assistant (see AssistantSession.swift and
// docs/assistant-design.md): the paragraph around the selection or a
// finding, a replacement in that paragraph as one undo step, and ghost
// text, a hint at the cursor that leaves the document unchanged.
//
// Offsets in a paragraph count UTF-16 units of its text, as JavaScript
// and NSString count them. In Milkdown a paragraph's text is the text of
// its text nodes; other inline nodes, such as images, have none.
import { Plugin, PluginKey, TextSelection } from '@milkdown/kit/prose/state'
import { Decoration, DecorationSet } from '@milkdown/kit/prose/view'

// MARK: Paragraph text

// The text of a Milkdown textblock, and the document position of each
// offset in it, so offsets can go back to positions.
export function textblockText(node, start) {
  let text = ''
  const positions = []
  node.forEach((child, offset) => {
    if (!child.isText) return
    for (let index = 0; index < child.text.length; index += 1) positions.push(start + offset + index)
    text += child.text
  })
  positions.push(start + node.content.size)
  return { text, positions }
}

// The position of an offset in a textblock's text.
function positionOf(block, offset) {
  return block.positions[Math.min(Math.max(0, offset), block.positions.length - 1)]
}

// The offset of a position in a textblock's text.
function offsetOf(block, position) {
  const index = block.positions.findIndex(value => value >= position)
  return index < 0 ? block.text.length : index
}

// The textblock at a position, with its text, or null outside one.
function textblockAt(doc, position) {
  const $position = doc.resolve(position)
  if (!$position.parent.isTextblock || $position.parent.type.spec.code) return null
  const start = $position.start()
  return { node: $position.parent, start, ...textblockText($position.parent, start) }
}

// The paragraph around a range of positions in Milkdown, with the range's
// offsets in it. Null when the range leaves the paragraph, is in a code
// block, or the paragraph has no text.
export function proseContext(doc, from, to) {
  const block = textblockAt(doc, from)
  if (!block || !block.text.trim()) return null
  if (to > block.start + block.node.content.size) return null
  const start = offsetOf(block, from)
  const end = offsetOf(block, to)
  return { paragraph: block.text, from: start, to: end, text: block.text.slice(start, end) }
}

// The occurrence of `expected` in `text` that holds `from` to `to`, or else
// the nearest one, as an offset; -1 when there is none.
export function occurrenceNear(text, expected, from, to = from) {
  if (!expected) return -1
  let best = -1
  let distance = Infinity
  for (let index = text.indexOf(expected); index >= 0; index = text.indexOf(expected, index + 1)) {
    const end = index + expected.length
    const gap = index <= from && to <= end ? 0 : Math.min(Math.abs(index - from), Math.abs(end - to))
    if (gap < distance) { best = index; distance = gap }
  }
  return best
}

// The transaction that replaces `expected` with `replacement` in the
// paragraph at the positions `from` to `to`, or null when the paragraph no
// longer has the text. The new text keeps the marks at its start.
export function proseReplacement(state, from, to, expected, replacement) {
  const block = textblockAt(state.doc, from)
  if (!block) return null
  const index = occurrenceNear(block.text, expected, offsetOf(block, from), offsetOf(block, to))
  if (index < 0) return null
  const start = positionOf(block, index)
  const end = positionOf(block, index + expected.length - 1) + 1
  const tr = state.tr.insertText(replacement, start, end)
  tr.setSelection(TextSelection.create(tr.doc, start, start + replacement.length))
  return tr.scrollIntoView()
}

// The line around a range of offsets in CodeMirror, with the range's
// offsets in it, or null when the range covers more than one line.
export function sourceContext(state, from, to) {
  const line = state.doc.lineAt(from)
  if (to > line.to || !line.text.trim()) return null
  return { paragraph: line.text, from: from - line.from, to: to - line.from, text: state.sliceDoc(from, to) }
}

// The transaction spec that replaces `expected` in the line of `from`, or
// null when the line no longer has it.
export function sourceReplacement(state, from, to, expected, replacement) {
  const line = state.doc.lineAt(from)
  const index = occurrenceNear(line.text, expected, from - line.from, Math.min(to, line.to) - line.from)
  if (index < 0) return null
  const start = line.from + index
  return { changes: { from: start, to: start + expected.length, insert: replacement }, selection: { anchor: start, head: start + replacement.length }, scrollIntoView: true }
}

// MARK: Ghost text

export const ghostTextKey = new PluginKey('ghostText')

// The text before and after the cursor that a request for ghost text
// sends: at most `before` and `after` characters, in whole paragraphs'
// text with line breaks between blocks.
export function ghostTextInput(state, before = 1500, after = 300) {
  const { selection, doc } = state
  if (!selection.empty || !selection.$head.parent.isTextblock || selection.$head.parent.type.spec.code) return null
  const head = selection.head
  return {
    before: doc.textBetween(Math.max(0, head - before), head, '\n', ' '),
    after: doc.textBetween(head, Math.min(doc.content.size, head + after), '\n', ' '),
  }
}

// Whether the cursor is at the end of a paragraph with some text, where a
// pause can ask for ghost text.
export function atParagraphEnd(state, minimum = 20) {
  const { selection } = state
  const parent = selection.$head.parent
  return selection.empty && parent.isTextblock && !parent.type.spec.code && selection.$head.parentOffset === parent.content.size && parent.textContent.trim().length >= minimum
}

// The text that accepting ghost text inserts: with a space before it after
// a word, and without the space the model put at its start otherwise.
export function ghostInsertText(state, text) {
  const before = state.doc.textBetween(Math.max(0, state.selection.head - 1), state.selection.head)
  const trimmed = text.replace(/^\s+/, '')
  return before && !/\s/.test(before) && !/^[.,;:!?)]/.test(trimmed) ? ` ${trimmed}` : trimmed
}

// Shows ghost text at the cursor as a widget, which is not part of the
// document. Any change of the document or the selection removes it. With
// `mode()` 'tab', Tab accepts it; Escape dismisses it. `onPause` asks for
// ghost text after a pause in typing at the end of a paragraph, while
// `pauses()` is true.
export function ghostTextPlugin({ mode, pauses, onPause, accept, pause = 2000 }) {
  return new Plugin({
    key: ghostTextKey,
    state: {
      init: () => null,
      apply(tr, value) {
        const meta = tr.getMeta(ghostTextKey)
        if (meta !== undefined) return meta
        if (!value || tr.docChanged || tr.selectionSet) return null
        return value
      },
    },
    props: {
      decorations(state) {
        const value = ghostTextKey.getState(state)
        if (!value) return null
        return DecorationSet.create(state.doc, [Decoration.widget(value.position, () => {
          const span = document.createElement('span')
          span.className = 'ghost-text'
          span.textContent = value.text
          // The app reads the hint to VoiceOver.
          span.setAttribute('aria-hidden', 'true')
          return span
        }, { side: 1, key: `ghost-${value.text}` })])
      },
      handleKeyDown(view, event) {
        const value = ghostTextKey.getState(view.state)
        if (!value) return false
        if (event.key === 'Tab' && !event.shiftKey && !event.altKey && !event.metaKey && !event.ctrlKey && mode() === 'tab') {
          accept(view, value)
          return true
        }
        if (event.key === 'Escape' && !event.altKey) {
          view.dispatch(view.state.tr.setMeta(ghostTextKey, null).setMeta('addToHistory', false))
          return true
        }
        return false
      },
    },
    view() {
      let timer = 0
      return {
        update(view, previous) {
          if (view.state.doc.eq(previous.doc)) return
          clearTimeout(timer)
          if (!pauses() || mode() === 'off') return
          timer = setTimeout(() => {
            if (atParagraphEnd(view.state) && !ghostTextKey.getState(view.state)) onPause(view)
          }, pause)
        },
        destroy() { clearTimeout(timer) },
      }
    },
  })
}
