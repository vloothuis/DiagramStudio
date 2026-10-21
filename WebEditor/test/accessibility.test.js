import assert from 'node:assert/strict'
import test from 'node:test'
import { diagramCardLabel, fallbackDiagramLabel } from '../src/accessibility.js'

const description = { label: 'Checkout', text: 'Checkout, PlantUML sequence diagram with Customer and Shop' }

test('names a card after its language until the app describes it', () => {
  assert.equal(fallbackDiagramLabel('mermaid'), 'Mermaid diagram')
  assert.equal(fallbackDiagramLabel('plantuml'), 'PlantUML diagram')
  assert.equal(fallbackDiagramLabel('puml'), 'PlantUML diagram')
})

test('reads the description of a rendered diagram', () => {
  assert.equal(diagramCardLabel(description, false), description.text)
})

test('reads the label and the failure of a diagram that failed', () => {
  assert.equal(diagramCardLabel(description, true), 'Checkout, could not be rendered')
})
