import assert from 'node:assert/strict'
import test from 'node:test'
import { EditorState as ProseState, NodeSelection, TextSelection } from '@milkdown/kit/prose/state'
import { EditorSelection, EditorState } from '@codemirror/state'
import { lineCount, markdownScriptChange, markdownScriptInput, sourceScriptChange, sourceScriptInput } from '../src/script-text.js'
import { milkdown } from './milkdown-headless.js'

const { parse, serialize } = await milkdown()

const document = '# Title\n\nSome *text* here.\n\n## Part\n\n* one\n* two\n\n```plantuml\nA -> B\n```\n\nLast line.\n'

// The position of the first occurrence of `text` in the document, plus `offset`.
function positionOf(doc, text, offset = 0) {
  let found = null
  doc.descendants((node, pos) => {
    if (found !== null) return false
    if (node.isText && node.text.includes(text)) found = pos + node.text.indexOf(text) + offset
    return found === null
  })
  return found
}

function markdownState(markdown, from = null, to = from) {
  const doc = parse(markdown)
  const state = ProseState.create({ doc })
  if (from === null) return state
  return state.apply(state.tr.setSelection(TextSelection.create(doc, from, to)))
}

// Runs a script's output through the Markdown editor and returns the new text.
function runMarkdown(state, output, markdown = serialize(state.doc)) {
  const input = markdownScriptInput(state, serialize, markdown)
  const tr = markdownScriptChange(state, input, output, parse)
  return { input, text: tr ? serialize(state.apply(tr).doc) : null }
}

test('counts lines without a final line break', () => {
  assert.equal(lineCount(''), 1)
  assert.equal(lineCount('a'), 1)
  assert.equal(lineCount('a\n'), 1)
  assert.equal(lineCount('a\nb'), 2)
  assert.equal(lineCount('a\n\nb\n'), 3)
  assert.equal(lineCount('a\r\nb\r\n'), 2)
})

test('reads the whole Markdown document without a selection', () => {
  const state = markdownState(document, 2)
  const { input, text } = runMarkdown(state, document.replace('Last line.', 'Final line.'), document)
  assert.deepEqual([input.text, input.isSelection, input.firstLine, input.lastLine], [document, false, 1, 14])
  assert.equal(text, document.replace('Last line.', 'Final line.'))
})

test('the same output changes nothing', () => {
  const state = markdownState(document, 2)
  assert.equal(runMarkdown(state, document, document).text, null)
  // Output that the editor writes in the same way changes nothing either.
  assert.equal(runMarkdown(state, document.replace('* one\n* two', '- one\n- two'), document).text, null)
})

test('reads a selection in a paragraph as inline Markdown', () => {
  const doc = parse(document)
  const from = positionOf(doc, 'Some ')
  const to = positionOf(doc, ' here', 0)
  const state = markdownState(document, from, to)
  const { input, text } = runMarkdown(state, 'SOME *TEXT*\n')
  assert.equal(input.text, 'Some *text*\n')
  assert.deepEqual([input.isSelection, input.firstLine, input.lastLine], [true, 3, 3])
  assert.equal(text, document.replace('Some *text* here.', 'SOME *TEXT* here.'))
})

test('a selection in a heading keeps the heading', () => {
  const doc = parse(document)
  const state = markdownState(document, positionOf(doc, 'Part'), positionOf(doc, 'Part', 4))
  const { input, text } = runMarkdown(state, 'Section\n')
  assert.equal(input.text, 'Part\n')
  assert.equal(input.firstLine, 5)
  assert.equal(text, document.replace('## Part', '## Section'))
})

test('a selection in a list item knows its line', () => {
  const doc = parse(document)
  const state = markdownState(document, positionOf(doc, 'two'), positionOf(doc, 'two', 3))
  const { input, text } = runMarkdown(state, 'deux\n')
  assert.deepEqual([input.text, input.firstLine, input.lastLine], ['two\n', 8, 8])
  assert.equal(text, document.replace('* two', '* deux'))
})

test('inline output with more than one block splits the paragraph', () => {
  const doc = parse(document)
  const state = markdownState(document, positionOf(doc, 'Last'), positionOf(doc, 'Last', 4))
  const { text } = runMarkdown(state, 'First\n\nSecond\n')
  assert.equal(text, document.replace('Last line.', 'First\n\nSecond line.'))
})

test('a selection over more than one block reads the whole blocks', () => {
  const doc = parse(document)
  const state = markdownState(document, positionOf(doc, 'one', 1), positionOf(doc, 'Last', 2))
  const { input, text } = runMarkdown(state, '* uno\n* dos\n\nThe end.\n')
  assert.equal(input.text, '* one\n* two\n\n```plantuml\nA -> B\n```\n\nLast line.\n')
  assert.deepEqual([input.isSelection, input.firstLine, input.lastLine], [true, 7, 14])
  assert.equal(text, '# Title\n\nSome *text* here.\n\n## Part\n\n* uno\n* dos\n\nThe end.\n')
})

test('a selected diagram reads as its fence', () => {
  const doc = parse(document)
  let diagram = null
  doc.forEach((node, offset) => { if (node.type.name === 'code_block') diagram = offset })
  const base = ProseState.create({ doc })
  const state = base.apply(base.tr.setSelection(NodeSelection.create(doc, diagram)))
  const { input, text } = runMarkdown(state, '```plantuml\nA -> C\n```\n')
  assert.equal(input.text, '```plantuml\nA -> B\n```\n')
  assert.deepEqual([input.firstLine, input.lastLine], [10, 12])
  assert.equal(text, document.replace('A -> B', 'A -> C'))
})

test('reads the selected source text with its lines', () => {
  const source = '@startuml\nA -> B\nB -> C\n@enduml\n'
  const state = EditorState.create({ doc: source, selection: EditorSelection.single(10, 24) })
  const input = sourceScriptInput(state)
  assert.deepEqual([input.text, input.isSelection, input.firstLine, input.lastLine], ['A -> B\nB -> C\n', true, 2, 3])
  const spec = sourceScriptChange(state, input, 'B -> A\nC -> B\n')
  const next = state.update(spec).state
  assert.equal(next.sliceDoc(), '@startuml\nB -> A\nC -> B\n@enduml\n')
  assert.deepEqual([next.selection.main.from, next.selection.main.to], [10, 24])
  assert.equal(sourceScriptChange(state, input, input.text), null)
})

test('reads the whole source without a selection', () => {
  const state = EditorState.create({ doc: 'a\nb', selection: EditorSelection.cursor(1) })
  const input = sourceScriptInput(state)
  assert.deepEqual([input.text, input.isSelection, input.firstLine, input.lastLine], ['a\nb', false, 1, 2])
  const next = state.update(sourceScriptChange(state, input, 'b\na')).state
  assert.equal(next.sliceDoc(), 'b\na')
})
