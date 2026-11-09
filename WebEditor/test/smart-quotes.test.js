import assert from 'node:assert/strict'
import test from 'node:test'
import { EditorState, TextSelection } from '@milkdown/kit/prose/state'
import { history, undo } from '@milkdown/kit/prose/history'
import { quotesTransaction, smartQuotes, straightQuotes } from '../src/smart-quotes.js'
import { commandChangeName } from '../src/undo-history.js'
import { milkdown } from './milkdown-headless.js'

const { parse, serialize } = await milkdown()

// The text with the changes of a conversion.
function applied(text, convert, editable) {
  const characters = text.split('')
  for (const [index, character] of convert(text, editable)) characters[index] = character
  return characters.join('')
}

const smart = (text, editable) => applied(text, smartQuotes, editable)
const straight = (text, editable) => applied(text, straightQuotes, editable)

// What pandoc 3 makes of these with its `smart` extension.
test('pairs quotes as pandoc does', () => {
  const cases = {
    '"a \'b\' c"': '“a ‘b’ c”',
    '"It\'s \'quoted\'" he said.': '“It’s ‘quoted’” he said.',
    '\'Hello,\' he said': '‘Hello,’ he said',
    '"Hello," she said.': '“Hello,” she said.',
    '"a" and "b"': '“a” and “b”',
    '(\'a\') ["b"]': '(‘a’) [“b”]',
    '"a"b': '“a”b',
    'a-"b"': 'a-“b”',
    '—"a"—': '—“a”—',
    'it\'s "a" b': 'it’s “a” b',
    '"a " b"': '“a ” b”',
    '"a \'b" c\'': '“a ‘b” c’',
    '\'a \'b\' c\'': '‘a ’b’ c’',
    '"a "b" c"': '“a ”b” c”',
    'x \'a"b"c\'': 'x ‘a”b”c’',
    '\'90s \'til \'80s\'': '‘90s ’til ’80s’',
    'l\'"a"\'': 'l’“a”’',
    '""': '“”',
  }
  for (const [text, expected] of Object.entries(cases)) assert.equal(smart(text), expected, text)
})

test('makes apostrophes and quotes without a pair', () => {
  const cases = {
    'don\'t': 'don’t',
    'rock\'n\'roll': 'rock’n’roll',
    'dogs\' bones': 'dogs’ bones',
    '\'90s and don\'t': '’90s and don’t',
    '\'tis \'twas': '’tis ’twas',
    '\'em go': '’em go',
    'it\'s \'a': 'it’s ’a',
    '\'a\'b': '’a’b',
    '5\'10" tall': '5’10” tall',
    '"hello': '“hello',
    'x" y': 'x” y',
    'a"b" c': 'a”b” c',
    '" spaced "': '” spaced ”',
    '5" x "y"': '5” x “y”',
  }
  for (const [text, expected] of Object.entries(cases)) assert.equal(smart(text), expected, text)
})

test('pairs straight quotes with typographic ones', () => {
  assert.equal(smart('“hello" she said'), '“hello” she said')
  assert.equal(smart('"hello” she said'), '“hello” she said')
  assert.equal(smart('‘a\' b'), '‘a’ b')
})

test('changes only editable characters, with the others as context', () => {
  const text = '"one" and "two"'
  // Only the second pair is editable; the first still pairs.
  assert.equal(smart(text, index => index >= 10), '"one" and “two”')
  // The closing quote is outside: the opening one still pairs with it.
  assert.equal(smart(text, index => index < 3), '“one" and "two"')
  assert.equal(straight('“a” ‘b’', index => index < 3), '"a" ‘b’')
})

test('treats code and other inline nodes as neither words nor spaces', () => {
  assert.equal(smart('"￼"'), '“￼”')
  assert.equal(smart('￼\'s'), '￼’s')
})

test('makes typographic quotes straight', () => {
  assert.equal(straight('“a ‘b’ c” don’t „d“ ‚e‘ ‛f‟'), '"a \'b\' c" don\'t "d" \'e\' \'f"')
  assert.equal(straight('«a» —'), '«a» —')
})

test('a round trip gives the straight text back', () => {
  const text = '"It\'s \'quoted\'" he said, \'90s rock\'n\'roll.'
  assert.equal(straight(smart(text)), text)
})

test('does not run out of stack on deeply alternating quotes', () => {
  const text = '\'"'.repeat(5000)
  assert.equal(smart(text).length, text.length)
})

// MARK: Markdown editor

// An editor state of the Markdown, with the selection from `from` to `to`
// in the text of the document, or the cursor at the start.
function editor(markdown, from = null, to = from) {
  const doc = parse(markdown)
  const state = EditorState.create({ doc, plugins: [history()] })
  if (from === null) return state
  const position = (offset) => {
    let found = null
    let seen = 0
    doc.descendants((node, pos) => {
      if (found !== null || !node.isText) return found === null
      if (offset <= seen + node.text.length) found = pos + offset - seen
      seen += node.text.length
      return false
    })
    return found
  }
  return state.apply(state.tr.setSelection(TextSelection.create(doc, position(from), position(to))))
}

const converted = (state, style) => {
  const tr = quotesTransaction(state, style)
  return tr ? state.apply(tr) : null
}

test('converts the prose of a document and leaves code, links and front matter', () => {
  const markdown = [
    '---', 'title: "x"', '---', '',
    '"a *b* c" `"x"` <https://a.b/q\'s> [it\'s](http://e/a\'b) don\'t', '',
    '<div>"h"</div>', '',
    '```mermaid', 'A["a"]', '```', '',
    '    "indented"', '',
    '| "h" |', '| - |', '| it\'s |', '',
    '> \'quote\'', '',
  ].join('\n')
  const state = converted(editor(markdown), 'smart')
  assert.equal(serialize(state.doc), [
    '---', 'title: "x"', '---', '',
    '“a *b* c” `"x"` <https://a.b/q\'s> [it’s](http://e/a\'b) don’t', '',
    '<div>"h"</div>', '',
    '```mermaid', 'A["a"]', '```', '',
    '```', '"indented"', '```', '',
    '| “h”  |', '| ---- |', '| it’s |', '',
    '> ‘quote’', '',
  ].join('\n'))
  const back = converted(state, 'straight')
  assert.equal(serialize(back.doc), serialize(editor(markdown).doc))
})

test('converts only the selection and keeps it', () => {
  // The text is: "one" and "two"
  const state = editor('"one" and "two"\n', 10, 15)
  const next = converted(state, 'smart')
  assert.equal(serialize(next.doc), '"one" and “two”\n')
  assert.deepEqual([next.selection.from, next.selection.to], [state.selection.from, state.selection.to])
})

test('keeps the cursor and is one undo step', () => {
  const state = editor('"one" and \'two\'\n', 3)
  const next = converted(state, 'smart')
  assert.equal(serialize(next.doc), '“one” and ‘two’\n')
  assert.equal(next.selection.head, state.selection.head)
  let undone = null
  undo(next, (tr) => { undone = next.apply(tr) })
  assert.equal(serialize(undone.doc), '"one" and \'two\'\n')
})

test('keeps the marks of a converted quote', () => {
  const state = converted(editor('[\'a\'](http://x) **"b"**\n'), 'smart')
  assert.equal(serialize(state.doc), '[‘a’](http://x) **“b”**\n')
})

test('returns no change when nothing changes', () => {
  assert.equal(quotesTransaction(editor('“a” b\n'), 'smart'), null)
  assert.equal(quotesTransaction(editor('"a" b\n'), 'straight'), null)
})

test('the commands have undo names', () => {
  assert.equal(commandChangeName('smartQuotes'), 'Smart Quotes')
  assert.equal(commandChangeName('straightQuotes'), 'Straight Quotes')
})
