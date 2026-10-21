// Diagram fences show as cards, not as code. ProseMirror still treats a code
// block as text, so without help the cursor could move into a card and type
// into its hidden source. These rules make a diagram act like an image block:
// the arrow keys select it as a whole, Backspace and Delete next to it select
// it first, a selected diagram is deleted like other content, and a selection
// that ends inside a diagram takes the whole diagram.
import { keymap } from '@milkdown/kit/prose/keymap'
import { NodeSelection, Plugin, Selection, TextSelection } from '@milkdown/kit/prose/state'

// The diagram block that holds a position, as { node, pos }, or null.
function diagramAround($pos, isDiagram) {
  for (let depth = $pos.depth; depth > 0; depth -= 1) {
    const node = $pos.node(depth)
    if (isDiagram(node)) return { node, pos: $pos.before(depth) }
  }
  return null
}

// A text position just outside a block, searching forward (1) or back (-1),
// or the block's edge when there is no text that way.
function outside(doc, block, direction) {
  const edge = direction > 0 ? block.pos + block.node.nodeSize : block.pos
  return Selection.findFrom(doc.resolve(edge), direction, true)?.head ?? edge
}

// The selection with the diagram rules applied, or null when it is fine.
// `created` tells whether the change added text, as when typing ```plantuml
// creates a new, empty diagram; the cursor then goes after it.
export function fixDiagramSelection(state, isDiagram, created = false) {
  const { selection, doc } = state
  if (!(selection instanceof TextSelection)) return null
  const head = diagramAround(selection.$head, isDiagram)
  const anchor = diagramAround(selection.$anchor, isDiagram)
  if (!head && !anchor) return null
  if (selection.empty) {
    if (created && head.node.textContent === '') {
      const after = head.pos + head.node.nodeSize
      const next = doc.resolve(after).nodeAfter
      const tr = state.tr
      if (!next?.isTextblock) tr.insert(after, state.schema.nodes.paragraph.create())
      return tr.setSelection(TextSelection.create(tr.doc, after + 1))
    }
    return state.tr.setSelection(NodeSelection.create(doc, head.pos))
  }
  // A range takes each diagram it touches whole.
  const forward = selection.head > selection.anchor
  const anchorPos = anchor ? outside(doc, anchor, forward ? -1 : 1) : selection.anchor
  const headPos = head ? outside(doc, head, forward ? 1 : -1) : selection.head
  return state.tr.setSelection(TextSelection.create(doc, anchorPos, headPos))
}

// The diagram right before (-1) or after (1) the textblock with the cursor,
// when the cursor is at that edge of the textblock.
function diagramNextToCursor(state, direction, isDiagram) {
  const { selection } = state
  if (!(selection instanceof TextSelection) || !selection.empty) return null
  const { $head } = selection
  if (!$head.parent.isTextblock || $head.depth === 0) return null
  if (direction < 0 ? $head.parentOffset > 0 : $head.parentOffset < $head.parent.content.size) return null
  const $edge = state.doc.resolve(direction < 0 ? $head.before() : $head.after())
  const node = direction < 0 ? $edge.nodeBefore : $edge.nodeAfter
  if (!node || !isDiagram(node)) return null
  return { node, pos: direction < 0 ? $edge.pos - node.nodeSize : $edge.pos, textblock: $head.parent, textblockPos: $head.before() }
}

// Selects the diagram next to the cursor. Backspace and Delete in an empty
// paragraph next to it remove the paragraph too, as with an image.
function selectDiagram(direction, isDiagram, removesEmpty, vertical) {
  return (state, dispatch, view) => {
    // Up and Down leave a textblock only from its first or last line.
    if (vertical && view && !view.endOfTextblock(direction < 0 ? 'up' : 'down')) return false
    const found = diagramNextToCursor(state, direction, isDiagram)
    if (!found) return false
    if (dispatch) {
      const tr = state.tr
      let pos = found.pos
      if (removesEmpty && found.textblock.content.size === 0) {
        tr.delete(found.textblockPos, found.textblockPos + found.textblock.nodeSize)
        pos = tr.mapping.map(pos, direction < 0 ? -1 : 1)
      }
      dispatch(tr.setSelection(NodeSelection.create(tr.doc, pos)).scrollIntoView())
    }
    return true
  }
}

// The keys that select a diagram next to the cursor.
export function diagramBlockKeys(isDiagram) {
  return {
    ArrowUp: selectDiagram(-1, isDiagram, false, true),
    ArrowLeft: selectDiagram(-1, isDiagram, false, false),
    ArrowDown: selectDiagram(1, isDiagram, false, true),
    ArrowRight: selectDiagram(1, isDiagram, false, false),
    Backspace: selectDiagram(-1, isDiagram, true, false),
    Delete: selectDiagram(1, isDiagram, true, false),
  }
}

// The plugins with these rules. `isDiagram` tells whether a node is a
// diagram block.
export function diagramBlockPlugins(isDiagram) {
  return [
    keymap(diagramBlockKeys(isDiagram)),
    new Plugin({
      appendTransaction(transactions, _oldState, state) {
        if (!transactions.some(tr => tr.docChanged || tr.selectionSet)) return null
        const created = transactions.some(tr => tr.docChanged && tr.steps.some(step => step.slice?.size > 0))
        return fixDiagramSelection(state, isDiagram, created)
      },
    }),
  ]
}
