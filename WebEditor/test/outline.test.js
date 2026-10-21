import assert from 'node:assert/strict'
import test from 'node:test'
import { matchHeading, sectionAt } from '../src/outline.js'

const headings = [
  { text: 'Intro', level: 1 },
  { text: 'Setup', level: 2 },
  { text: 'Usage', level: 2 },
  { text: 'Setup', level: 3 },
]

test('uses the index when the text and level match', () => {
  assert.equal(matchHeading(headings, { index: 2, level: 2, text: 'Usage' }), 2)
  assert.equal(matchHeading(headings, { index: 1, level: 2, text: '  Setup ' }), 1)
})

test('finds the nearest heading with the same text when the counts differ', () => {
  assert.equal(matchHeading(headings, { index: 1, level: 2, text: 'Usage' }), 2)
  assert.equal(matchHeading(headings, { index: 2, level: 3, text: 'Setup' }), 3)
})

test('falls back to the index, within the headings', () => {
  assert.equal(matchHeading(headings, { index: 1, level: 2, text: 'Renamed' }), 1)
  assert.equal(matchHeading(headings, { index: 9, level: 2, text: 'Renamed' }), 3)
  assert.equal(matchHeading([], { index: 0, level: 1, text: 'Intro' }), -1)
})

test('finds the section that contains a position', () => {
  assert.equal(sectionAt([10, 40, 90], 5), -1)
  assert.equal(sectionAt([10, 40, 90], 10), 0)
  assert.equal(sectionAt([10, 40, 90], 89), 1)
  assert.equal(sectionAt([10, 40, 90], 500), 2)
  assert.equal(sectionAt([], 3), -1)
})
