// Renders PlantUML diagrams for the app. The engine, @plantuml/core, runs
// in a Web Worker (worker.js), so a render that hangs can be stopped and a
// new worker gives memory back. The app keeps this page in a hidden web view
// and calls `renderDiagram`, `stopEngine`, `replaceEngine` and
// `showForExport`. It sends one render at a time, so it knows which document
// an include belongs to.
//
// A worker's stack is about 20 times smaller than the page's, and a few
// diagrams need more, such as some emoji in notes. Those render again on
// the page, with a second copy of the engine that loads when first needed.

// Fonts that PlantUML, its bundled themes and the app's diagram themes use,
// in lower case. The worker cannot measure text heights exactly, so the page
// measures these once. WebKit knows the system fonts only by their generic
// names, `system-ui`, `ui-monospace` and `ui-rounded`.
const FAMILIES = ['system-ui', 'ui-monospace', 'ui-rounded', 'sans-serif', 'serif', 'monospace', 'sansserif', 'monospaced', 'dialog', 'dialoginput', 'arial', 'helvetica', 'verdana', 'courier', 'courier new', 'times', 'times new roman', 'georgia', 'tahoma', 'trebuchet ms', 'menlo', 'monaco', 'dejavu sans', 'dejavu sans mono', 'dejavu serif', 'hack', 'roboto', 'open sans', 'vl gothic', 'rec mono linear', 'rec mono semicasual']
const SIZES = 72

let textHeights = null
function measureTextHeights () {
  if (textHeights) return textHeights
  const svg = document.createElementNS('http://www.w3.org/2000/svg', 'svg')
  svg.style.position = 'absolute'
  svg.style.visibility = 'hidden'
  const texts = []
  for (const family of FAMILIES) {
    for (let size = 1; size <= SIZES; size++) {
      const text = document.createElementNS('http://www.w3.org/2000/svg', 'text')
      text.setAttribute('font-family', family)
      text.setAttribute('font-size', size)
      text.textContent = 'Hg'
      svg.appendChild(text)
      texts.push([family, size, text])
    }
  }
  document.body.appendChild(svg)
  textHeights = {}
  for (const [family, size, text] of texts) {
    textHeights[family] ??= {}
    textHeights[family][size] = text.getBBox().height
  }
  svg.remove()
  return textHeights
}

// The worker and the render it works on. A new worker starts when the page
// loads, after `replaceEngine`, and with the next render after `stopEngine`
// or after a render that did not finish in time.
let worker = null
let workerReady = null
let current = null

function startWorker () {
  worker = new Worker('./worker.js', { type: 'module' })
  const started = worker
  workerReady = new Promise((resolve, reject) => {
    started.onmessage = ({ data }) => {
      if (data.type === 'ready') {
        started.postMessage({ type: 'heights', heights: measureTextHeights() })
        resolve()
      } else if (data.type === 'result' && current?.id === data.id) {
        current.resolve(data.svg != null ? { svg: data.svg } : { error: data.error })
      } else if (data.type === 'file') {
        // Local includes: `!include`, `!includesub` and `!theme ... from`.
        // The app reads the file, only from the document's folder, and
        // answers with an id for the file and its text.
        window.webkit.messageHandlers.plantumlFile.postMessage({ path: data.path, from: data.from, kind: data.kind })
          .then((file) => started.postMessage({ type: 'file', id: data.id, file }),
            (error) => started.postMessage({ type: 'file', id: data.id, error: String(error?.message || error) }))
      }
    }
    started.onerror = (event) => {
      event.preventDefault()
      if (worker === started) worker = null
      reject(new Error(`The PlantUML engine did not start: ${event.message}`))
      current?.resolve({ error: 'The PlantUML engine stopped.' })
    }
  })
  workerReady.catch(() => {})
}

// Stops the worker to give its memory back. The next render starts another.
window.stopEngine = () => {
  worker?.terminate()
  worker = null
  current?.resolve({ error: 'The PlantUML engine was stopped.' })
}

// Stops the worker and starts a fresh one at once, so the next render does
// not wait for the engine to load. A render that arrives while it loads
// waits for it.
window.replaceEngine = () => {
  window.stopEngine()
  startWorker()
}

// Renders source, light or dark, within `timeout` milliseconds. Resolves to
// `{ svg }`, to `{ error }` when the engine fails, or to `{ timedOut: true }`.
// `onPage` is true when the page rendered it. A syntax error is an SVG error
// image, which the app recognises.
let nextRender = 0
window.renderDiagram = async (source, dark, timeout) => {
  if (!worker) startWorker()
  await workerReady
  const id = nextRender++
  const result = await new Promise((resolve) => {
    const timer = setTimeout(() => resolve({ timedOut: true }), timeout)
    current = { id, resolve: (value) => { clearTimeout(timer); resolve(value) } }
    worker.postMessage({ type: 'render', id, source, dark })
  })
  current = null
  if (result.timedOut) window.stopEngine()
  if (/Maximum call stack size exceeded/.test(result.error ?? '')) return { ...(await renderOnPage(source, dark)), onPage: true }
  return result
}

// The page's copy of the engine. It loads themes and the standard library
// with script tags, and asks the app for includes itself.
let pageEngine = null
function renderOnPage (source, dark) {
  if (!pageEngine) {
    runZeroDelayTimersPromptly()
    pageEngine = import('./viz-global.js').then(() => import('./plantuml.js'))
  }
  window.PLANTUML_FILE_LOADER = (path, from, ok, err, request) => {
    window.webkit.messageHandlers.plantumlFile.postMessage({ path: String(path), from: from ?? null, kind: request?.kind ?? 'include' })
      .then((file) => ok(file.id, file.text), (error) => err(String(error?.message || error)))
  }
  return pageEngine.then(({ renderToString }) => new Promise((resolve) => {
    const lines = source.split(/\r\n|\r|\n/)
    const render = () => renderToString(lines, (svg) => resolve({ svg }), (error) => resolve({ error: String(error?.message || error || '') }), { dark, maxSvgSize: 16384 })
    // A short sequence diagram first, as in worker.js.
    renderToString(['@startuml', 'a -> b', 'activate a', '@enduml'], render, render, {})
  }))
}

// WebKit runs the timers of a hidden page late, up to seconds. The engine
// waits for `setTimeout(callback, 0)` between its steps, so a render on the
// page took minutes. A message runs such a callback without that delay.
function runZeroDelayTimersPromptly () {
  const channel = new MessageChannel()
  const callbacks = new Map()
  let nextTimer = -1
  const { setTimeout, clearTimeout } = window
  channel.port1.onmessage = ({ data }) => {
    const callback = callbacks.get(data)
    callbacks.delete(data)
    callback?.()
  }
  window.setTimeout = (callback, delay, ...args) => {
    if (delay > 0 || typeof callback !== 'function') return setTimeout(callback, delay, ...args)
    const timer = nextTimer--
    callbacks.set(timer, () => callback(...args))
    channel.port2.postMessage(timer)
    return timer
  }
  window.clearTimeout = (timer) => (timer < 0 ? callbacks.delete(timer) : clearTimeout(timer))
}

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

startWorker()
workerReady.then(() => window.webkit.messageHandlers.plantumlReady.postMessage(true),
  (error) => window.webkit.messageHandlers.plantumlReady.postMessage(String(error?.message || error)))
