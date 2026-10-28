// Keeps the text of the tables that an edit did not touch. Milkdown writes
// the whole document again after each edit, and it pads every table's cells
// to line up the pipes. A table that was written without padding, or by
// another tool, would then change in the file although nobody edited it.
//
// When a document opens, this remembers each table at the top level as
// Milkdown writes it and as the file has it. After an edit, a table that
// Milkdown writes exactly as before is untouched, so it gets its text from
// the file back. A table that was edited keeps Milkdown's form, which stays
// the same on later saves.

// The text of the tables at the top level of the Markdown, as remark finds them.
export function topLevelTables(markdown, remark) {
  const tree = remark.parse(markdown)
  return tree.children
    .filter(node => node.type === 'table' && node.position)
    .map(node => markdown.slice(node.position.start.offset, node.position.end.offset))
}

const withoutTrailingNewlines = text => text.replace(/\n+$/, '')

// Replaces each occurrence of `block` in `text` that is a whole block with
// `replacement`. Milkdown puts a blank line between top-level blocks, so a
// whole block starts and ends at a blank line or at the start or end of the
// text. The first rows of a table that got a row at the end therefore do not
// match.
function replaceBlock(text, block, replacement) {
  let result = ''
  let from = 0
  for (;;) {
    const index = text.indexOf(block, from)
    if (index < 0) break
    const end = index + block.length
    const startsBlock = index === 0 || text.slice(Math.max(0, index - 2), index) === '\n\n'
    const endsBlock = end === text.length || text.slice(end, end + 2) === '\n\n' || text.slice(end) === '\n'
    result += text.slice(from, index) + (startsBlock && endsBlock ? replacement : block)
    from = end
  }
  return result + text.slice(from)
}

// `normalize` writes a table's Markdown as Milkdown would: it parses it
// and serializes it again.
export function createTableSource(normalize) {
  // Milkdown's text of each table, and the file's.
  let originals = new Map()
  return {
    // Remembers the tables of a document that opened or reloaded.
    remember(markdown, remark) {
      originals = new Map()
      for (const original of topLevelTables(markdown, remark)) {
        const text = withoutTrailingNewlines(original)
        const normalized = withoutTrailingNewlines(normalize(text))
        if (normalized && normalized !== text && !originals.has(normalized)) originals.set(normalized, text)
      }
    },
    // Milkdown's Markdown with the file's text for each untouched table.
    restore(markdown) {
      let result = markdown
      for (const [normalized, original] of originals) {
        if (result.includes(normalized)) result = replaceBlock(result, normalized, original)
      }
      return result
    },
  }
}
