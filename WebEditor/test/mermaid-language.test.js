import assert from 'node:assert/strict'
import test from 'node:test'
import { CompletionContext } from '@codemirror/autocomplete'
import { EditorState } from '@codemirror/state'
import { StringStream } from '@codemirror/language'
import { mermaidCompletions, mermaidTemplates, mermaidTokenizer } from '../src/mermaid-language.js'

// Completes at the `|` in the source.
function complete(source, explicit = false) {
  const pos = source.indexOf('|')
  const state = EditorState.create({ doc: source.slice(0, pos) + source.slice(pos + 1) })
  const result = mermaidCompletions(new CompletionContext(state, pos, explicit))
  return result && result.options.map(option => option.label)
}

function tokens(line) {
  const stream = new StringStream(line, 4, 2)
  const state = mermaidTokenizer.startState()
  const result = []
  while (!stream.eol()) {
    const style = mermaidTokenizer.token(stream, state)
    if (style) result.push([stream.current(), style])
    stream.start = stream.pos
  }
  return result
}

test('offers the templates in an empty document', () => {
  assert.deepEqual(complete('|', true), mermaidTemplates.map(item => item.label))
  assert.deepEqual(complete('se|'), mermaidTemplates.map(item => item.label))
  assert.equal(complete('|'), null)
})

test('offers nothing in a diagram or after a full template name', () => {
  assert.equal(complete('graph TD\n|', true), null)
  assert.equal(complete('flowchart|'), null)
})

test('highlights keywords, arrows, strings and comments', () => {
  assert.deepEqual(tokens('flowchart TD'), [['flowchart', 'keyword'], ['TD', 'keyword']])
  assert.deepEqual(tokens('A --> B'), [['A', 'variableName'], ['-->', 'operator'], ['B', 'variableName']])
  assert.deepEqual(tokens('Alice->>Bob: "Hi"'), [['Alice', 'variableName'], ['->>', 'operator'], ['Bob', 'variableName'], ['"Hi"', 'string']])
  assert.deepEqual(tokens('%% note'), [['%% note', 'comment']])
})
