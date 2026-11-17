import assert from 'node:assert/strict'
import test from 'node:test'
import { EditorState as ProseState, TextSelection } from '@milkdown/kit/prose/state'
import { EditorState } from '@codemirror/state'
import { adjacentFinding, documentRanges, findingRange, findingsKey, findingsPlugin, fixChanges, keepSourceFindings, lineStarts, proseFindings, proseFixTransaction, proseRevealTransaction, revealedFindingField, revealedFindingPlugin, revealedKey, revealScroll, setSourceFindings, sourceFindings, sourceFindingsField, sourceFixSpec, sourceRevealSpec, textRanges } from '../src/findings.js'
import { milkdown } from './milkdown-headless.js'

const { parse, serialize } = await milkdown()

// The text of each range that a finding at `line` and `column` underlines.
const underlined = (text, finding) => {
  const range = findingRange(text, lineStarts(text), finding)
  return range && text.slice(range.from, range.to)
}

test('finds a word from its line and column', () => {
  const text = 'First line\nSecond word here\n'
  assert.equal(underlined(text, { line: 2, column: 8 }), 'word')
  assert.equal(underlined(text, { line: 1, column: 1 }), 'First')
  // A column on a space underlines that space.
  assert.equal(underlined(text, { line: 1, column: 6 }), ' ')
})

test('counts columns in characters, not in UTF-16 units', () => {
  const text = 'A 😀 émoji café\n'
  assert.equal(underlined(text, { line: 1, column: 5 }), 'émoji')
  assert.equal(underlined(text, { line: 1, column: 3, endColumn: 3 }), '😀')
  assert.equal(underlined(text, { line: 1, column: 11 }), 'café')
})

test('takes the end column as part of the finding', () => {
  const text = 'one two three\nfour five\n'
  assert.equal(underlined(text, { line: 1, column: 5, endColumn: 7 }), 'two')
  assert.equal(underlined(text, { line: 1, column: 5, endLine: 2, endColumn: 4 }), 'two three\nfour')
  // An end past the line stops at the end of the line.
  assert.equal(underlined(text, { line: 2, column: 6, endColumn: 99 }), 'five')
})

test('ignores places that the text does not have', () => {
  const text = 'short\n'
  assert.equal(underlined(text, { line: 3, column: 1 }), null)
  assert.equal(underlined(text, { line: 1, column: 40 }), null)
  assert.equal(underlined(text, { line: 0, column: 1 }), null)
  // The column after the last character is the end of the line: nothing to underline.
  assert.equal(underlined(text, { line: 1, column: 6 }), null)
})

test('keeps Windows line endings out of the range', () => {
  assert.equal(underlined('one\r\ntwo\r\n', { line: 1, column: 1, endColumn: 9 }), 'one')
})

test('sorts the findings and drops those without a message', () => {
  const ranges = textRanges('b a\n', [
    { line: 1, column: 3, message: 'second', severity: 'note' },
    { line: 1, column: 1, message: 'first', severity: 'odd' },
    { line: 1, column: 1, message: '' },
  ])
  assert.deepEqual(ranges.map(range => [range.from, range.message, range.severity]), [[0, 'first', 'warning'], [2, 'second', 'note']])
})

// MARK: Milkdown

const blockText = node => serialize(node.type.schema.topNodeType.create(null, [node]))
const isDiagram = node => node.type.name === 'code_block' && ['plantuml', 'mermaid'].includes(node.attrs.language)

// The document text of each finding in the Markdown of a document.
function documentTexts(markdown, findings) {
  const doc = parse(markdown)
  const text = serialize(doc)
  const ranges = documentRanges(doc, text, findings, blockText, isDiagram)
  return { text, found: ranges.map(range => doc.textBetween(range.from, range.to, '\n')) }
}

// The line and column of the first `word` in a text.
function place(text, word, occurrence = 0) {
  let index = -1
  for (let count = 0; count <= occurrence; count += 1) index = text.indexOf(word, index + 1)
  const before = text.slice(0, index)
  const line = before.split('\n').length
  return { line, column: [...before.slice(before.lastIndexOf('\n') + 1)].length + 1, endColumn: [...before.slice(before.lastIndexOf('\n') + 1)].length + [...word].length, message: word }
}

test('maps findings in Markdown to the document', () => {
  const markdown = '# The title\n\nSome **bold** text and a [link](https://example.com/target) here.\n\n* first item\n* second item\n\n> quoted words\n'
  const doc = parse(markdown)
  const text = serialize(doc)
  const words = ['title', 'bold', 'text', 'link', 'here', 'second', 'quoted']
  const { found } = documentTexts(markdown, words.map(word => place(text, word)))
  assert.deepEqual(found, words)
})

test('skips the link target after the link text', () => {
  const markdown = 'See [the docs](https://example.com/docs) for docs.\n'
  const text = serialize(parse(markdown))
  // The second "docs" in the text is in the target; the third is after the link.
  const { found } = documentTexts(markdown, [place(text, 'docs', 2)])
  assert.deepEqual(found, ['docs'])
  const doc = parse(markdown)
  const [range] = documentRanges(doc, text, [place(text, 'docs', 2)], blockText)
  assert.equal(doc.textBetween(range.from, doc.content.size), 'docs.')
})

test('drops findings in Markdown that the document does not show', () => {
  const markdown = '# Title\n\nText.\n'
  const text = serialize(parse(markdown))
  // The `#` of the heading.
  const { found } = documentTexts(markdown, [{ line: 1, column: 1, endColumn: 1, message: 'hash' }])
  assert.deepEqual(found, [])
  assert.equal(text.startsWith('# Title'), true)
})

test('keeps findings in code blocks and drops those in diagrams', () => {
  const markdown = 'Intro.\n\n```js\nconst value = 1\n```\n\n```plantuml\nA -> B : hello\n```\n\nAfter the diagram.\n'
  const text = serialize(parse(markdown))
  const { found } = documentTexts(markdown, [place(text, 'value'), place(text, 'hello'), place(text, 'After')])
  assert.deepEqual(found, ['value', 'After'])
})

test('maps findings in tables and with escaped characters', () => {
  const markdown = '| Name | Note |\n| --- | --- |\n| alpha | 2 * 3 is six |\n\nA star \\* and more words.\n'
  const text = serialize(parse(markdown))
  const { found } = documentTexts(markdown, [place(text, 'alpha'), place(text, 'six'), place(text, 'more')])
  assert.deepEqual(found, ['alpha', 'six', 'more'])
})

test('maps a finding over several lines and inline code', () => {
  const markdown = 'One `code` two\nthree four.\n'
  const doc = parse(markdown)
  const text = serialize(doc)
  const start = place(text, 'two'), end = place(text, 'three')
  const { found } = documentTexts(markdown, [{ line: start.line, column: start.column, endLine: end.line, endColumn: end.endColumn, message: 'm' }])
  assert.equal(found[0].replace(/\s+/g, ' '), 'two three')
})

test('the plugin keeps findings per checker, moves them with edits and drops them on request', () => {
  const doc = parse('Alpha beta gamma.\n')
  let state = ProseState.create({ doc, plugins: [findingsPlugin()] })
  assert.equal(findingsKey.getState(state).revision, 0)
  const position = word => {
    let found = null
    state.doc.descendants((node, pos) => { if (node.isText && found === null && node.text.includes(word)) found = pos + node.text.indexOf(word) })
    return found
  }
  const range = (word, severity = 'warning') => ({ from: position(word), to: position(word) + word.length, severity, message: `about ${word}` })
  state = state.apply(state.tr.setMeta(findingsKey, { set: 'one', name: 'One', ranges: [range('beta')] }))
  state = state.apply(state.tr.setMeta(findingsKey, { set: 'two', name: 'Two', ranges: [range('gamma', 'note')] }))
  assert.deepEqual(proseFindings(state).map(f => [f.checker, state.doc.textBetween(f.from, f.to)]), [['one', 'beta'], ['two', 'gamma']])
  // A new run of a checker replaces its findings.
  state = state.apply(state.tr.setMeta(findingsKey, { set: 'one', name: 'One', ranges: [range('Alpha')] }))
  assert.deepEqual(proseFindings(state).map(f => state.doc.textBetween(f.from, f.to)), ['Alpha', 'gamma'])
  // An edit moves them and changes the revision.
  state = state.apply(state.tr.insertText('New ', 1))
  assert.equal(findingsKey.getState(state).revision, 1)
  assert.deepEqual(proseFindings(state).map(f => state.doc.textBetween(f.from, f.to)), ['Alpha', 'gamma'])
  state = state.apply(state.tr.setMeta(findingsKey, { keep: ['two'] }))
  assert.deepEqual(proseFindings(state).map(f => f.checker), ['two'])
  // The decorations carry the classes and the hover text.
  const [decoration] = findingsKey.getState(state).decorations.find()
  assert.equal(decoration.type.attrs.class, 'finding finding-note')
  assert.equal(decoration.type.attrs.title, 'about gamma (Two)')
})

test('a suggestion shows as a struck-through finding with a widget, in both editors', () => {
  let state = ProseState.create({ doc: parse('Alpha beta gamma.\n'), plugins: [findingsPlugin()] })
  const ranges = [{ from: 7, to: 11, severity: 'review', message: 'm', id: 'review#1', suggestion: 'delta' }, { from: 1, to: 6, severity: 'review', message: 'n', id: 'review#2' }]
  state = state.apply(state.tr.setMeta(findingsKey, { set: 'review', name: 'Review', ranges }))
  const all = findingsKey.getState(state).decorations.find()
  assert.equal(all.length, 3)
  assert.deepEqual(all.filter(d => d.spec.widget).map(d => [d.from, d.spec.id]), [[11, 'review#1']])
  assert.equal(all.find(d => d.spec.id === 'review#1' && !d.spec.widget).type.attrs.class, 'finding finding-review finding-deleted')
  // The widget is not a finding, and accepting takes both away.
  assert.deepEqual(proseFindings(state).map(f => [f.id, f.suggestion]), [['review#2', undefined], ['review#1', 'delta']])
  state = state.apply(proseFixTransaction(state, [{ id: 'review#1', text: 'delta' }]))
  assert.equal(state.doc.textContent, 'Alpha delta gamma.')
  assert.deepEqual(findingsKey.getState(state).decorations.find().map(d => d.spec.id), ['review#2'])

  // A Markdown suggestion goes in as Milkdown reads it, not as its source.
  const accept = (text, suggestion) => {
    let prose = ProseState.create({ doc: parse(text), plugins: [findingsPlugin()] })
    const column = text.indexOf('beta') + 1
    const [range] = documentRanges(prose.doc, text, [{ line: 1, column, endColumn: column + 3, message: 'm', severity: 'review', id: 'r', suggestion }], blockText)
    prose = prose.apply(prose.tr.setMeta(findingsKey, { set: 'review', name: 'Review', ranges: [range] }))
    return serialize(prose.apply(proseFixTransaction(prose, [{ id: 'r', text: suggestion, markdown: true }], parse)).doc)
  }
  assert.equal(accept('Alpha beta gamma.\n', '**delta** and `code`'), 'Alpha **delta** and `code` gamma.\n')
  assert.equal(accept('Alpha *beta* gamma.\n', 'delta'), 'Alpha *delta* gamma.\n')
  assert.equal(accept('Alpha beta\n', 'beta\n\n- one\n- **two**'), 'Alpha beta\n\n* one\n* **two**\n')
  // Without `markdown`, a fix is the text itself.
  assert.equal(state.apply(proseFixTransaction(state, [{ id: 'review#2', text: '**x**' }], parse)).doc.textContent, '**x** delta gamma.')

  let source = EditorState.create({ doc: 'Alpha beta gamma.\n', extensions: [sourceFindingsField] })
  const found = textRanges(source.doc.toString(), [{ line: 1, column: 7, endColumn: 10, message: 'm', severity: 'review', id: 'review#1', suggestion: '' }])
  assert.equal(found[0].suggestion, '')
  source = source.update({ effects: setSourceFindings.of({ checker: 'review', name: 'Review', ranges: found }) }).state
  assert.equal(source.field(sourceFindingsField).size, 2)
  assert.deepEqual(sourceFindings(source).map(f => [source.sliceDoc(f.from, f.to), f.suggestion]), [['beta', '']])
  source = source.update(sourceFixSpec(source, [{ id: 'review#1', text: '' }])).state
  assert.equal(source.field(sourceFindingsField).size, 0)
})

// MARK: Source editor

test('the source editor keeps findings per checker', () => {
  let state = EditorState.create({ doc: 'one two\nthree\n', extensions: [sourceFindingsField] })
  const ranges = textRanges(state.doc.toString(), [{ line: 2, column: 1, message: 'three', severity: 'error' }, { line: 1, column: 5, message: 'two' }])
  state = state.update({ effects: setSourceFindings.of({ checker: 'a', name: 'A', ranges }) }).state
  state = state.update({ effects: setSourceFindings.of({ checker: 'b', name: 'B', ranges: textRanges(state.doc.toString(), [{ line: 1, column: 1, message: 'one' }]) }) }).state
  assert.deepEqual(sourceFindings(state).map(f => [f.checker, state.sliceDoc(f.from, f.to)]), [['b', 'one'], ['a', 'two'], ['a', 'three']])
  state = state.update({ changes: { from: 0, insert: 'zero ' } }).state
  assert.deepEqual(sourceFindings(state).map(f => state.sliceDoc(f.from, f.to)), ['one', 'two', 'three'])
  state = state.update({ effects: keepSourceFindings.of(['b']) }).state
  assert.deepEqual(sourceFindings(state).map(f => f.message), ['one'])
})

// MARK: Next and previous

test('goes to the next and previous finding, and around', () => {
  const ranges = [{ from: 2, to: 4 }, { from: 10, to: 12 }, { from: 20, to: 25 }]
  assert.equal(adjacentFinding(ranges, { from: 0, to: 0 }, 1), ranges[0])
  // A cursor at the start of a finding goes to that finding.
  assert.equal(adjacentFinding(ranges, { from: 10, to: 10 }, 1), ranges[1])
  // A selected finding goes to the next one.
  assert.equal(adjacentFinding(ranges, { from: 10, to: 12 }, 1), ranges[2])
  assert.equal(adjacentFinding(ranges, { from: 20, to: 25 }, 1), ranges[0])
  assert.equal(adjacentFinding(ranges, { from: 10, to: 12 }, -1), ranges[0])
  assert.equal(adjacentFinding(ranges, { from: 2, to: 4 }, -1), ranges[2])
  assert.equal(adjacentFinding([], { from: 0, to: 0 }, 1), null)
})

// MARK: Fixes

// Accepts suggestions in a Markdown text as the app does: each is
// { quote, suggestion }, found by its quote, with the quote as `source`.
function acceptSuggestions(text, suggestions) {
  const doc = parse(text)
  const markdown = serialize(doc)
  let state = ProseState.create({ doc, plugins: [findingsPlugin()] })
  const starts = lineStarts(markdown)
  const findings = suggestions.map(({ quote, suggestion }, index) => {
    // The editor pads a table's cells in its own way.
    const found = new RegExp(quote.split(/\s+/).map(word => word.replace(/[.*+?^${}()|[\]\\]/g, '\\$&')).join('\\s+')).exec(markdown)
    const from = found.index
    const line = starts.findLastIndex(start => start <= from)
    const column = [...markdown.slice(starts[line], from)].length + 1
    return { line: line + 1, column, endColumn: column + [...found[0]].length - 1, message: 'm', severity: 'review', id: `r${index}`, suggestion }
  })
  const ranges = documentRanges(state.doc, markdown, findings, blockText)
  assert.equal(ranges.length, suggestions.length)
  state = state.apply(state.tr.setMeta(findingsKey, { set: 'review', name: 'Review', ranges }))
  const edits = suggestions.map(({ quote, suggestion }, index) => ({ id: `r${index}`, text: suggestion, markdown: true, source: quote }))
  const transaction = proseFixTransaction(state, edits, parse, blockText)
  assert.equal(transaction.getMeta(findingsKey).remove.length, suggestions.length)
  return serialize(state.apply(transaction).doc)
}

test('a suggestion changes the Markdown of its block, so it can add a table row or a list item', () => {
  const table = '| Term | Meaning |\n| :--- | :--- |\n| NVI | National index |\n| SBI | Standard classification |\n| ZR | Register |\n'
  const rows = text => text.trim().split('\n').map(row => row.split('|').map(cell => cell.trim()).filter(Boolean).join(' / ')).filter(row => !row.startsWith(':'))
  // The quote is part of a row, with the padding of the file; the
  // suggestion puts a row before it.
  const one = acceptSuggestions(table, [{ quote: '| NVI | National index', suggestion: '| Emergency access | Access when life is at risk |\n| NVI       | National index' }])
  assert.deepEqual(rows(one), ['Term / Meaning', 'Emergency access / Access when life is at risk', 'NVI / National index', 'SBI / Standard classification', 'ZR / Register'])
  // Accept All: three suggestions in the same table, as one change.
  const all = acceptSuggestions(table, [
    { quote: '| NVI | National index', suggestion: '| Emergency access | Access when life is at risk |\n| NVI | National index' },
    { quote: '| SBI | Standard classification', suggestion: '| SAML | A standard |\n| SBI | Standard classification' },
    { quote: '| ZR | Register', suggestion: '| Token | A proof |\n| ZR | Register' },
  ])
  assert.deepEqual(rows(all), ['Term / Meaning', 'Emergency access / Access when life is at risk', 'NVI / National index', 'SAML / A standard', 'SBI / Standard classification', 'Token / A proof', 'ZR / Register'])
  // A list item, and text with marks in a paragraph.
  assert.equal(acceptSuggestions('* one\n* two\n', [{ quote: 'one', suggestion: 'one\n* one and a half' }]), '* one\n* one and a half\n* two\n')
  assert.equal(acceptSuggestions('Alpha *beta* gamma, beta.\n', [{ quote: 'gamma, beta', suggestion: '**delta**' }]), 'Alpha *beta* **delta**.\n')
  assert.equal(acceptSuggestions('Intro.\n\nSee the appendix.\n\n# Next\n', [{ quote: 'See the appendix.', suggestion: 'See the appendix.\n\n**Decisions**\n\n1. One\n2. Two' }]),
    'Intro.\n\nSee the appendix.\n\n**Decisions**\n\n1. One\n2. Two\n\n# Next\n')
  // Of the same words twice in a block, the ones at the finding.
  const twice = parse('The types and the types.\n')
  let state = ProseState.create({ doc: twice, plugins: [findingsPlugin()] })
  state = state.apply(state.tr.setMeta(findingsKey, { set: 'review', name: 'Review', ranges: [{ from: 19, to: 24, severity: 'review', message: 'm', id: 'r', suggestion: 'kinds' }] }))
  assert.equal(state.doc.textBetween(19, 24), 'types')
  assert.equal(serialize(state.apply(proseFixTransaction(state, [{ id: 'r', text: 'kinds', markdown: true, source: 'types' }], parse, blockText)).doc), 'The types and the kinds.\n')
  // A source that the block does not have: the suggestion goes in as text.
  assert.equal(serialize(state.apply(proseFixTransaction(state, [{ id: 'r', text: '**kinds**', markdown: true, source: 'other words' }], parse, blockText)).doc), 'The types and the **kinds**.\n')
})

test('a fix changes only the range of its finding, and only while it holds the reported text', () => {
  const found = [{ id: 'a', from: 4, to: 9, text: 'utilize' }, { id: 'b', from: 20, to: 24, text: 'very' }, { id: 'c', from: 20, to: 24, text: 'very' }]
  // Last first, so the earlier range stays where it is.
  assert.deepEqual(fixChanges(found, [{ id: 'a', text: 'use', expected: 'utilize' }, { id: 'b', text: '' }]),
    [{ id: 'b', from: 20, to: 24, insert: '' }, { id: 'a', from: 4, to: 9, insert: 'use' }])
  // A changed text, an unknown id and an overlapping fix are left alone.
  assert.deepEqual(fixChanges(found, [{ id: 'a', text: 'use', expected: 'utilise' }, { id: 'x', text: 'y' }]), [])
  assert.deepEqual(fixChanges(found, [{ id: 'b', text: 'quite' }, { id: 'c', text: 'rather' }]).map(change => change.id), ['b'])
})

test('the source editor fixes findings and drops them', () => {
  const doc = '---\ntitle: utilize\n---\n\nWe utilize | tables | here.\n\n```mermaid\ngraph TD; utilize\n```\nThen utilize it.\n'
  let state = EditorState.create({ doc, extensions: [sourceFindingsField] })
  const text = state.doc.toString()
  const ranges = textRanges(text, [
    { ...place(text, 'utilize', 1), message: 'm', id: 'one', fixes: ['use'] },
    { ...place(text, 'utilize', 3), message: 'm', id: 'two', fixes: ['use'] },
  ])
  state = state.update({ effects: setSourceFindings.of({ checker: 'vale', name: 'Vale', ranges }) }).state
  assert.deepEqual(sourceFindings(state).map(finding => finding.fixes), [['use'], ['use']])
  const spec = sourceFixSpec(state, [{ id: 'one', text: 'use', expected: 'utilize' }, { id: 'two', text: 'use', expected: 'utilize' }])
  state = state.update(spec).state
  assert.equal(state.doc.toString(), doc.replace('We utilize', 'We use').replace('Then utilize', 'Then use'))
  assert.deepEqual(sourceFindings(state), [])
})

test('Milkdown fixes a finding in a table and keeps the front matter, the diagram and the marks', () => {
  const markdown = '---\ntitle: utilize\n---\n\n| Word | Note |\n| --- | --- |\n| **utilize** | x |\n\n```mermaid\ngraph TD; utilize\n```\n\nPlease utilize it.\n'
  const doc = parse(markdown)
  const text = serialize(doc)
  let state = ProseState.create({ doc, plugins: [findingsPlugin()] })
  const findings = [{ ...place(text, 'utilize', 1), message: 'm', id: 'table' }, { ...place(text, 'utilize', 3), message: 'm', id: 'text' }]
  const ranges = documentRanges(doc, text, findings, blockText, isDiagram)
  assert.deepEqual(ranges.map(range => range.id), ['table', 'text'])
  state = state.apply(state.tr.setMeta(findingsKey, { set: 'vale', name: 'Vale', ranges }))
  const transaction = proseFixTransaction(state, [{ id: 'table', text: 'use', expected: 'utilize' }, { id: 'text', text: 'use', expected: 'utilize' }])
  state = state.apply(transaction)
  // The table pads its columns again, so compare with the fixed Markdown as Milkdown writes it.
  assert.equal(serialize(state.doc), serialize(parse(markdown.replace('**utilize**', '**use**').replace('Please utilize', 'Please use'))))
  assert.deepEqual(proseFindings(state), [])
  // A finding whose text changed is not fixed.
  const after = serialize(state.doc)
  const late = documentRanges(state.doc, after, [{ ...place(after, 'use', 0), message: 'm', id: 'late' }], blockText, isDiagram)
  state = state.apply(state.tr.setMeta(findingsKey, { set: 'vale', name: 'Vale', ranges: late }))
  assert.equal(proseFixTransaction(state, [{ id: 'late', text: 'apply', expected: 'utilize' }]), null)
})

// MARK: Revealing a finding

test('scrolls a range into the window only when it is outside, and then to the middle', () => {
  // The window shows 0 to 600, below a find bar of 40.
  assert.equal(revealScroll(100, 120, 40, 600), 0)
  // Below the window: the middle of the range goes to the middle of the window.
  assert.equal(revealScroll(5000, 5020, 40, 600), 5010 - 320)
  // Above it, under the find bar, and partly cut off at the bottom.
  assert.equal(revealScroll(-300, -280, 40, 600), -290 - 320)
  assert.equal(revealScroll(45, 60, 40, 600), 52.5 - 320)
  assert.equal(revealScroll(590, 610, 40, 600), 600 - 320)
})

// A long document with front matter, a table and a diagram, and a finding
// in each place that the editor shows; the last is far down.
const longMarkdown = ['---', 'title: alpha', '---', '', '# Title', '', '| A | B |', '| --- | --- |', '| alpha | two |', '',
  '```mermaid', 'graph TD', '  A[alpha] --> B', '```', '',
  ...Array.from({ length: 200 }, (_, index) => `Paragraph ${index + 1} has ordinary words.\n`), 'At the end comes alpha.', ''].join('\n')

// The Milkdown state of `longMarkdown` with a finding at each "alpha" that
// the document shows, with ids a0, a1 and so on.
function longProseState() {
  const doc = parse(longMarkdown)
  const text = serialize(doc)
  const findings = Array.from({ length: 4 }, (_, index) => ({ ...place(text, 'alpha', index), message: `alpha ${index}`, id: `a${index}` }))
  const ranges = documentRanges(doc, text, findings, blockText, isDiagram)
  const state = ProseState.create({ doc, plugins: [findingsPlugin(), revealedFindingPlugin()] })
  return state.apply(state.tr.setMeta(findingsKey, { set: 'vale', name: 'Vale', ranges }))
}

const select = (tr, from, to) => tr.setSelection(TextSelection.create(tr.doc, from, to))

test('Milkdown selects and marks a finding by its id, in the front matter, a table and far down', () => {
  let state = longProseState()
  // The diagram's finding is not in the editor.
  assert.deepEqual(proseFindings(state).map(finding => finding.id), ['a0', 'a1', 'a3'])
  for (const id of ['a0', 'a1', 'a3']) {
    const revealed = proseRevealTransaction(state, id, select)
    state = state.apply(revealed.transaction)
    const { from, to } = state.selection
    assert.equal(state.doc.textBetween(from, to), 'alpha', id)
    assert.deepEqual([from, to], [revealed.finding.from, revealed.finding.to])
    const mark = revealedKey.getState(state)
    assert.deepEqual([mark.from, mark.to], [from, to])
    assert.match(mark.className, /^finding-revealed finding-flash-[01]$/)
  }
  // The last finding is far down the document.
  assert.ok(state.selection.from > state.doc.content.size * 0.9)
  assert.equal(proseRevealTransaction(state, 'a2', select), null)
  assert.equal(proseRevealTransaction(state, 'gone', select), null)
})

test('each reveal flashes again, and the mark goes when the selection or the text changes', () => {
  let state = longProseState()
  state = state.apply(proseRevealTransaction(state, 'a1', select).transaction)
  const first = revealedKey.getState(state).className
  state = state.apply(proseRevealTransaction(state, 'a1', select).transaction)
  assert.notEqual(revealedKey.getState(state).className, first)
  // The decoration carries the class.
  const decorations = revealedFindingPlugin().props.decorations.call(null, state)
  assert.equal(decorations.find().length, 1)
  // Another plugin's transaction keeps the mark; a new selection drops it.
  state = state.apply(state.tr.setMeta(findingsKey, { keep: ['vale'] }))
  assert.notEqual(revealedKey.getState(state), null)
  state = state.apply(state.tr.setSelection(TextSelection.create(state.doc, 1)))
  assert.equal(revealedKey.getState(state), null)
  state = state.apply(proseRevealTransaction(state, 'a3', select).transaction)
  state = state.apply(state.tr.insertText('x', 1))
  assert.equal(revealedKey.getState(state), null)
})

test('the source editor selects and marks a finding by its id, and drops the mark when the selection changes', () => {
  const lines = ['@startuml', ...Array.from({ length: 300 }, (_, index) => `A -> B : message ${index}`), 'A -> B : alpha', '@enduml']
  let state = EditorState.create({ doc: lines.join('\n'), extensions: [sourceFindingsField, revealedFindingField] })
  const ranges = textRanges(state.doc.toString(), [{ line: 302, column: 10, message: 'far', id: 'far' }])
  state = state.update({ effects: setSourceFindings.of({ checker: 'probe', name: 'Probe', ranges }) }).state
  const revealed = sourceRevealSpec(state, 'far')
  state = state.update(revealed.spec).state
  assert.equal(state.sliceDoc(state.selection.main.from, state.selection.main.to), 'alpha')
  assert.equal(state.doc.lineAt(state.selection.main.from).number, 302)
  assert.deepEqual(state.field(revealedFindingField).from, state.selection.main.from)
  assert.equal(sourceRevealSpec(state, 'gone'), null)
  state = state.update({ selection: { anchor: 0 } }).state
  assert.equal(state.field(revealedFindingField), null)
  // A finding object works as well as its id, as Next Finding passes it.
  state = state.update(sourceRevealSpec(state, sourceFindings(state)[0]).spec).state
  assert.notEqual(state.field(revealedFindingField), null)
  state = state.update({ changes: { from: 0, insert: ' ' } }).state
  assert.equal(state.field(revealedFindingField), null)
})
