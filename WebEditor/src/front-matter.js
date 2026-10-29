// Front matter: a block of YAML between `---` lines, or of TOML between
// `+++` lines, at the very start of a Markdown file (after an optional byte
// order mark). Static site generators and note apps keep metadata there,
// such as the title and the tags.
//
// CommonMark has no front matter, so without this Milkdown read the first
// `---` as a horizontal rule and the closing `---` as the underline of a
// heading, and wrote that back. Here remark reads front matter with
// micromark-extension-frontmatter, and the document holds it in a
// `front_matter` node. The document's content is `front_matter? block+`, so
// the node can only be the first block and there is at most one. The editor
// shows it as a monospace block with a label; see style.css.
//
// Milkdown writes the node as `---`, its text and `---`. That is the file's
// text unless a fence line had spaces after it, the file used Windows line
// endings or a byte order mark. `createFrontMatterSource` puts the file's
// own text back while the front matter is unchanged.
import { $node, $prose, $remark } from '@milkdown/kit/utils'
import { Plugin, TextSelection } from '@milkdown/kit/prose/state'
import { ReplaceAroundStep } from '@milkdown/kit/prose/transform'
import { frontmatter } from 'micromark-extension-frontmatter'
import { frontmatterFromMarkdown, frontmatterToMarkdown } from 'mdast-util-frontmatter'

// The mdast node types of the kinds of front matter, and their fences.
export const frontMatterKinds = { yaml: '---', toml: '+++' }
const matters = Object.keys(frontMatterKinds)

// The micromark and mdast extensions, for parsers outside Milkdown such as
// document-html.js.
export const frontMatterSyntax = () => frontmatter(matters)
export const frontMatterFromMarkdown = () => frontmatterFromMarkdown(matters)

// The remark plugin, as remark-frontmatter adds it.
export const frontMatterRemark = $remark('frontMatter', () => function remarkFrontMatter() {
  const data = this.data()
  const add = (field, value) => { (data[field] ??= []).push(value) }
  add('micromarkExtensions', frontmatter(matters))
  add('fromMarkdownExtensions', frontmatterFromMarkdown(matters))
  add('toMarkdownExtensions', frontmatterToMarkdown(matters))
})

// The label above the block. The app sets the localised text; see
// DiagramExpansion.pageStringsScript.
export const frontMatterLabel = () => {
  const label = globalThis.window?.diagramStudioStrings?.frontMatter
  return typeof label === 'string' && label ? label : 'Front Matter'
}

export const isFrontMatter = node => node?.type.name === 'front_matter'

export const frontMatterSchema = $node('front_matter', () => ({
  content: 'text*',
  marks: '',
  code: true,
  defining: true,
  isolating: true,
  attrs: { kind: { default: 'yaml' } },
  parseDOM: [{
    tag: 'div.front-matter',
    preserveWhitespace: 'full',
    contentElement: 'code',
    getAttrs: dom => ({ kind: dom.dataset.kind === 'toml' ? 'toml' : 'yaml' }),
  }],
  // WebKit does not check spelling or replace quotes and dashes in an
  // element with spellcheck turned off.
  toDOM: node => ['div', { class: 'front-matter', 'data-kind': node.attrs.kind, 'data-label': frontMatterLabel(), spellcheck: 'false' }, ['pre', ['code', 0]]],
  parseMarkdown: {
    match: ({ type }) => type in frontMatterKinds,
    runner: (state, node, type) => {
      state.openNode(type, { kind: node.type })
      if (node.value) state.addText(node.value)
      state.closeNode()
    },
  },
  toMarkdown: {
    match: node => node.type.name === 'front_matter',
    runner: (state, node) => { state.addNode(node.attrs.kind, undefined, node.textContent) },
  },
}))

// Milkdown's document node, with room for front matter before the blocks.
// It replaces the CommonMark preset's `doc`, and does what that one does.
export const frontMatterDoc = $node('doc', () => ({
  content: 'front_matter? block+',
  parseMarkdown: {
    match: ({ type }) => type === 'root',
    runner: (state, node, type) => { state.injectRoot(node, type) },
  },
  toMarkdown: {
    match: node => node.type.name === 'doc',
    runner: (state, node) => {
      state.openNode('root')
      // The last empty paragraph is where the user types, not content.
      const last = node.childCount > 0 ? node.child(node.childCount - 1) : null
      state.next(last?.type.name === 'paragraph' && last.content.size === 0 ? node.content.cut(0, node.content.size - last.nodeSize) : node.content)
    },
  },
}))

// Whether a transaction would turn the front matter into another kind of
// block, as the heading keys and the paragraph style commands do with the
// first block. Those wrap the block's content with a ReplaceAroundStep.
// Typing and deleting use plain replace steps.
export function changesFrontMatterType(transaction) {
  return transaction.steps.some((step, index) => {
    if (!(step instanceof ReplaceAroundStep)) return false
    const first = transaction.docs[index].firstChild
    return isFrontMatter(first) && step.from < first.nodeSize
  })
}

// Keeps the front matter a front matter block, and lets Backspace at the
// start of an empty one remove it.
export const frontMatterBehaviour = $prose(() => new Plugin({
  filterTransaction: transaction => !transaction.docChanged || !changesFrontMatterType(transaction),
  props: {
    handleKeyDown(view, event) {
      if (event.key !== 'Backspace' || event.metaKey || event.altKey || event.ctrlKey) return false
      const { state } = view
      const { $cursor } = state.selection instanceof TextSelection ? state.selection : {}
      if (!$cursor || !isFrontMatter($cursor.parent) || $cursor.parent.content.size > 0) return false
      const { tr } = state
      tr.delete($cursor.before(), $cursor.after())
      view.dispatch(tr.setSelection(TextSelection.atStart(tr.doc)).scrollIntoView())
      return true
    },
  },
}))

// The Milkdown plugins, after the CommonMark preset.
export const frontMatter = [frontMatterRemark, frontMatterSchema, frontMatterDoc, frontMatterBehaviour].flat()

// Whether a position is inside the front matter.
export function inFrontMatter(state) {
  const { $from } = state.selection
  return $from.depth > 0 && isFrontMatter($from.node(1))
}

// MARK: The file's text

// The front matter at the start of a text, as micromark finds it: an
// opening fence line, any lines, and a closing line with the same fence.
// Spaces and tabs may follow a fence. Returns { kind, text }, where `text`
// runs from the start, with a byte order mark, to the end of the closing
// fence, without its line break; or null.
export function frontMatterText(markdown) {
  const opening = /^﻿?(---|\+\+\+)[ \t]*(?:\r\n|\r|\n)/.exec(markdown)
  if (!opening) return null
  const fence = opening[1]
  const closing = new RegExp(`(?:^|\\r\\n|\\r|\\n)${fence.replace(/\+/g, '\\+')}[ \\t]*(?=\\r\\n|\\r|\\n|$)`, 'g')
  // The closing line may follow the opening line directly.
  closing.lastIndex = opening[0].length - opening[0].match(/(?:\r\n|\r|\n)$/)[0].length
  const match = closing.exec(markdown)
  if (!match) return null
  return { kind: fence === '---' ? 'yaml' : 'toml', text: markdown.slice(0, match.index + match[0].length) }
}

// Keeps the file's text of front matter that nobody edited. `normalize`
// writes Markdown as Milkdown would: it parses it and serializes it again.
export function createFrontMatterSource(normalize) {
  let original = null
  return {
    // Remembers the front matter of a document that opened or reloaded.
    remember(markdown) {
      original = null
      const found = frontMatterText(markdown)
      if (!found) return
      const normalized = normalize(found.text).replace(/\n+$/, '')
      if (normalized !== found.text && frontMatterText(normalized)) original = { normalized, text: found.text }
    },
    // Milkdown's Markdown with the file's text for unchanged front matter.
    restore(markdown) {
      if (!original || !markdown.startsWith(original.normalized)) return markdown
      const rest = markdown.slice(original.normalized.length)
      return rest === '' || rest.startsWith('\n') ? original.text + rest : markdown
    },
  }
}
