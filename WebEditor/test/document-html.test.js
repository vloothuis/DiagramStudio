import assert from 'node:assert/strict'
import test from 'node:test'
import { documentHTML, imageSources } from '../src/document-html.js'

test('renders GFM tables, task lists and code blocks', () => {
  const html = documentHTML('| A | B |\n| - | :-: |\n| 1 | 2 |\n\n- [x] done\n- [ ] open\n\n```swift\nlet a = 1 < 2\n```\n\n~~gone~~')
  assert.match(html, /<table>[\s\S]*<th>A<\/th>[\s\S]*<td align="center">2<\/td>/)
  assert.match(html, /<li class="task-list-item"><input type="checkbox" checked disabled> done<\/li>/)
  assert.match(html, /<input type="checkbox" disabled> open/)
  assert.match(html, /<pre><code class="language-swift">let a = 1 &#x3C; 2\n<\/code><\/pre>/)
  assert.match(html, /<del>gone<\/del>/)
})

test('leaves out raw HTML', () => {
  const html = documentHTML('<script>alert(1)</script>\n\nText <img src="x.png"> <iframe src="https://example.com"></iframe>')
  assert.doesNotMatch(html, /script|iframe|<img/)
  assert.match(html, /<p>Text  <\/p>/)
})

test('lists image sources, including reference images', () => {
  const markdown = '![a](a.png) ![b][ref] ![c](https://example.com/c.png) ![a again](a.png)\n\n[ref]: ../secret.png'
  assert.deepEqual(imageSources(markdown), ['a.png', '../secret.png', 'https://example.com/c.png'])
})

test('embeds allowed images, links remote ones and drops the rest', () => {
  const markdown = '![logo](logo.png) ![remote](https://example.com/r.png) ![key](/Users/x/.ssh/id_rsa) ![](../up.png)'
  const html = documentHTML(markdown, { images: { 'logo.png': 'data:image/png;base64,AAAA', 'https://example.com/r.png': { link: true } } })
  assert.match(html, /<img src="data:image\/png;base64,AAAA" alt="logo">/)
  assert.match(html, /<a href="https:\/\/example.com\/r.png">remote<\/a>/)
  assert.doesNotMatch(html, /id_rsa|up\.png/)
  assert.match(html, /key/)
})

test('replaces diagram keys with their SVG', () => {
  const html = documentHTML('Intro\n\nDIAGRAM-1\n\nNot DIAGRAM-1', { diagrams: { 'DIAGRAM-1': '<svg><text>A</text></svg>' } })
  assert.match(html, /<figure class="diagram"><svg><text>A<\/text><\/svg><\/figure>/)
  assert.match(html, /<p>Not DIAGRAM-1<\/p>/)
})

test('leaves out front matter', () => {
  assert.equal(documentHTML('---\ntitle: Something\ntags: [a, b]\n---\n\n# Heading\n'), '<h1>Heading</h1>')
  assert.equal(documentHTML('﻿+++\ntitle = "x"\n+++\nText'), '<p>Text</p>')
  // A rule and a heading after the start are not front matter.
  assert.equal(documentHTML('Text\n\n---\na: 1\n---\n'), '<p>Text</p>\n<hr>\n<h2>a: 1</h2>')
})
