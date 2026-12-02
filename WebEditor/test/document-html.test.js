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

test('marks the text of comments and numbers them', () => {
  const markdown = 'Some **bold** text here.\n\nNext paragraph.'
  const from = markdown.indexOf('bold'), to = markdown.indexOf(' here')
  const html = documentHTML(markdown, { comments: [{ number: 1, from, to }] })
  assert.equal(html, '<p>Some <strong><span id="comment-ref-1"></span><mark class="comment">bold</mark></strong><mark class="comment"> text</mark><sup class="comment-ref"><a href="#comment-1">1</a></sup> here.</p>\n<p>Next paragraph.</p>')
})

test('marks a comment across paragraphs and overlapping comments', () => {
  const markdown = 'One two.\n\nThree four.'
  const html = documentHTML(markdown, { comments: [{ number: 1, from: 4, to: 15 }, { number: 2, from: 10, to: 15 }] })
  assert.match(html, /<p>One <span id="comment-ref-1"><\/span><mark class="comment">two.<\/mark><\/p>/)
  assert.match(html, /<span id="comment-ref-2"><\/span><mark class="comment">Three<\/mark><sup class="comment-ref"><a href="#comment-1">1<\/a><\/sup><sup class="comment-ref"><a href="#comment-2">2<\/a><\/sup> four.<\/p>/)
})

test('puts the number after a link and marks atomic nodes whole', () => {
  const markdown = 'See [the docs](https://x.test) and `a < b` now.'
  const link = documentHTML(markdown, { comments: [{ number: 1, from: 9, to: 13 }] })
  assert.match(link, /<a href="https:\/\/x.test">the <span id="comment-ref-1"><\/span><mark class="comment">docs<\/mark><\/a><sup class="comment-ref">/)
  const code = documentHTML(markdown, { comments: [{ number: 1, from: markdown.indexOf('<'), to: markdown.indexOf('<') + 1 }] })
  assert.match(code, /<code><span id="comment-ref-1"><\/span><mark class="comment">a &#x3C; b<\/mark><\/code><sup/)
})

test('gives a comment that marks nothing its number at the next text', () => {
  const markdown = 'Intro\n\nDIAGRAM-1\n\nAfter'
  const at = markdown.indexOf('DIAGRAM-1')
  const html = documentHTML(markdown, { diagrams: { 'DIAGRAM-1': '<svg></svg>' }, comments: [{ number: 1, from: at, to: at + 3 }] })
  assert.match(html, /<p><sup class="comment-ref"><a href="#comment-1">1<\/a><\/sup>After<\/p>/)
})

test('marks many comments on many text nodes quickly and without copies of their numbers', () => {
  // 10,000 text nodes: code spans with plain words between them. The parser
  // itself slows down on far more inline markup in one paragraph.
  const markdown = Array.from({ length: 5000 }, (_, index) => `\`w${index}\` x`).join(' ')
  const comments = Array.from({ length: 500 }, (_, index) => ({ number: index + 1, from: index * 10, to: markdown.length - index * 10 }))
  let started = Date.now()
  documentHTML(markdown)
  const parse = Date.now() - started
  started = Date.now()
  const html = documentHTML(markdown, { comments })
  assert.ok(Date.now() - started < parse + 2000)
  assert.equal(html.match(/id="comment-ref-/g).length, 500)
  assert.equal(html.match(/<sup class="comment-ref">/g).length, 500)
  // One mark per text node and comment edge, whatever the number of comments on it.
  assert.ok(html.length < markdown.length * 12)
})
