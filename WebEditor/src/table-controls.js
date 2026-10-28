// Crepe's own table controls, which show when the pointer is over a table:
// a handle above each column and before each row, with buttons for
// alignment and deletion, and plus buttons between rows and columns. Their
// buttons only have icons, so this gives them names for VoiceOver and the
// tooltip, and names their changes for the Edit menu, as the app's table
// commands do. The app sends the names, so they are localised.

export const defaultTableStrings = {
  alignLeft: 'Align Left',
  alignCenter: 'Align Centre',
  alignRight: 'Align Right',
  deleteRow: 'Delete Row',
  deleteColumn: 'Delete Column',
  insertRow: 'Insert Row',
  insertColumn: 'Insert Column',
  moveRow: 'Move Row',
  moveColumn: 'Move Column',
}

// The app's strings, with the fallbacks for any that it left out.
export function tableStrings(fromApp) {
  const strings = { ...defaultTableStrings }
  for (const key of Object.keys(strings)) {
    if (typeof fromApp?.[key] === 'string' && fromApp[key]) strings[key] = fromApp[key]
  }
  return strings
}

// What a control does, from the role of its handle and its place in the
// handle's buttons: the key of its name and the name of its undo step.
// The undo steps keep the English names of the app's table commands.
export function tableControl(role, index) {
  const key = {
    'col-drag-handle': ['alignLeft', 'alignCenter', 'alignRight', 'deleteColumn'][index],
    'row-drag-handle': ['deleteRow'][index],
    'x-line-drag-handle': index === 0 ? 'insertRow' : undefined,
    'y-line-drag-handle': index === 0 ? 'insertColumn' : undefined,
  }[role]
  return key ? { key, change: defaultTableStrings[key] } : null
}

// The undo step of a drag of a row or column handle.
export function tableDragChange(role) {
  return { 'col-drag-handle': defaultTableStrings.moveColumn, 'row-drag-handle': defaultTableStrings.moveRow }[role] ?? ''
}

// The control under an element of the page, with its handle's role.
function controlOf(element) {
  const button = element?.closest?.('.milkdown-table-block [data-role] button')
  if (!button) return null
  const handle = button.closest('[data-role]')
  const index = [...handle.querySelectorAll('button')].indexOf(button)
  return { button, control: tableControl(handle.dataset.role, index) }
}

// Names the buttons of the table controls in `root`.
export function labelTableControls(root, strings) {
  for (const button of root.querySelectorAll('.milkdown-table-block [data-role] button')) {
    const found = controlOf(button)
    if (!found?.control) continue
    const label = strings[found.control.key]
    if (button.getAttribute('aria-label') !== label) {
      button.setAttribute('aria-label', label)
      button.title = label
    }
  }
  for (const handle of root.querySelectorAll('.milkdown-table-block [data-role$="drag-handle"].cell-handle')) {
    const label = handle.dataset.role === 'col-drag-handle' ? strings.moveColumn : strings.moveRow
    if (handle.getAttribute('aria-label') !== label) {
      handle.setAttribute('aria-label', label)
      handle.title = label
    }
  }
}

// Names the changes of the table controls with `nameChange` before they
// happen: a press or click on a button, and a drop after a drag of a handle.
export function watchTableControls(root, strings, nameChange) {
  let dragChange = ''
  const named = (event) => {
    const found = controlOf(event.target)
    if (found?.control) nameChange(found.control.change)
  }
  root.addEventListener('pointerdown', named, true)
  root.addEventListener('click', named, true)
  root.addEventListener('dragstart', (event) => {
    dragChange = tableDragChange(event.target?.closest?.('.milkdown-table-block [data-role]')?.dataset.role)
  }, true)
  root.addEventListener('drop', () => {
    if (dragChange) nameChange(dragChange)
    dragChange = ''
  }, true)
  root.addEventListener('dragend', () => { dragChange = '' }, true)
  const observer = new MutationObserver(() => labelTableControls(root, strings))
  observer.observe(root, { childList: true, subtree: true })
  labelTableControls(root, strings)
  return observer
}
