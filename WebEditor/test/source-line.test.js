import assert from 'node:assert/strict'
import test from 'node:test'
import { Text } from '@codemirror/state'
import { sourceLineRange } from '../src/source-line.js'

const doc = Text.of(['@startuml', '  Alice -> Bob  ', '', '@enduml'])

test('selects the line without its indent and trailing spaces', () => {
  const line = doc.line(2)
  assert.deepEqual(sourceLineRange(doc, 2), { from: line.from + 2, to: line.from + 14 })
})

test('an empty line is an empty range at its start', () => {
  const line = doc.line(3)
  assert.deepEqual(sourceLineRange(doc, 3), { from: line.from, to: line.from })
})

test('a line that the text does not have gives null', () => {
  for (const number of [0, -1, 5, 1.5, NaN, '2']) assert.equal(sourceLineRange(doc, number), null)
})
