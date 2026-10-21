// Converts documents with pandoc for Word and OpenDocument export. pandoc
// runs in a Web Worker (worker.js), so a conversion that hangs can be
// stopped. The app opens this page in a hidden web view only when an export
// needs it, calls `convertDocument`, and closes the page when it has been
// idle for a while, which gives pandoc's memory back.

let worker = null
let workerReady = null
let current = null

function startWorker () {
  worker = new Worker('./worker.js', { type: 'module' })
  const started = worker
  workerReady = new Promise((resolve, reject) => {
    started.onmessage = ({ data }) => {
      if (data.type === 'ready') resolve()
      else if (data.type === 'failed') reject(new Error(data.error))
      else if (data.type === 'result' && current?.id === data.id) current.resolve(data)
    }
    started.onerror = (event) => {
      event.preventDefault()
      if (worker === started) worker = null
      reject(new Error(`pandoc did not start: ${event.message}`))
      current?.resolve({ error: 'pandoc stopped.' })
    }
  })
  workerReady.catch(() => {})
}

// Stops the worker. The next conversion starts another.
window.stopEngine = () => {
  worker?.terminate()
  worker = null
  current?.resolve({ error: 'pandoc was stopped.' })
}

function fromBase64 (text) {
  const binary = atob(text)
  const bytes = new Uint8Array(binary.length)
  for (let index = 0; index < binary.length; index++) bytes[index] = binary.charCodeAt(index)
  return bytes
}

function toBase64 (bytes) {
  let binary = ''
  for (let index = 0; index < bytes.length; index += 0x8000) {
    binary += String.fromCharCode(...bytes.subarray(index, index + 0x8000))
  }
  return btoa(binary)
}

// Converts `input` with pandoc's `options`, within `timeout` milliseconds.
// `files` maps file names to their contents in base64; pandoc sees no other
// files. Resolves to `{ stdout, stderr, output }`, with the output file in
// base64 or null, to `{ error }`, or to `{ timedOut: true }`.
let nextConversion = 0
window.convertDocument = async (options, input, files, timeout) => {
  if (!worker) startWorker()
  await workerReady
  const id = nextConversion++
  const contents = Object.fromEntries(Object.entries(files).map(([name, text]) => [name, fromBase64(text)]))
  const result = await new Promise((resolve) => {
    const timer = setTimeout(() => resolve({ timedOut: true }), timeout)
    current = { id, resolve: (value) => { clearTimeout(timer); resolve(value) } }
    worker.postMessage({ type: 'convert', id, options, input, files: contents }, Object.values(contents).map((bytes) => bytes.buffer))
  })
  current = null
  if (result.timedOut || result.error) {
    window.stopEngine()
    return result.timedOut ? { timedOut: true } : { error: result.error }
  }
  return { stdout: result.stdout, stderr: result.stderr, output: result.output ? toBase64(result.output) : null }
}

startWorker()
workerReady.then(() => window.webkit.messageHandlers.pandocReady.postMessage(true),
  (error) => window.webkit.messageHandlers.pandocReady.postMessage(String(error?.message || error)))
