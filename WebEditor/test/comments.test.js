import assert from 'node:assert/strict'
import test from 'node:test'
import { markdownRange, markdownSpan } from '../src/comments.js'

// "See **bold** [link](u)": document positions 1.. for "See bold link".
const text = 'See **bold** [link](u)'
const offsets = [0, 1, 2, 3, 6, 7, 8, 9, 12, 14, 15, 16, 17]
const map = { markdown: offsets, positions: offsets.map((_, index) => index + 1) }

test('maps a selection to its Markdown range', () => {
  // "bold" is at positions 5..9.
  assert.deepEqual(markdownRange(map, 5, 9, 4), { from: 6, to: 10 })
  assert.equal(text.slice(6, 10), 'bold')
})

test('ends a selection of link text before the target', () => {
  const range = markdownRange(map, 10, 14, 4)
  assert.equal(text.slice(range.from, range.to), 'link')
})

test('spans markup inside the selection', () => {
  const range = markdownRange(map, 1, 14, 13)
  assert.equal(text.slice(range.from, range.to), 'See **bold** [link')
})

test('refuses a selection that the map does not cover', () => {
  assert.equal(markdownRange(map, 5, 9, 5), null)
  assert.equal(markdownRange(map, 40, 41, 1), null)
})

test('gives the Markdown span of the mapped characters', () => {
  // Positions 1..14 hold "See bold link"; the span runs from "See" to "link".
  assert.deepEqual(markdownSpan(map, 1, 14), { from: 0, to: 18, count: 13 })
  assert.equal(markdownSpan(map, 40, 41), null)
})
