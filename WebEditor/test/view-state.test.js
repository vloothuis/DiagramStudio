import assert from 'node:assert/strict'
import test from 'node:test'
import { createViewStateReporter, normalizeViewState } from '../src/view-state.js'

test('keeps the selection inside the document', () => {
  assert.deepEqual(normalizeViewState({ scrollTop: 120, anchor: 4, head: 9 }, 20), { scrollTop: 120, anchor: 4, head: 9 })
  assert.deepEqual(normalizeViewState({ scrollTop: -5, anchor: -1, head: 99 }, 20), { scrollTop: 0, anchor: 0, head: 20 })
  assert.deepEqual(normalizeViewState({ anchor: 'x' }, 20), { scrollTop: 0, anchor: 0, head: 0 })
})

test('rejects values that are not a view state', () => {
  assert.equal(normalizeViewState(null, 10), null)
  assert.equal(normalizeViewState('state', 10), null)
})

test('reports once the changes pause, and only new states', () => {
  let state = { scrollTop: 0, anchor: 1, head: 1 }
  let pending
  const reports = []
  const report = createViewStateReporter(() => state, json => reports.push(json), 250, callback => { pending = callback; return 1 }, () => { pending = undefined })
  report()
  report()
  pending()
  assert.deepEqual(reports, ['{"scrollTop":0,"anchor":1,"head":1}'])
  report()
  pending()
  assert.equal(reports.length, 1)
  state = { scrollTop: 40, anchor: 1, head: 1 }
  report()
  pending()
  assert.deepEqual(reports.at(-1), '{"scrollTop":40,"anchor":1,"head":1}')
})
