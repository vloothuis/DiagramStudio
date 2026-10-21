// Renders Mermaid diagrams for the app. The app keeps this page in a hidden
// web view and calls `renderDiagram` and `showForExport`. Mermaid keeps its
// configuration in globals, so renders run one at a time.

let queue = Promise.resolve()

// Renders source with a theme. Resolves to `{ svg }`, or to `{ error, line }`
// when Mermaid cannot render it. The line counts from 1, or is null.
window.renderDiagram = (source, theme) => {
  const result = queue.then(() => render(source, theme))
  queue = result.catch(() => {})
  return result
}

async function render(source, theme) {
  // A fresh id per render, so the styles of two diagrams never mix.
  const id = `mermaid-${crypto.randomUUID()}`
  // A `%%{init}%%` directive or front matter config in the source overrides
  // this theme, so a diagram that chooses its own theme keeps it.
  mermaid.initialize({ startOnLoad: false, securityLevel: 'strict', theme, suppressErrorRendering: true })
  try {
    const { svg } = await mermaid.render(id, source)
    return { svg: standalone(svg) }
  } catch (error) {
    return { error: String(error?.message || error || ''), line: errorLine(error) }
  } finally {
    for (const leftover of [id, `d${id}`, `i${id}`]) document.getElementById(leftover)?.remove()
  }
}

// Diagrams come from documents that other people send. DOMPurify removes
// scripts, event handlers, frames and script links, and keeps Mermaid's HTML
// labels in <foreignObject>. It works in an inert document, so nothing in the
// SVG runs or loads while it is checked. The app checks the result again.
const purifyOptions = { USE_PROFILES: { svg: true, svgFilters: true, html: true }, ADD_TAGS: ['foreignObject'], HTML_INTEGRATION_POINTS: { foreignobject: true }, RETURN_DOM: true }

function sanitized(markupOrNode) {
  const svg = DOMPurify.sanitize(markupOrNode, purifyOptions).querySelector('svg')
  if (!svg) throw new Error('The diagram is not an SVG image.')
  return svg
}

// Mermaid sizes most diagrams to their container. A standalone image gets its
// natural size in pixels instead, and is serialized as XML, so `<br>` in
// labels does not break it as an image file. Mermaid writes its labels as
// HTML, so the markup is parsed as HTML.
function standalone(markup) {
  const svg = sanitized(markup)
  const box = svg.viewBox.baseVal
  if (box && box.width > 0 && box.height > 0) {
    svg.setAttribute('width', String(Math.ceil(box.width)))
    svg.setAttribute('height', String(Math.ceil(box.height)))
    svg.style.removeProperty('max-width')
  }
  return new XMLSerializer().serializeToString(svg)
}

// The parsers report the failing line in different ways.
function errorLine(error) {
  const line = error?.hash?.loc?.first_line ?? (error?.hash?.line ?? -1) + 1
  return Number.isInteger(line) && line > 0 ? line : null
}

// Shows a rendered diagram at its natural size at the top left of the page,
// so the app can save it as PDF. Returns the size in CSS pixels. The SVG is
// checked before it enters the page.
window.showForExport = (markup) => {
  const svg = sanitized(new DOMParser().parseFromString(markup, 'image/svg+xml').documentElement)
  document.getElementById('export').replaceChildren(document.importNode(svg, true))
  const rect = document.querySelector('#export svg').getBoundingClientRect()
  return { width: Math.ceil(rect.width), height: Math.ceil(rect.height) }
}
