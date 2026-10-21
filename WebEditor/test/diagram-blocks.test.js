import assert from 'node:assert/strict'
import test from 'node:test'
import { Schema } from '@milkdown/kit/prose/model'
import { AllSelection, EditorState, NodeSelection, TextSelection } from '@milkdown/kit/prose/state'
import { diagramBlockKeys, diagramBlockPlugins } from '../src/diagram-blocks.js'

const schema = new Schema({
  nodes: {
    doc: { content: 'block+' },
    paragraph: { group: 'block', content: 'text*' },
    code_block: { group: 'block', content: 'text*', code: true, attrs: { language: { default: '' } } },
    text: {},
  },
})
const isDiagram = node => node.type.name === 'code_block' && node.attrs.language === 'plantuml'
const keys = diagramBlockKeys(isDiagram)

// A document of paragraphs, given as text, and diagrams, given as
// { diagram: source }.
function editor(blocks, selection = 1) {
  const doc = schema.node('doc', null, blocks.map(block => typeof block === 'string'
    ? schema.node('paragraph', null, block ? schema.text(block) : null)
    : schema.node('code_block', { language: 'plantuml' }, block.diagram ? schema.text(block.diagram) : null)))
  let state = EditorState.create({ doc, plugins: diagramBlockPlugins(isDiagram) })
  state = state.apply(state.tr.setSelection(typeof selection === 'number' ? TextSelection.create(doc, selection) : selection(doc)))
  return {
    get state() { return state },
    dispatch(transaction) { state = state.apply(transaction) },
    press(key) { return keys[key](state, transaction => { state = state.apply(transaction) }) },
    blocks() {
      const result = []
      state.doc.forEach(node => result.push(isDiagram(node) ? { diagram: node.textContent } : node.textContent))
      return result
    },
  }
}

const selectedDiagram = state => state.selection instanceof NodeSelection && isDiagram(state.selection.node) ? state.selection.node.textContent : null

test('Backspace after a diagram selects it, and Backspace again deletes it', () => {
  // "ab" is 1...3; the diagram is 4...12; the text of "cd" starts at 13.
  const page = editor(['ab', { diagram: 'A -> B' }, 'cd'], 13)
  assert.equal(page.press('Backspace'), true)
  assert.equal(selectedDiagram(page.state), 'A -> B')
  page.dispatch(page.state.tr.deleteSelection())
  assert.deepEqual(page.blocks(), ['ab', 'cd'])
})

test('Delete before a diagram selects it', () => {
  const page = editor(['ab', { diagram: 'A -> B' }], 3)
  assert.equal(page.press('Delete'), true)
  assert.equal(selectedDiagram(page.state), 'A -> B')
})

test('Backspace in an empty paragraph after a diagram removes the paragraph and selects the diagram', () => {
  const page = editor(['ab', { diagram: '' }, ''], 7)
  assert.equal(page.press('Backspace'), true)
  assert.deepEqual(page.blocks(), ['ab', { diagram: '' }])
  assert.equal(selectedDiagram(page.state), '')
})

test('the arrow keys select a diagram next to the cursor', () => {
  const page = editor(['ab', { diagram: 'A' }, 'cd'], 3)
  assert.equal(page.press('ArrowRight'), true)
  assert.equal(selectedDiagram(page.state), 'A')
  const back = editor(['ab', { diagram: 'A' }, 'cd'], 8)
  assert.equal(back.press('ArrowLeft'), true)
  assert.equal(selectedDiagram(back.state), 'A')
})

test('keys inside text are left to the editor', () => {
  const page = editor(['ab', { diagram: 'A' }], 2)
  assert.equal(page.press('Backspace'), false)
  assert.equal(page.press('ArrowRight'), false)
})

test('a cursor inside a diagram selects the whole diagram', () => {
  const page = editor(['ab', { diagram: 'A -> B' }, 'cd'], 1)
  page.dispatch(page.state.tr.setSelection(TextSelection.create(page.state.doc, 6)))
  assert.equal(selectedDiagram(page.state), 'A -> B')
})

test('a range that ends inside a diagram takes all of it', () => {
  const page = editor(['ab', { diagram: 'A -> B' }, 'cd'], 1)
  page.dispatch(page.state.tr.setSelection(TextSelection.create(page.state.doc, 2, 6)))
  const { from, to } = page.state.selection
  assert.equal(from, 2)
  assert.equal(page.state.doc.textBetween(from, to, '|'), 'b|A -> B|')
  page.dispatch(page.state.tr.deleteSelection())
  assert.deepEqual(page.blocks(), ['acd'])
})

test('a new empty diagram puts the cursor after it', () => {
  const page = editor(['ab'], 3)
  const tr = page.state.tr.replaceWith(0, 4, schema.node('code_block', { language: 'plantuml' }))
  page.dispatch(tr.setSelection(TextSelection.create(tr.doc, 1)))
  assert.deepEqual(page.blocks(), [{ diagram: '' }, ''])
  assert.ok(page.state.selection instanceof TextSelection)
  assert.equal(page.state.selection.$head.parent.type.name, 'paragraph')
})

test('Select All and delete removes diagrams too', () => {
  const page = editor(['ab', { diagram: 'A' }, 'cd'], doc => new AllSelection(doc))
  page.dispatch(page.state.tr.deleteSelection())
  assert.deepEqual(page.blocks(), [''])
})
