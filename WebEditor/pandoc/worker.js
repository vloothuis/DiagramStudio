// Runs pandoc in a Web Worker for the pandoc page. pandoc is the official
// WebAssembly build from the pandoc-wasm package. It sees only the files in
// each message, in a file system in memory, and it has no network access.
// Messages from the page:
//   { type: 'convert', id, options, input, files }  converts a document.
// Messages to the page:
//   { type: 'ready' }                    pandoc has loaded.
//   { type: 'failed', error }            pandoc could not load.
//   { type: 'result', id, stdout, stderr, output, error }
//                                        a conversion has finished.
import { createPandocInstance } from '../node_modules/pandoc-wasm/src/core.js'

const pandoc = fetch('./pandoc.wasm')
  .then((response) => {
    if (!response.ok) throw new Error(`pandoc.wasm could not be read (${response.status}).`)
    return response.arrayBuffer()
  })
  .then((binary) => createPandocInstance(binary))

self.onmessage = async ({ data }) => {
  if (data.type !== 'convert') return
  try {
    const { convert } = await pandoc
    const files = Object.fromEntries(Object.entries(data.files).map(([name, bytes]) => [name, new Blob([bytes])]))
    const result = await convert(data.options, data.input, files)
    const name = data.options['output-file']
    const output = name && result.files[name] ? new Uint8Array(await result.files[name].arrayBuffer()) : null
    postMessage({ type: 'result', id: data.id, stdout: result.stdout, stderr: result.stderr, output }, output ? [output.buffer] : [])
  } catch (error) {
    // pandoc may not be usable after an error in its runtime, so the page
    // starts a new worker for the next conversion.
    postMessage({ type: 'result', id: data.id, error: String(error?.message || error || 'pandoc stopped.') })
  }
}

pandoc.then(() => postMessage({ type: 'ready' }), (error) => postMessage({ type: 'failed', error: String(error?.message || error) }))
