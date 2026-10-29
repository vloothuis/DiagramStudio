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
// SVG that replaces it.
export function documentHTML(markdown, { images = {}, diagrams = {} } = {}) {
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
