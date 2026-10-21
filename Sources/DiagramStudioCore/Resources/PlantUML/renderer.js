// Renders PlantUML diagrams for the app with @plantuml/core. The app keeps
// this page in a hidden web view and calls `renderDiagram` and
// `showForExport`. It sends one render at a time, so it knows which
// document an include belongs to.
import { renderToString } from './plantuml.js'

// Local includes: `!include`, `!includesub` and `!theme ... from`. The app
// reads the file, only from the document's folder, and answers with an id
// for the file and its text. The engine asks again for nested includes.
window.PLANTUML_FILE_LOADER = (path, from, ok, err, request) => {
  window.webkit.messageHandlers.plantumlFile.postMessage({ path: String(path), from: from ?? null, kind: request?.kind ?? 'include' })
    .then((file) => ok(file.id, file.text), (error) => err(String(error?.message || error)))
}

// Renders source, light or dark. Resolves to `{ svg }`, or to `{ error }`
// when the engine fails. A syntax error is an SVG error image, which the
// app recognises.
window.renderDiagram = (source, dark) => new Promise((resolve) => {
  const lines = source.split(/\r\n|\r|\n/)
  renderToString(lines, (svg) => resolve({ svg }), (error) => resolve({ error: String(error?.message || error || '') }), { dark, maxSvgSize: 16384 })
})

// Shows a rendered diagram as an image at its natural size at the top left
// of the page, so the app can save it as PDF. As an image, nothing in the
// SVG runs or loads. Resolves to the size in CSS pixels.
window.showForExport = (svg) => new Promise((resolve, reject) => {
  const image = new Image()
  image.onload = () => {
    image.style.width = `${image.naturalWidth}px`
    image.style.height = `${image.naturalHeight}px`
    resolve({ width: image.naturalWidth, height: image.naturalHeight })
  }
  image.onerror = () => reject(new Error('The diagram could not be drawn.'))
  image.src = `data:image/svg+xml;charset=utf-8,${encodeURIComponent(svg)}`
  document.getElementById('export').replaceChildren(image)
})

window.webkit.messageHandlers.plantumlReady.postMessage(true)
