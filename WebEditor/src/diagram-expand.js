// The Expand Diagram button of the diagram cards. It shows in the top-right
// corner of a diagram while the pointer is over the card or the card has the
// keyboard focus. A click asks the app to show the diagram in the whole
// editor area. The app sends the button's text and its SF Symbols, so they
// are localised and look as in the app's menus; the page has fallbacks for
// a regular browser.

// The SF Symbols arrow.up.left.and.arrow.down.right and
// arrow.down.right.and.arrow.up.left, drawn as plain paths.
const fallbackIcon = path => 'data:image/svg+xml,' + encodeURIComponent(
  `<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 16 16"><path d="${path}" fill="none" stroke="#000" stroke-width="1.6" stroke-linecap="round" stroke-linejoin="round"/></svg>`,
)

export const defaultExpandStrings = {
  expand: 'Expand Diagram',
  collapse: 'Collapse Diagram',
  expandIcon: fallbackIcon('M2.5 6.5v-4h4M2.5 2.5l4.5 4.5M13.5 9.5v4h-4M13.5 13.5 9 9'),
  collapseIcon: fallbackIcon('M7 3v4H3M7 7 2.5 2.5M9 13V9h4M9 9l4.5 4.5'),
}

// The app's strings, with the fallbacks for any that it left out.
export function expandStrings(fromApp) {
  const strings = { ...defaultExpandStrings }
  for (const key of Object.keys(strings)) {
    if (typeof fromApp?.[key] === 'string' && fromApp[key]) strings[key] = fromApp[key]
  }
  return strings
}

// What the button of a card shows: Expand Diagram, or Collapse Diagram for
// the diagram that the app shows expanded.
export function expandButtonState(expanded, strings = defaultExpandStrings) {
  return {
    label: expanded ? strings.collapse : strings.expand,
    icon: expanded ? strings.collapseIcon : strings.expandIcon,
    expanded,
  }
}

// Sets the button's name, tooltip, state and symbol.
export function applyExpandButtonState(button, expanded, strings = defaultExpandStrings) {
  const state = expandButtonState(expanded, strings)
  button.setAttribute('aria-label', state.label)
  button.setAttribute('aria-expanded', String(state.expanded))
  button.title = state.label
  button.style.setProperty('--diagram-expand-icon', `url("${state.icon}")`)
  return state
}

// Tracks the diagram that View > Expand Diagram acts on: the selected
// diagram, or else the one under the pointer. `report` gets the index of
// that diagram, or -1, each time it changes. The pointer can leave the page
// for the menu bar, so it keeps the last diagram until it moves onto another
// part of the page.
export function createExpandTracker(report = () => {}) {
  let hovered = -1
  let selected = -1
  let expanded = -1
  let reported = -1
  const target = () => (selected >= 0 ? selected : hovered)
  const update = () => {
    const next = target()
    if (next === reported) return
    reported = next
    report(next)
  }
  return {
    get target() { return target() },
    get expanded() { return expanded },
    get hovered() { return hovered },
    // The pointer moved onto a card.
    hover(index) {
      hovered = index
      update()
    },
    // The pointer left a card. `leftPage` is true when it left the page.
    leave(index, leftPage = false) {
      if (leftPage || hovered !== index) return
      hovered = -1
      update()
    },
    // The selected diagram, or -1.
    select(index) {
      selected = index
      update()
    },
    // The diagram that the app shows expanded, or -1. Returns the diagram
    // that was expanded before, so the page can restore its button.
    setExpanded(index) {
      const previous = expanded
      expanded = index
      return previous
    },
  }
}
