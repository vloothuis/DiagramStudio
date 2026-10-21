// Helpers for the app's document outline. The app finds headings and diagrams
// in the Markdown text and refers to them by their position among the
// headings or diagrams; the editor finds the matching nodes here.

const normalize = (text) => String(text ?? '').replace(/\s+/g, ' ').trim()

// Returns the index of the heading an outline item refers to, or -1. The
// editor can count headings differently from the app, for example a heading
// in a list item, so the text and level confirm the match. Otherwise the
// nearest heading with the same text and level is used.
export function matchHeading(headings, target) {
  const matches = (heading) => heading && heading.level === target.level && normalize(heading.text) === normalize(target.text)
  if (matches(headings[target.index])) return target.index
  let best = -1
  headings.forEach((heading, index) => {
    if (matches(heading) && (best < 0 || Math.abs(index - target.index) < Math.abs(best - target.index))) best = index
  })
  if (best >= 0) return best
  return headings.length ? Math.min(Math.max(target.index, 0), headings.length - 1) : -1
}

// Returns the index of the last start at or before a position, or -1 when the
// position is before the first start. Starts are in ascending order.
export function sectionAt(starts, position) {
  let section = -1
  for (const [index, start] of starts.entries()) {
    if (start > position) break
    section = index
  }
  return section
}
