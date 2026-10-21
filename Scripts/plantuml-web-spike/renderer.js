// Spike glue: renders one PlantUML source to an SVG string with the
// in-browser engine. No file loader is set, so local includes fail.
import { renderToString } from './plantuml.js'

window.renderDiagram = (source, dark) => new Promise((resolve) => {
  const start = performance.now()
  const violations = window.spikeViolations.length
  const done = (result) => resolve({ ...result, ms: performance.now() - start, violations: window.spikeViolations.slice(violations) })
  renderToString(source.split(/\r\n|\r|\n/), (svg) => done({ svg }), (error) => done({ error: String(error) }), { dark })
})

window.spikeReady = true
