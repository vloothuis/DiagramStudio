import assert from 'node:assert/strict'
import test from 'node:test'
import { applyExpandButtonState, createExpandTracker, defaultExpandStrings, expandButtonState, expandStrings } from '../src/diagram-expand.js'

// The parts of a button element that the page sets.
function fakeButton() {
  const attributes = {}
  const properties = {}
  return {
    title: '',
    attributes,
    properties,
    setAttribute(name, value) { attributes[name] = value },
    style: { setProperty(name, value) { properties[name] = value } },
  }
}

test('the button reads Expand Diagram, and Collapse Diagram while its diagram is expanded', () => {
  assert.equal(expandButtonState(false).label, 'Expand Diagram')
  assert.equal(expandButtonState(true).label, 'Collapse Diagram')
  assert.equal(expandButtonState(false).icon, defaultExpandStrings.expandIcon)
  assert.equal(expandButtonState(true).icon, defaultExpandStrings.collapseIcon)
})

test('the button gets its name, tooltip, state and symbol', () => {
  const button = fakeButton()
  applyExpandButtonState(button, false)
  assert.equal(button.attributes['aria-label'], 'Expand Diagram')
  assert.equal(button.attributes['aria-expanded'], 'false')
  assert.equal(button.title, 'Expand Diagram')
  assert.equal(button.properties['--diagram-expand-icon'], `url("${defaultExpandStrings.expandIcon}")`)
  applyExpandButtonState(button, true)
  assert.equal(button.attributes['aria-label'], 'Collapse Diagram')
  assert.equal(button.attributes['aria-expanded'], 'true')
  assert.equal(button.title, 'Collapse Diagram')
})

test('the app localises the text and gives the symbols', () => {
  const strings = expandStrings({ expand: 'Diagramm erweitern', collapse: 'Diagramm reduzieren', expandIcon: 'data:image/png;base64,AA==' })
  assert.equal(strings.expand, 'Diagramm erweitern')
  assert.equal(strings.expandIcon, 'data:image/png;base64,AA==')
  // What the app leaves out keeps the fallback.
  assert.equal(strings.collapseIcon, defaultExpandStrings.collapseIcon)
  assert.deepEqual(expandStrings(undefined), defaultExpandStrings)
  assert.deepEqual(expandStrings({ expand: '' }), defaultExpandStrings)
  const button = fakeButton()
  applyExpandButtonState(button, true, strings)
  assert.equal(button.attributes['aria-label'], 'Diagramm reduzieren')
})

test('the command targets the hovered diagram, and the selected one first', () => {
  const reports = []
  const tracker = createExpandTracker(index => reports.push(index))
  assert.equal(tracker.target, -1)
  tracker.hover(2)
  assert.equal(tracker.target, 2)
  tracker.select(0)
  assert.equal(tracker.target, 0)
  tracker.select(-1)
  assert.equal(tracker.target, 2)
  tracker.leave(2)
  assert.equal(tracker.target, -1)
  assert.deepEqual(reports, [2, 0, 2, -1])
})

test('the hovered diagram stays when the pointer leaves the page for the menu bar', () => {
  const reports = []
  const tracker = createExpandTracker(index => reports.push(index))
  tracker.hover(1)
  tracker.leave(1, true)
  assert.equal(tracker.target, 1)
  // Leaving a card that is no longer the hovered one changes nothing.
  tracker.hover(3)
  tracker.leave(1)
  assert.equal(tracker.target, 3)
  assert.deepEqual(reports, [1, 3])
})

test('expanding and collapsing remembers the expanded diagram', () => {
  const tracker = createExpandTracker()
  assert.equal(tracker.expanded, -1)
  assert.equal(tracker.setExpanded(1), -1)
  assert.equal(tracker.expanded, 1)
  assert.equal(tracker.setExpanded(-1), 1)
  assert.equal(tracker.expanded, -1)
})
