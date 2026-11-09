// Edit > Convert to Smart Quotes and Convert to Straight Quotes. They change
// the straight quotes and apostrophes of the Markdown editor's prose to
// typographic ones, or back. Dashes and ellipses stay as they are: a dash
// that was typed as one cannot be told from one that was converted, so
// changing them back would not be safe.
//
// Smart quotes follow pandoc's `smart` extension, which reads quotes from
// left to right:
//
// - A quote opens when it does not follow a letter or digit, the next
//   character is not a space, and the quote is not inside a quote of the
//   same kind. It pairs with the first closing quote of its kind after it,
//   so a quote inside it must close first.
// - A double quote closes the open double quote. A single quote closes the
//   open single quote when no letter or digit follows it.
// - A single quote that does not open or close a pair is an apostrophe, ’,
//   as in don’t, ’90s and ’em. A double quote without a pair is “ when it
//   could open, and ” otherwise.
//
// The quotes of a paragraph pair with each other across marks, such as the
// quote marks around a word in italics. Code, links that show their address,
// and other inline nodes are left out but still count as context.
// Code blocks, diagrams and front matter are not prose and stay as they are.

const singleOpening = new Set(["'", '‘'])
const singleClosing = new Set(["'", '’'])
const doubleOpening = new Set(['"', '“'])
const doubleClosing = new Set(['"', '”'])
const singles = new Set(["'", '‘', '’', '‚', '‛'])
const doubles = new Set(['"', '“', '”', '„', '‟'])

// The character that stands for code and other inline nodes: not a letter,
// a digit or a space, as pandoc sees code next to a quote.
export const opaque = '￼'

// Quotes nest deeper than this only in made-up text; a deeper quote does not
// pair, so the parser cannot run out of stack.
const maximumDepth = 200

const isWordCharacter = character => character !== undefined && /[\p{L}\p{N}]/u.test(character)
const isSpace = character => character === undefined || /\s/u.test(character)

// The changes that make the straight quotes of `text` typographic: an array
// of [index, character]. Only the characters for which `editable(index)` is
// true change; the others are context.
export function smartQuotes(text, editable = () => true) {
  const changes = []
  const set = (index, character) => {
    if (text[index] !== character && (text[index] === "'" || text[index] === '"') && editable(index)) changes.push([index, character])
  }
  // Where a quote that opens at `start` - 1 closes, or -1 when it does not.
  const closings = { single: new Map(), double: new Map() }

  const canOpen = (index, inside) => {
    const character = text[index]
    const kind = singleOpening.has(character) ? 'single' : doubleOpening.has(character) ? 'double' : null
    if (!kind || kind === inside) return null
    if (isWordCharacter(text[index - 1]) || isSpace(text[index + 1])) return null
    return kind
  }

  const closesAt = (index, kind) => kind === 'double'
    ? doubleClosing.has(text[index])
    : singleClosing.has(text[index]) && !isWordCharacter(text[index + 1])

  // The index of the quote that closes a quote of `kind` whose text starts
  // at `start`, or -1. A single quote holds at least one character.
  function closing(start, kind, depth) {
    const known = closings[kind].get(start)
    if (known !== undefined) return known
    let result = -1
    if (depth < maximumDepth) {
      let index = start
      while (index < text.length) {
        if ((kind === 'double' || index > start) && closesAt(index, kind)) { result = index; break }
        index = next(index, kind, depth)
      }
    }
    closings[kind].set(start, result)
    return result
  }

  // The index after the character or the quoted text at `index`, inside a
  // quote of `inside`.
  function next(index, inside, depth) {
    const kind = canOpen(index, inside)
    if (kind) {
      const end = closing(index + 1, kind, depth + 1)
      if (end >= 0) return end + 1
    }
    return index + 1
  }

  // Sets the quotes from `index` up to `end`, inside a quote of `inside`.
  function convert(index, end, inside, depth) {
    while (index < end) {
      const character = text[index]
      const kind = canOpen(index, inside)
      const close = kind ? closing(index + 1, kind, depth + 1) : -1
      if (close >= 0) {
        set(index, kind === 'double' ? '“' : '‘')
        set(close, kind === 'double' ? '”' : '’')
        convert(index + 1, close, kind, depth + 1)
        index = close + 1
        continue
      }
      if (character === "'") set(index, '’')
      else if (character === '"') set(index, kind === 'double' ? '“' : '”')
      index += 1
    }
  }

  convert(0, text.length, null, 0)
  return changes
}

// The changes that make the typographic quotes of `text` straight, as
// `smartQuotes` returns them. Low quotes, such as „ in German, become
// straight too.
export function straightQuotes(text, editable = () => true) {
  const changes = []
  for (let index = 0; index < text.length; index += 1) {
    const character = text[index]
    if (character === "'" || character === '"' || !editable(index)) continue
    if (singles.has(character)) changes.push([index, "'"])
    else if (doubles.has(character)) changes.push([index, '"'])
  }
  return changes
}

// MARK: Markdown editor

// Whether a text node is prose: not code, and not the address of a link
// that shows it, as an autolink does.
function isProse(node) {
  if (node.marks.some(mark => mark.type.spec.code)) return false
  const link = node.marks.find(mark => mark.type.name === 'link')
  if (!link) return true
  const href = String(link.attrs.href ?? '')
  return ![node.text, `http://${node.text}`, `https://${node.text}`, `mailto:${node.text}`].includes(href)
}

// The text of a textblock, one character for each position in it, and the
// marks of its prose characters. Code and inline nodes become `opaque`; a
// hard break becomes a line break.
function blockText(block) {
  let text = ''
  const marks = []
  block.forEach((child) => {
    if (child.isText && isProse(child)) {
      for (let index = 0; index < child.text.length; index += 1) marks[text.length + index] = child.marks
      text += child.text
    } else if (child.isText) text += opaque.repeat(child.text.length)
    else text += child.type.name === 'hardbreak' ? '\n' : opaque.repeat(child.nodeSize)
  })
  return { text, marks }
}

// The transaction that converts the quotes of the selection, or of the whole
// document when nothing is selected, to `style`: 'smart' or 'straight'. Or
// null when no quote changes. The selection keeps its place, as each quote
// is one character either way.
export function quotesTransaction(state, style) {
  const { selection } = state
  const ranges = selection.empty ? [{ from: 0, to: state.doc.content.size }] : selection.ranges.map(range => ({ from: range.$from.pos, to: range.$to.pos }))
  const convert = style === 'straight' ? straightQuotes : smartQuotes
  const tr = state.tr
  state.doc.descendants((node, pos) => {
    if (!node.isTextblock) return true
    if (node.type.spec.code) return false
    const start = pos + 1
    if (!ranges.some(range => range.from < start + node.content.size && range.to > start)) return false
    const { text, marks } = blockText(node)
    const editable = index => marks[index] !== undefined && ranges.some(range => start + index >= range.from && start + index < range.to)
    for (const [index, character] of convert(text, editable)) {
      tr.replaceWith(start + index, start + index + 1, state.schema.text(character, marks[index]))
    }
    return false
  })
  return tr.docChanged ? tr : null
}
