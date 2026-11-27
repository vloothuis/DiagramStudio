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
// would land in a link or in code goes after it. See docs/comments-design.md.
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

  // The part of each piece that each comment covers, in the piece's value.
  const covers = pieces.map(() => [])
  const last = new Map()
  for (const comment of comments) {
    const { from, to } = comment
    pieces.forEach((piece, index) => {
      if (!(piece.start < to && piece.end > from)) return
      const range = piece.exact ? [Math.max(from, piece.start) - piece.start, Math.min(to, piece.end) - piece.start] : [0, piece.node.value.length]
      if (range[1] <= range[0]) return
      covers[index].push({ comment, range })
      last.set(comment, index)
    })
  }
  // Numbers of comments that mark nothing, by the piece that they go before.
  const before = new Map()
  for (const comment of comments) {
    if (last.has(comment)) continue
    let index = pieces.findIndex(piece => piece.start >= comment.from)
    const after = index < 0
    if (after) index = pieces.length - 1
    const list = before.get(index) ?? { before: [], after: [] }
    list[after ? 'after' : 'before'].push(comment)
    before.set(index, list)
  }

  const replaced = new Map()
  const afterLink = new Map()
  const started = new Set()
  pieces.forEach((piece, index) => {
    const nodes = []
    const point = before.get(index)
    point?.before.forEach(comment => nodes.push(reference(comment)))
    const value = piece.node.value
    const edges = new Set([0, value.length])
    for (const { range } of covers[index]) { edges.add(range[0]); edges.add(range[1]) }
    const sorted = [...edges].sort((a, b) => a - b)
    const ending = []
    for (let i = 0; i + 1 < sorted.length; i += 1) {
      const [a, b] = [sorted[i], sorted[i + 1]]
      const text = { type: 'text', value: value.slice(a, b) }
      const inside = covers[index].filter(({ range }) => range[0] <= a && range[1] >= b).map(cover => cover.comment)
      if (!inside.length) { nodes.push(text); continue }
      for (const comment of inside) {
        if (started.has(comment)) continue
        started.add(comment)
        nodes.push({ type: 'element', tagName: 'span', properties: { id: `comment-ref-${comment.number}` }, children: [] })
      }
      nodes.push({ type: 'element', tagName: 'mark', properties: { className: ['comment'], dataComments: inside.map(c => c.number).join(' ') }, children: [text] })
      for (const comment of inside) {
        if (last.get(comment) === index && covers[index].find(cover => cover.comment === comment).range[1] === b) ending.push(comment)
      }
      if (piece.link) {
        const list = afterLink.get(piece.link) ?? []
        ending.splice(0).forEach(comment => list.push(reference(comment)))
        afterLink.set(piece.link, list)
      } else {
        ending.splice(0).forEach(comment => nodes.push(reference(comment)))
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
