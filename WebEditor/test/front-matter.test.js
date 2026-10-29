import assert from 'node:assert/strict'
import test from 'node:test'
import { EditorState, TextSelection } from '@milkdown/kit/prose/state'
import { setBlockType } from '@milkdown/kit/prose/commands'
import { changesFrontMatterType, createFrontMatterSource, frontMatterText, inFrontMatter } from '../src/front-matter.js'
import { createTableSource } from '../src/table-source.js'
import { documentRanges } from '../src/findings.js'
import { markdownScriptInput } from '../src/script-text.js'
import { markdownFindStatus, markdownQuery } from '../src/markdown-find.js'
import { milkdown } from './milkdown-headless.js'

const { schema, remark, parse, serialize } = await milkdown()
const normalize = text => serialize(parse(text))

const file = '---\ntitle: Something\ntags: [a, b]\n---\n\n# Heading\n'

// The Markdown after typing `text` at the end of the document's last text.
function typedAtEnd(markdown, text = '!') {
  const state = EditorState.create({ doc: parse(markdown) })
  return serialize(state.apply(state.tr.insertText(text, TextSelection.atEnd(state.doc).from)).doc)
}

test('Milkdown keeps YAML front matter', () => {
  assert.equal(normalize(file), file)
  const doc = parse(file)
  assert.equal(doc.firstChild.type.name, 'front_matter')
  assert.equal(doc.firstChild.attrs.kind, 'yaml')
  assert.equal(doc.firstChild.textContent, 'title: Something\ntags: [a, b]')
  assert.equal(doc.child(1).type.name, 'heading')
})

test('Milkdown keeps TOML front matter', () => {
  const toml = '+++\ntitle = "Something"\n+++\n\nText\n'
  assert.equal(normalize(toml), toml)
  assert.equal(parse(toml).firstChild.attrs.kind, 'toml')
})

test('Front matter only counts at the very start', () => {
  // After a blank line it is a rule and a heading, as CommonMark reads it.
  assert.notEqual(parse('\n---\ntitle: x\n---\n').firstChild.type.name, 'front_matter')
  // Without a closing fence it is no front matter.
  assert.notEqual(parse('---\ntitle: x\n').firstChild.type.name, 'front_matter')
  // A rule later in the document stays a rule.
  const later = '---\na: 1\n---\n\nText\n\n---\n\nMore\n'
  assert.deepEqual(parse(later).content.content.map(node => node.type.name), ['front_matter', 'paragraph', 'hr', 'paragraph'])
})

test('Empty front matter and front matter without a body stay', () => {
  assert.equal(normalize('---\n---\n\n# H\n'), '---\n---\n\n# H\n')
  assert.equal(normalize('---\na: 1\n---\n'), '---\na: 1\n---\n')
  assert.equal(normalize('---\na: 1\n\n---\n'), '---\na: 1\n\n---\n')
})

test('Front matter can only be the first block', () => {
  const doc = parse(file)
  assert.throws(() => schema.topNodeType.create(null, [doc.child(1), doc.child(0)]).check())
  assert.throws(() => schema.topNodeType.create(null, [doc.child(0), doc.child(0), doc.child(1)]).check())
  doc.check()
})

test('Paragraph styles do not turn front matter into another block', () => {
  let state = EditorState.create({ doc: parse(file) })
  state = state.apply(state.tr.setSelection(TextSelection.create(state.doc, 3)))
  assert.ok(inFrontMatter(state))
  let transaction = null
  assert.ok(setBlockType(schema.nodes.heading, { level: 1 })(state, tr => { transaction = tr }))
  assert.ok(changesFrontMatterType(transaction))
  // Typing and deleting are fine.
  assert.ok(!changesFrontMatterType(state.tr.insertText('x', 3)))
  assert.ok(!changesFrontMatterType(state.tr.delete(0, state.doc.firstChild.nodeSize)))
  // A paragraph style elsewhere is fine.
  const heading = state.doc.firstChild.nodeSize + 2
  state = state.apply(state.tr.setSelection(TextSelection.create(state.doc, heading)))
  assert.ok(!inFrontMatter(state))
  setBlockType(schema.nodes.paragraph)(state, tr => { transaction = tr })
  assert.ok(!changesFrontMatterType(transaction))
})

test('Deleting the front matter leaves the body', () => {
  const state = EditorState.create({ doc: parse(file) })
  const after = state.apply(state.tr.delete(0, state.doc.firstChild.nodeSize))
  assert.equal(serialize(after.doc), '# Heading\n')
})

test('finds the front matter text as micromark does', () => {
  assert.deepEqual(frontMatterText(file), { kind: 'yaml', text: '---\ntitle: Something\ntags: [a, b]\n---' })
  assert.deepEqual(frontMatterText('﻿+++ \r\na = 1\r\n+++\t\r\nText'), { kind: 'toml', text: '﻿+++ \r\na = 1\r\n+++\t' })
  assert.deepEqual(frontMatterText('---\n---'), { kind: 'yaml', text: '---\n---' })
  assert.equal(frontMatterText('---\na: 1\n'), null)
  assert.equal(frontMatterText('----\na: 1\n----\n'), null)
  assert.equal(frontMatterText(' ---\na: 1\n---\n'), null)
  assert.equal(frontMatterText('---\na: 1\n+++\n'), null)
  // The closing fence must be a line of its own.
  assert.deepEqual(frontMatterText('---\na: ---\n---x\n---\n'), { kind: 'yaml', text: '---\na: ---\n---x\n---' })
})

test('Editing the body keeps the file\'s front matter text', () => {
  for (const original of [
    '---  \ntitle: Something\n---\t\n\n# Heading\n',
    '﻿---\ntitle: Something\n---\n\n# Heading\n',
    '---\r\ntitle: Something\r\n---\r\n\r\n# Heading\r\n',
    '+++ \ntitle = "x"\n+++\n\n# Heading\n',
  ]) {
    const source = createFrontMatterSource(normalize)
    source.remember(original)
    const saved = source.restore(typedAtEnd(original))
    const front = frontMatterText(original).text
    assert.ok(saved.startsWith(front), JSON.stringify(saved))
    assert.match(saved, /# Heading!\n$/)
    // The restored text is the same document as Milkdown's.
    assert.ok(parse(saved).eq(parse(typedAtEnd(original))))
  }
})

test('Editing the front matter takes Milkdown\'s form', () => {
  const original = '---  \ntitle: Something\n---\n\n# Heading\n'
  const source = createFrontMatterSource(normalize)
  source.remember(original)
  const state = EditorState.create({ doc: parse(original) })
  const edited = serialize(state.apply(state.tr.insertText('New ', 1)).doc)
  assert.equal(source.restore(edited), '---\nNew title: Something\n---\n\n# Heading\n')
})

test('Front matter that Milkdown writes as the file has it is left alone', () => {
  const source = createFrontMatterSource(normalize)
  source.remember(file)
  assert.equal(source.restore(typedAtEnd(file)), '---\ntitle: Something\ntags: [a, b]\n---\n\n# Heading!\n')
  source.remember('# No front matter\n')
  assert.equal(source.restore('---\na: 1\n---\n'), '---\na: 1\n---\n')
})

test('Front matter and tables keep their text together', () => {
  const original = '---\t\na: 1\n---\n\n# H\n\n|a|b|\n|-|-|\n|1|2|\n'
  const tables = createTableSource(normalize)
  const front = createFrontMatterSource(normalize)
  tables.remember(original, remark)
  front.remember(original)
  const state = EditorState.create({ doc: parse(original) })
  const heading = state.doc.firstChild.nodeSize + 2
  const edited = serialize(state.apply(state.tr.insertText('!', heading)).doc)
  assert.equal(front.restore(tables.restore(edited)), '---\t\na: 1\n---\n\n# H!\n\n|a|b|\n|-|-|\n|1|2|\n')
})

test('Checker findings count the front matter\'s lines', () => {
  const doc = parse(file)
  const text = serialize(doc)
  const blockText = node => serialize(schema.topNodeType.create(null, [node]))
  // A finding in the heading on line 6, and one in the front matter.
  const ranges = documentRanges(doc, text, [
    { line: 6, column: 3, endColumn: 9, message: 'heading' },
    { line: 2, column: 8, endColumn: 16, message: 'title' },
  ], blockText)
  assert.deepEqual(ranges.map(range => [range.message, doc.textBetween(range.from, range.to)]), [['title', 'Something'], ['heading', 'Heading']])
})

test('A script on a selection after the front matter reads the right lines', () => {
  const doc = parse(file)
  let state = EditorState.create({ doc })
  const heading = doc.firstChild.nodeSize + 1
  state = state.apply(state.tr.setSelection(TextSelection.create(doc, heading, heading + 3)))
  const input = markdownScriptInput(state, serialize, file)
  assert.equal(input.text, 'Hea\n')
  assert.equal(input.firstLine, 6)
  // The whole document includes the front matter.
  const whole = markdownScriptInput(EditorState.create({ doc }), serialize, file)
  assert.equal(whole.text, file)
})

test('Find searches the front matter', () => {
  const state = EditorState.create({ doc: parse(file) })
  assert.equal(markdownFindStatus(state, markdownQuery({ search: 'something', replace: '', caseSensitive: false, wholeWord: false })).count, 1)
})
