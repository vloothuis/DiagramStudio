// A small DOM for @plantuml/core in a Web Worker, which has no DOM. The
// engine builds its SVG with createElementNS, setAttribute, appendChild and
// textContent, and turns it into text with XMLSerializer. It measures text
// with a canvas and with getBBox, and draws bitmaps on a canvas. This file
// gives it just those parts, and serialises like WebKit, so a worker render
// matches a render on a page.
const PREFIXES = { 'http://www.w3.org/1999/xlink': 'xlink', 'http://www.w3.org/XML/1998/namespace': 'xml' }

// Text heights from `setTextHeights` by lower case font family and size,
// measured with getBBox on the page. A worker cannot measure them itself:
// a canvas rounds font metrics to whole pixels.
let textHeights = {}
export const setTextHeights = (heights) => { textHeights = heights }

let measuringContext = null
const measure = (text, family, size) => {
  measuringContext ??= new OffscreenCanvas(1, 1).getContext('2d')
  measuringContext.font = `${size}px ${family}`
  return measuringContext.measureText(text)
}

class Node {
  constructor (document) {
    this.ownerDocument = document
    this.parentNode = null
    this.childNodes = []
  }

  get firstChild () { return this.childNodes[0] ?? null }
  get lastChild () { return this.childNodes.at(-1) ?? null }
  appendChild (child) { return this.insertBefore(child, null) }

  insertBefore (child, reference) {
    child.parentNode?.removeChild(child)
    child.parentNode = this
    const index = reference ? this.childNodes.indexOf(reference) : -1
    if (index < 0) this.childNodes.push(child)
    else this.childNodes.splice(index, 0, child)
    return child
  }

  removeChild (child) {
    const index = this.childNodes.indexOf(child)
    if (index >= 0) this.childNodes.splice(index, 1)
    child.parentNode = null
    return child
  }

  get textContent () { return this.childNodes.map((child) => child.textContent).join('') }
  set textContent (value) {
    for (const child of this.childNodes) child.parentNode = null
    this.childNodes = []
    if (value != null && value !== '') this.appendChild(new Text(this.ownerDocument, String(value)))
  }
}

class Text extends Node {
  constructor (document, data) {
    super(document)
    this.nodeType = 3
    this.data = data
  }

  get textContent () { return this.data }
  set textContent (value) { this.data = String(value) }
}

class ProcessingInstruction extends Node {
  constructor (document, target, data) {
    super(document)
    this.nodeType = 7
    this.target = target
    this.data = data
  }
}

class Element extends Node {
  constructor (document, namespace, name) {
    super(document)
    this.nodeType = 1
    this.namespaceURI = namespace
    this.tagName = this.nodeName = this.localName = name
    this.attributes = new Map()
    this.style = {}
  }

  setAttribute (name, value) { this.attributes.set(name, { namespace: null, value: String(value) }) }
  setAttributeNS (namespace, name, value) { this.attributes.set(name, { namespace, value: String(value) }) }
  getAttribute (name) { return this.attributes.get(name)?.value ?? null }
  hasAttribute (name) { return this.attributes.has(name) }
  removeAttribute (name) { this.attributes.delete(name) }

  // The engine only asks a text element for its height this way. SVG
  // collapses white space, so text of only spaces has no box.
  getBBox () {
    if (/^[ \t\n\r]*$/.test(this.textContent)) return { x: 0, y: 0, width: 0, height: 0 }
    const family = this.getAttribute('font-family')
    const size = Number(this.getAttribute('font-size'))
    const metrics = measure(this.textContent, family, size)
    const height = textHeights[(family ?? '').replace(/^['"]|['"]$/g, '').toLowerCase()]?.[size] ?? metrics.fontBoundingBoxAscent + metrics.fontBoundingBoxDescent
    return { x: 0, y: -metrics.fontBoundingBoxAscent, width: metrics.width, height }
  }
}

// An SVG image from a sprite, kept as text. The worker has no XML parser,
// so the text goes into the output as it is. The app checks the whole
// output with its own parser and sanitiser.
class RawSVG extends Node {
  constructor (text) {
    super(null)
    this.nodeType = 1
    this.tagName = 'svg'
    this.text = text
  }
}

// A canvas element. OffscreenCanvas draws and measures, but it can only
// make a PNG asynchronously, so toDataURL writes the PNG itself.
class Canvas {
  constructor () { this.canvas = new OffscreenCanvas(300, 150) }
  get width () { return this.canvas.width }
  set width (value) { this.canvas.width = value }
  get height () { return this.canvas.height }
  set height (value) { this.canvas.height = value }
  getContext (type) { return this.canvas.getContext(type) }

  toDataURL () {
    const image = this.canvas.getContext('2d').getImageData(0, 0, this.canvas.width, this.canvas.height)
    return 'data:image/png;base64,' + btoa(png(image))
  }
}

class Document extends Node {
  constructor () {
    super(null)
    this.nodeType = 9
    this.baseURI = self.location.href
    this.currentScript = null
    this.head = new Element(this, null, 'head')
    this.body = new Element(this, null, 'body')
  }

  get documentElement () { return this.childNodes.find((child) => child.nodeType === 1) ?? null }
  createElementNS (namespace, name) { return new Element(this, namespace, name) }
  createElement (name) { return name === 'canvas' ? new Canvas() : new Element(this, null, name) }
  createTextNode (data) { return new Text(this, String(data)) }
  createProcessingInstruction (target, data) { return new ProcessingInstruction(this, target, data) }
  importNode (node) { return node }
  getElementById () { return null }
}

const escapeText = (text) => text.replace(/&/g, '&amp;').replace(/</g, '&lt;').replace(/>/g, '&gt;')
const escapeAttribute = (text) => escapeText(text).replace(/"/g, '&quot;')

// Writes a node as XML, with namespace declarations where WebKit puts them.
function serialize (node, namespace = null, prefixes = new Set()) {
  if (node instanceof RawSVG) return node.text
  if (node.nodeType === 9) return node.childNodes.map((child) => serialize(child)).join('')
  if (node.nodeType === 3) return escapeText(node.data)
  if (node.nodeType === 7) return `<?${node.target} ${node.data}?>`
  let text = `<${node.tagName}`
  if (node.namespaceURI !== namespace && !node.attributes.has('xmlns')) text += ` xmlns="${node.namespaceURI ?? ''}"`
  let declared = prefixes
  for (const name of node.attributes.keys()) {
    if (name.startsWith('xmlns:')) declared = new Set(declared).add(name.slice(6))
  }
  for (const [name, attribute] of node.attributes) {
    const prefix = PREFIXES[attribute.namespace]
    if (prefix && prefix !== 'xml' && !declared.has(prefix)) {
      declared = new Set(declared).add(prefix)
      text += ` xmlns:${prefix}="${attribute.namespace}"`
    }
    text += ` ${name}="${escapeAttribute(attribute.value)}"`
  }
  if (node.childNodes.length === 0) return text + '/>'
  const children = node.childNodes.map((child) => serialize(child, node.namespaceURI, declared)).join('')
  return `${text}>${children}</${node.tagName}>`
}

// A PNG of image data, without compression.
function png (image) {
  const { width, height, data } = image
  const rows = new Uint8Array((width * 4 + 1) * height)
  for (let y = 0; y < height; y++) {
    rows.set(data.subarray(y * width * 4, (y + 1) * width * 4), y * (width * 4 + 1) + 1)
  }
  const blocks = []
  for (let offset = 0; offset < rows.length || offset === 0; offset += 65535) {
    const block = rows.subarray(offset, offset + 65535)
    const last = offset + 65535 >= rows.length ? 1 : 0
    blocks.push(new Uint8Array([last, block.length & 255, block.length >> 8, ~block.length & 255, (~block.length >> 8) & 255]), block)
  }
  const header = new Uint8Array(13)
  new DataView(header.buffer).setUint32(0, width)
  new DataView(header.buffer).setUint32(4, height)
  header.set([8, 6, 0, 0, 0], 8)
  const zlib = concat([new Uint8Array([0x78, 0x01]), ...blocks, uint32(adler32(rows))])
  const file = concat([new Uint8Array([137, 80, 78, 71, 13, 10, 26, 10]), chunk('IHDR', header), chunk('IDAT', zlib), chunk('IEND', new Uint8Array())])
  let binary = ''
  for (let i = 0; i < file.length; i += 32768) binary += String.fromCharCode(...file.subarray(i, i + 32768))
  return binary
}

function chunk (type, data) {
  const body = concat([new TextEncoder().encode(type), data])
  return concat([uint32(data.length), body, uint32(crc32(body))])
}

function concat (parts) {
  const result = new Uint8Array(parts.reduce((sum, part) => sum + part.length, 0))
  let offset = 0
  for (const part of parts) { result.set(part, offset); offset += part.length }
  return result
}

function uint32 (value) {
  const bytes = new Uint8Array(4)
  new DataView(bytes.buffer).setUint32(0, value >>> 0)
  return bytes
}

let crcTable = null
function crc32 (bytes) {
  crcTable ??= Array.from({ length: 256 }, (_, n) => {
    for (let k = 0; k < 8; k++) n = n & 1 ? 0xedb88320 ^ (n >>> 1) : n >>> 1
    return n >>> 0
  })
  let crc = 0xffffffff
  for (const byte of bytes) crc = crcTable[(crc ^ byte) & 255] ^ (crc >>> 8)
  return (crc ^ 0xffffffff) >>> 0
}

function adler32 (bytes) {
  let a = 1
  let b = 0
  for (let i = 0; i < bytes.length; i += 4096) {
    const end = Math.min(i + 4096, bytes.length)
    for (let j = i; j < end; j++) { a += bytes[j]; b += a }
    a %= 65521
    b %= 65521
  }
  return ((b << 16) | a) >>> 0
}

self.window = self
self.document = new Document()
self.XMLSerializer = class { serializeToString (node) { return serialize(node) } }
self.DOMParser = class {
  parseFromString (text) {
    const document = new Document()
    const start = text.search(/<svg[\s>]/)
    const end = text.lastIndexOf('</svg>')
    if (start >= 0 && end > start) document.appendChild(new RawSVG(text.slice(start, end + 6)))
    return document
  }
}
