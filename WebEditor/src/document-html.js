// Renders a Markdown document to HTML for the app's HTML and PDF export. It
// parses CommonMark with GFM, as Milkdown does, so tables, task lists and
// code blocks match the editor. The app runs the bundle in JavaScriptCore,
// without a DOM, and calls `imageSources` and then `documentHTML`.
import { fromMarkdown } from 'mdast-util-from-markdown'
import { gfmFromMarkdown } from 'mdast-util-gfm'
import { gfm } from 'micromark-extension-gfm'
import { frontmatter } from 'micromark-extension-frontmatter'
import { frontmatterFromMarkdown } from 'mdast-util-frontmatter'
import { toHast } from 'mdast-util-to-hast'
import { toHtml } from 'hast-util-to-html'

// Raw HTML in the Markdown is left out, so the export never loads scripts,
// frames or remote resources. YAML or TOML front matter at the start is
// metadata, as in the editor, so it is left out too.
const matters = ['yaml', 'toml']
function tree(markdown) {
  const mdast = fromMarkdown(markdown, { extensions: [gfm(), frontmatter(matters)], mdastExtensions: [gfmFromMarkdown(), frontmatterFromMarkdown(matters)] })
  mdast.children = mdast.children.filter(node => !matters.includes(node.type))
  return toHast(mdast)
}

function visit(node, callback, parent = null, index = 0) {
  callback(node, parent, index)
  node.children?.forEach((child, childIndex) => visit(child, callback, node, childIndex))
}

// The source of each image, as written or from its reference definition.
export function imageSources(markdown) {
  const sources = new Set()
  visit(tree(markdown), node => {
    if (node.type === 'element' && node.tagName === 'img' && node.properties.src) sources.add(node.properties.src)
  })
  return [...sources]
}

// The document's body. `images` maps an image source to a data URL to embed,
// or to `{ link: true }` to show a link instead. Other images are replaced by
// their description. `diagrams` maps a paragraph that holds only a key to the
// SVG that replaces it. `comments` are `{ number, from, to }`, UTF-16 offsets
// in `markdown`; see `markComments`.
export function documentHTML(markdown, { images = {}, diagrams = {}, comments = [] } = {}) {
  const root = tree(markdown)
  const replacements = []
  visit(root, (node, parent, index) => {
    if (!parent || node.type !== 'element') return
    if (node.tagName === 'img') {
      replacements.push([parent, index, image(node, images[node.properties.src])])
    } else if (node.tagName === 'p' && node.children.length === 1 && node.children[0].type === 'text') {
      const svg = diagrams[node.children[0].value.trim()]
      if (svg !== undefined) {
        replacements.push([parent, index, { type: 'element', tagName: 'figure', properties: { className: ['diagram'] }, children: [{ type: 'raw', value: svg }] }])
      }
    }
  })
  for (const [parent, index, replacement] of replacements) parent.children[index] = replacement
  if (comments.length) markComments(root, markdown, comments)
  // Raw nodes only come from `diagrams`; the Markdown's own HTML was dropped.
  return toHtml(root, { allowDangerousHtml: true })
}

function image(node, target) {
  const { src, alt } = node.properties
  if (typeof target === 'string') return { ...node, properties: { ...node.properties, src: target } }
  const text = { type: 'text', value: alt || (target?.link ? src : '') }
  if (target?.link) return { type: 'element', tagName: 'a', properties: { href: src }, children: [text] }
  return text
}

// MARK: Comments

// Marks the text of each comment with `<mark class="comment">`, and puts its
// number after its last mark as a link to `#comment-N`. A text node whose
// value is its slice of the Markdown is split at a comment's edges. Other
// text nodes, such as escapes, inline code and code blocks, are atomic: a
// comment that touches one marks all of it. A comment that marks no text
// gets its number before the next text, or after the last. A number that
// would land in a link or in code goes after it. The work is linear in the
// tree and the comments, plus a binary search per comment, so many
// comments on a long text stay fast. See docs/comments-design.md.
export function markComments(root, markdown, comments) {
  const pieces = []
  const walk = (node, inherited, link) => {
    const position = node.position?.start?.offset !== undefined ? node.position : inherited
    if (node.type === 'text') {
      // The line breaks between blocks have no position of their own.
      if (!position || !node.value || (!node.position && !node.value.trim())) return
      const start = position.start.offset, end = position.end.offset
      pieces.push({ node, start, end, exact: !node.position ? false : markdown.slice(start, end) === node.value, link })
      return
    }
    // A number must not land in a link or in code.
    const holds = !link && node.type === 'element' && (node.tagName === 'a' || node.tagName === 'code')
    node.children?.forEach(child => walk(child, position, holds ? node : link))
  }
  walk(root, null, null)
  if (!pieces.length) return

  // The pieces by their offset, which is the tree's order, and the furthest
  // end so far in that order.
  const order = pieces.map((_, index) => index).sort((a, b) => pieces[a].start - pieces[b].start || a - b)
  const reach = []
  for (const index of order) reach.push(Math.max(reach.at(-1) ?? -Infinity, pieces[index].end))
  // The first position in `order` from which `test` holds.
  const first = (test) => {
    let low = 0, high = order.length
    while (low < high) {
      const middle = (low + high) >> 1
      if (test(middle)) high = middle; else low = middle + 1
    }
    return low
  }

  // A comment covers its first and last piece in part, given as a range of
  // the piece's value, and the pieces between them whole. `whole` counts
  // the comments that cover a piece whole, as differences along `order`.
  const parts = pieces.map(() => [])
  const whole = new Array(order.length + 1).fill(0)
  const firstPiece = new Map(), lastPiece = new Map()
  const part = (comment, index) => {
    const piece = pieces[index], { from, to } = comment
    const range = piece.exact ? [Math.max(from, piece.start) - piece.start, Math.min(to, piece.end) - piece.start] : [0, piece.node.value.length]
    if (range[1] > range[0]) parts[index].push({ comment, range })
  }
  for (const comment of comments) {
    const low = first(k => reach[k] > comment.from)
    const high = first(k => pieces[order[k]].start >= comment.to)
    if (low >= high) continue
    part(comment, order[low])
    if (high - 1 > low) part(comment, order[high - 1])
    if (high - 1 > low + 1) { whole[low + 1] += 1; whole[high - 1] -= 1 }
    firstPiece.set(comment, order[low])
    lastPiece.set(comment, order[high - 1])
  }
  const covered = new Array(pieces.length).fill(0)
  let depth = 0
  order.forEach((index, k) => { depth += whole[k]; covered[index] = depth })

  // Numbers of comments that mark nothing, by the piece that they go before.
  const before = new Map()
  for (const comment of comments) {
    if (lastPiece.has(comment) && parts[lastPiece.get(comment)].some(cover => cover.comment === comment)) continue
    lastPiece.delete(comment)
    const k = first(k => pieces[order[k]].start >= comment.from)
    const after = k >= order.length
    const index = after ? order.at(-1) : order[k]
    const list = before.get(index) ?? { before: [], after: [] }
    list[after ? 'after' : 'before'].push(comment)
    before.set(index, list)
  }

  const replaced = new Map()
  const afterLink = new Map()
  pieces.forEach((piece, index) => {
    const point = before.get(index)
    if (!covered[index] && !parts[index].length && !point) return
    const nodes = []
    point?.before.forEach(comment => nodes.push(reference(comment)))
    const value = piece.node.value
    const edges = new Set([0, value.length])
    for (const { range } of parts[index]) { edges.add(range[0]); edges.add(range[1]) }
    const sorted = [...edges].sort((a, b) => a - b)
    for (let i = 0; i + 1 < sorted.length; i += 1) {
      const [a, b] = [sorted[i], sorted[i + 1]]
      const text = { type: 'text', value: value.slice(a, b) }
      const inside = parts[index].filter(({ range }) => range[0] <= a && range[1] >= b)
      if (!covered[index] && !inside.length) { nodes.push(text); continue }
      for (const { comment, range } of inside) {
        if (firstPiece.get(comment) === index && range[0] === a) {
          nodes.push({ type: 'element', tagName: 'span', properties: { id: `comment-ref-${comment.number}` }, children: [] })
        }
      }
      nodes.push({ type: 'element', tagName: 'mark', properties: { className: ['comment'] }, children: [text] })
      const ending = inside.filter(({ comment, range }) => lastPiece.get(comment) === index && range[1] === b).map(cover => reference(cover.comment))
      if (piece.link) {
        const list = afterLink.get(piece.link) ?? []
        list.push(...ending)
        afterLink.set(piece.link, list)
      } else {
        nodes.push(...ending)
      }
    }
    point?.after.forEach(comment => nodes.push(reference(comment)))
    replaced.set(piece.node, nodes)
  })

  const rebuild = (node) => {
    if (!node.children) return
    node.children = node.children.flatMap((child) => {
      rebuild(child)
      return [...(replaced.get(child) ?? [child]), ...(afterLink.get(child) ?? [])]
    })
  }
  rebuild(root)
}

function reference(comment) {
  const number = String(comment.number)
  return { type: 'element', tagName: 'sup', properties: { className: ['comment-ref'] },
    children: [{ type: 'element', tagName: 'a', properties: { href: `#comment-${number}` }, children: [{ type: 'text', value: number }] }] }
}
