// The list commands of the Markdown editor's toolbar: Bulleted List,
// Numbered List and Task List. In a list, a list button changes the kind of
// the innermost list around the selection, as in Pages and Word. The button
// of the list's own kind turns the selected items back into paragraphs.
// Outside a list the caller wraps the selection in a new list.
//
// Milkdown has a bullet_list and an ordered_list node. Their list_item
// nodes keep the kind as well, in `listType` and `label`, and Milkdown turns
// a bullet list whose first item says "ordered" into an ordered list. So a
// change sets both the list and its items. A task list is a bullet list
// whose items have a `checked` attribute from the GFM preset.
import { liftListItem } from '@milkdown/kit/prose/schema-list'

const listNames = ['bullet_list', 'ordered_list']

// The innermost list around the selection: its node, position and kind
// ('bullet', 'ordered' or 'task'), or null outside a list.
export function listAt(state) {
  const { $from, $to } = state.selection
  const range = $from.blockRange($to, (node) => listNames.includes(node.type.name))
  if (!range) return null
  const list = range.parent
  const pos = range.depth > 0 ? range.$from.before(range.depth) : -1
  if (pos < 0) return null
  return { node: list, pos, kind: listKind(list) }
}

function listKind(list) {
  if (list.type.name === 'ordered_list') return 'ordered'
  return list.firstChild?.attrs.checked != null ? 'task' : 'bullet'
}

// The command for a list button of `kind`. It returns false outside a list.
export function toggleList(kind) {
  return (state, dispatch) => {
    const list = listAt(state)
    if (!list) return false
    const { schema } = state
    if (list.kind === kind) return liftListItem(schema.nodes.list_item)(state, dispatch)
    if (!dispatch) return true

    const ordered = kind === 'ordered'
    const type = ordered ? schema.nodes.ordered_list : schema.nodes.bullet_list
    const attrs = ordered ? { order: 1, spread: list.node.attrs.spread } : { spread: list.node.attrs.spread }
    const tr = state.tr.setNodeMarkup(list.pos, type, attrs)
    const hasChecked = 'checked' in schema.nodes.list_item.spec.attrs
    list.node.forEach((item, offset, index) => {
      const itemAttrs = {
        ...item.attrs,
        listType: ordered ? 'ordered' : 'bullet',
        label: ordered ? `${index + 1}.` : '•',
      }
      if (hasChecked) itemAttrs.checked = kind === 'task' ? item.attrs.checked ?? false : null
      tr.setNodeMarkup(list.pos + 1 + offset, undefined, itemAttrs)
    })
    dispatch(tr.scrollIntoView())
    return true
  }
}

// Which list buttons show as on: those of the innermost list's kind.
export function listState(state) {
  const kind = listAt(state)?.kind
  return { bulletList: kind === 'bullet', orderedList: kind === 'ordered', taskList: kind === 'task' }
}
