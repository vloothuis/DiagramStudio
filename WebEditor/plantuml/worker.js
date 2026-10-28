// Runs @plantuml/core in a Web Worker for the renderer page. The page can
// stop the worker when a render hangs, and starts a new one to give memory
// back. Messages from the page:
//   { type: 'render', id, source, dark }  renders a diagram.
//   { type: 'file', id, file | error }    answers a request for a file.
// Messages to the page:
//   { type: 'ready' }                      the engine has loaded.
//   { type: 'result', id, svg | error }    a render has finished.
//   { type: 'file', id, path, from, kind } asks for an included file.
import { setTextHeights } from './worker-dom.js'
import './viz-global.js'
import { renderToString } from './plantuml.js'

// The engine loads themes, emoji, icons and the standard library as scripts
// next to it. A worker cannot add script tags, so it imports them. Only
// bundled files load: the page's scheme serves nothing else.
self.PLANTUML_STDLIB_LOADER = (name, ok, fail) => {
  if (!/^[A-Za-z0-9][A-Za-z0-9._-]*\.js$/.test(name)) {
    fail(`${name} is not bundled.`)
    return
  }
  import(`./${name}`).then(() => ok(), () => fail(`${name} is not bundled.`))
}

// Local includes go to the page, which asks the app.
const fileRequests = new Map()
let nextFileRequest = 0
self.PLANTUML_FILE_LOADER = (path, from, ok, err, request) => {
  const id = nextFileRequest++
  fileRequests.set(id, { ok, err })
  postMessage({ type: 'file', id, path: String(path), from: from ?? null, kind: request?.kind ?? 'include' })
}

self.onmessage = ({ data }) => {
  if (data.type === 'heights') {
    setTextHeights(data.heights)
  } else if (data.type === 'file') {
    const request = fileRequests.get(data.id)
    fileRequests.delete(data.id)
    if (data.file) request?.ok(data.file.id, data.file.text)
    else request?.err(data.error || 'cannot include')
  } else if (data.type === 'render') {
    const lines = data.source.split(/\r\n|\r|\n/)
    const answer = (result) => postMessage({ type: 'result', id: data.id, ...result })
    const render = () => renderToString(lines, (svg) => answer({ svg }), (error) => answer({ error: String(error?.message || error || '') }), { dark: data.dark, maxSvgSize: 16384 })
    renderToString(RESET, render, render, {})
  }
}

// For a diagram of more than a few lines, the engine first tries the kind
// of the diagram it rendered last. After a class diagram, a sequence diagram
// with a diagram theme then came out as a class diagram. Rendering a short
// sequence diagram first gives every diagram the engine's usual order.
// renderer.js does the same on the page.
const RESET = ['@startuml', 'a -> b', 'activate a', '@enduml']

postMessage({ type: 'ready' })
