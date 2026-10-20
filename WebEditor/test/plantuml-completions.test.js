import assert from 'node:assert/strict'
import test from 'node:test'
import { CompletionContext } from '@codemirror/autocomplete'
import { EditorState } from '@codemirror/state'
import { declaredIdentifiers, isNearlyEmpty, plantUMLCompletions, snippetText, templates } from '../src/plantuml-completions.js'

// Completes at the `|` in the source.
function complete(source, explicit = false) {
  const pos = source.indexOf('|')
  const state = EditorState.create({ doc: source.slice(0, pos) + source.slice(pos + 1) })
  const result = plantUMLCompletions(new CompletionContext(state, pos, explicit))
  return result && { from: result.from, labels: result.options.map(option => option.label) }
}

test('finds declared names, aliases and arrow ends', () => {
  const source = [
    '@startuml',
    'participant Alice',
    'actor "Bob" as B',
    'participant "Long Name" as L',
    'abstract class Shape',
    '[Web App] as web',
    "' Ghost -> Comment",
    'Carol -> Dave: Hello',
    'Alice --> obj',
    'Shape <|-- Circle',
    'note left of Alice: text',
    '@enduml',
  ].join('\n')
  assert.deepEqual(declaredIdentifiers(source).sort(), ['Alice', 'B', 'Bob', 'Carol', 'Circle', 'Dave', 'L', 'Shape', 'obj', 'web'])
})

test('detects documents without content', () => {
  assert.ok(isNearlyEmpty(''))
  assert.ok(isNearlyEmpty('@startuml\n\n@enduml\n'))
  assert.ok(!isNearlyEmpty('@startuml\nA -> B\n@enduml'))
})

test('fills template fields with their names', () => {
  assert.equal(snippetText('${Alice} -> ${Bob}: ${}\n${1:x}${0}'), 'Alice -> Bob: \nx')
  assert.equal(snippetText(templates[0].template), '@startuml\nAlice -> Bob: Hello\nBob --> Alice: Hi there\n@enduml')
})

test('offers templates, keywords and names at the start of a line', () => {
  assert.ok(complete('seq|').labels.includes('sequence diagram'))
  const result = complete('@startuml\nparticipant Alice\nA|\n@enduml')
  assert.ok(result.labels.includes('Alice'))
  assert.ok(result.labels.includes('actor'))
  assert.ok(result.labels.includes('sequence diagram'))
  assert.ok(!complete('@startmindmap\n* a\n|\n@endmindmap', true).labels.includes('sequence diagram'))
})

test('offers skin parameters, themes, arrows and names in context', () => {
  assert.ok(complete('skinparam Back|').labels.includes('backgroundColor'))
  assert.ok(complete('!theme cer|').labels.includes('cerulean-outline'))
  assert.ok(complete('Alice -|').labels.includes('->'))
  assert.deepEqual(complete('participant Alice\nAlice -> A|').labels, ['Alice'])
  assert.ok(complete('participant Alice\nnote |', true).labels.includes('left of'))
})

test('offers nothing in comments, strings, message text and new names', () => {
  assert.equal(complete("' a|"), null)
  assert.equal(complete('A -> B: hel|'), null)
  assert.equal(complete('participant "Al|'), null)
  assert.equal(complete('participant Alice\nparticipant A|'), null)
  assert.equal(complete('participant Alice as A|'), null)
  assert.equal(complete('-|'), null)
})

test('closes once the word matches an option, so Return starts a new line', () => {
  assert.equal(complete('loop x\nend|'), null)
  assert.equal(complete('participant Bob\nBob|'), null)
  assert.ok(complete('loop x\nend|', true).labels.includes('end'))
})
