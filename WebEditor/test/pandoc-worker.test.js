import assert from 'node:assert/strict'
import { execFileSync } from 'node:child_process'
import { createHash } from 'node:crypto'
import fs from 'node:fs'
import os from 'node:os'
import path from 'node:path'
import test from 'node:test'

// The worker runs here with the pandoc.wasm of the installed package, which
// must be the one that pandoc.wasm.sha256 pins.
const wasm = fs.readFileSync(new URL('../node_modules/pandoc-wasm/src/pandoc.wasm', import.meta.url))
const pinned = fs.readFileSync(new URL('../pandoc/pandoc.wasm.sha256', import.meta.url), 'utf8')
  .split('\n').find((line) => line && !line.startsWith('#')).split(/\s+/)[0]

const messages = []
let delivered = () => {}
globalThis.self = globalThis
globalThis.postMessage = (message) => {
  messages.push(message)
  delivered()
}
globalThis.fetch = async (url) => (url === './pandoc.wasm' ? new Response(wasm) : new Response(null, { status: 404 }))
await import('../pandoc/worker.js')

function next(type) {
  return new Promise((resolve) => {
    const check = () => {
      const index = messages.findIndex((message) => message.type === type)
      if (index < 0) return
      delivered = () => {}
      resolve(messages.splice(index, 1)[0])
    }
    delivered = check
    check()
  })
}

async function convert(options, input, files = {}) {
  self.onmessage({ data: { type: 'convert', id: 1, options, input, files } })
  return next('result')
}

function unzip(bytes, file) {
  const folder = fs.mkdtempSync(path.join(os.tmpdir(), 'pandoc-worker-test-'))
  try {
    fs.writeFileSync(path.join(folder, 'out.zip'), bytes)
    return execFileSync('/usr/bin/unzip', ['-p', path.join(folder, 'out.zip'), file], { encoding: 'utf8' })
  } finally {
    fs.rmSync(folder, { recursive: true })
  }
}

test('the installed pandoc.wasm is the pinned one', () => {
  assert.equal(createHash('sha256').update(wasm).digest('hex'), pinned)
})

test('loads pandoc and converts to Word and OpenDocument', async () => {
  assert.deepEqual(await next('ready'), { type: 'ready' })
  const png = Uint8Array.from(Buffer.from('iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNkYAAAAAYAAjCB0C8AAAAASUVORK5CYII=', 'base64'))
  const markdown = '# Title\n\n![logo](logo.png)\n'
  const docx = await convert({ from: 'markdown', to: 'docx', 'output-file': 'out.docx' }, markdown, { 'logo.png': png })
  assert.ok(docx.output instanceof Uint8Array)
  assert.match(unzip(docx.output, 'word/document.xml'), /Heading1[\s\S]*Title[\s\S]*<a:blip/)
  const odt = await convert({ from: 'markdown', to: 'odt', 'output-file': 'out.odt' }, markdown, { 'logo.png': png })
  assert.match(unzip(odt.output, 'content.xml'), /<text:h[\s\S]*Title[\s\S]*Pictures\//)
})

test('returns standard output, and errors in standard error', async () => {
  const json = await convert({ from: 'markdown', to: 'json' }, '*a*')
  assert.match(json.stdout, /"t":"Emph"/)
  assert.equal(json.output, null)
  const failed = await convert({ from: 'nonsense', to: 'docx', 'output-file': 'out.docx' }, 'x')
  assert.match(failed.stderr, /Unknown input format/)
  assert.equal(failed.output, null)
})
