// The range of a line of the source editor that a click on a diagram
// element selects: the line's text without its indent, or the empty line
// itself. `number` counts from 1. Returns { from, to }, or null for a line
// that the text does not have. `doc` is a CodeMirror text.
export function sourceLineRange(doc, number) {
  if (!Number.isInteger(number) || number < 1 || number > doc.lines) return null
  const line = doc.line(number)
  const indent = line.text.length - line.text.trimStart().length
  const end = line.from + line.text.trimEnd().length
  return { from: Math.min(line.from + indent, end), to: end }
}
