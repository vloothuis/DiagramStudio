import './page-errors.js'
import { Crepe } from '@milkdown/crepe'
import '@milkdown/crepe/theme/common/style.css'
import '@milkdown/crepe/theme/classic.css'
import { SchemaReady, commandsCtx, editorViewCtx, editorViewOptionsCtx, parserCtx, prosePluginsCtx, remarkCtx, serializerCtx } from '@milkdown/kit/core'
import { closeHistory, isHistoryTransaction, redo as proseRedo, redoDepth as proseRedoDepth, undo as proseUndo, undoDepth as proseUndoDepth } from '@milkdown/kit/prose/history'
import { keymap as proseKeymap } from '@milkdown/kit/prose/keymap'
import { NodeSelection, Plugin, TextSelection } from '@milkdown/kit/prose/state'
import { CellSelection } from '@milkdown/kit/prose/tables'
import { $view, replaceAll } from '@milkdown/kit/utils'
import {
  addBlockTypeCommand,
  blockquoteSchema,
  bulletListSchema,
  codeBlockSchema,
  hrSchema,
  inlineCodeAttr,
  inlineCodeKeymap,
  inlineCodeSchema,
  linkSchema,
  listItemSchema,
  orderedListSchema,
  paragraphSchema,
  selectTextNearPosCommand,
  setBlockTypeCommand,
  toggleEmphasisCommand,
  toggleInlineCodeCommand,
  toggleLinkCommand,
  toggleStrongCommand,
  wrapInBlockTypeCommand,
} from '@milkdown/kit/preset/commonmark'
import { toggleStrikethroughCommand } from '@milkdown/kit/preset/gfm'
import { wrapInHeadingCommand } from '@milkdown/kit/preset/commonmark'
import './style.css'
import { Annotation, Compartment, EditorSelection, EditorState, StateEffect, StateField } from '@codemirror/state'
import { EditorView, Decoration, keymap, lineNumbers, highlightActiveLine, highlightSpecialChars, placeholder, drawSelection } from '@codemirror/view'
import { autocompletion } from '@codemirror/autocomplete'
import { defaultKeymap, history, historyKeymap, isolateHistory, redo, redoDepth, undo, undoDepth } from '@codemirror/commands'
import { syntaxHighlighting, HighlightStyle, StreamLanguage } from '@codemirror/language'
import { lintGutter, setDiagnostics } from '@codemirror/lint'
import { SearchQuery as SourceSearchQuery, closeSearchPanel, findNext, findPrevious, getSearchQuery, openSearchPanel, replaceAll as replaceAllInSource, replaceNext as replaceInSource, search, searchKeymap, setSearchQuery } from '@codemirror/search'
import { tags } from '@lezer/highlight'
import { plantUMLCompletions, snippetText, templates } from './plantuml-completions.js'
import { mermaidCompletions, mermaidTemplates, mermaidTokenizer } from './mermaid-language.js'
import { matchHeading, sectionAt } from './outline.js'
import { codeMirrorKillKeymap, createKillRing, proseMirrorKillBindings } from './kill-ring.js'
import { codeMirrorChangeName, commandChangeName, createDiagramChanges, createPendingName, createUndoNames, inputChangeName, keyChangeName, proseMirrorChangeName } from './undo-history.js'
import { createViewStateReporter, holdScrollPosition, normalizeViewState } from './view-state.js'
import { sourceLineRange } from './source-line.js'
import { createFindQuery, createFinder } from './find-bar.js'
import { findInMarkdown, markdownFindStatus, markdownQuery, markdownSearch, replaceAllInMarkdown, replaceInMarkdown, setMarkdownQuery } from './markdown-find.js'
import { diagramCardHint, diagramCardHintID, diagramCardLabel, emptyDiagramLabel, emptyDiagramText, fallbackDiagramLabel } from './accessibility.js'
import { diagramBlockPlugins } from './diagram-blocks.js'
import { applyExpandButtonState, createExpandTracker, expandStrings } from './diagram-expand.js'
import { typingStylePlugin } from './typing-style.js'
import { cellBelow, cellPosAt, inLastCell, insertTable, nextCell, previousCell, tableCommands, tableState } from './table-commands.js'
import { createTableSource } from './table-source.js'
import { createFrontMatterSource, frontMatter, inFrontMatter } from './front-matter.js'
import { tableStrings, watchTableControls } from './table-controls.js'
import { quotesTransaction } from './smart-quotes.js'
import { listState, toggleList } from './list-commands.js'
import { markdownScriptChange, markdownScriptInput, sourceScriptChange, sourceScriptInput } from './script-text.js'
import { ghostInsertText, ghostTextInput, ghostTextKey, ghostTextPlugin, proseContext, proseReplacement, sourceContext, sourceReplacement } from './assistant.js'
import { commentSelection } from './comments.js'
import { suggestedEdits, adjacentFinding, documentRanges, findingsKey, findingsPlugin, keepSourceFindings, proseFindings, proseFixTransaction, proseRevealTransaction, removeSourceFindings, revealedFindingField, revealedFindingPlugin, revealedKey, revealScroll, setSourceFindings, sourceFindings, sourceFindingsField, sourceFixSpec, sourceRevealSpec, textRanges } from './findings.js'

let crepe
let markdown = ''
let sourceEditor
let sourceEditorIndex = 0
let sourceEditorLanguage = 'plantuml'
// Changes with each change of the source editor's text, so findings of
// Scripts > Checkers for an older text are not shown. See findings.js.
let sourceRevision = 0
// The text that ⌃K deleted, for ⌃Y. Each editor page has its own.
const killRing = createKillRing()
// The names of the editor's undo and redo steps, for the Edit menu.
const undoNames = createUndoNames()
// The tables and the front matter of the file keep their text until they
// are edited. See table-source.js and front-matter.js.
const normalizeMarkdown = text => crepe.editor.action(ctx => ctx.get(serializerCtx)(ctx.get(parserCtx)(text)))
const tableSource = createTableSource(normalizeMarkdown)
const frontMatterSource = createFrontMatterSource(normalizeMarkdown)
// Milkdown's Markdown with the file's text of untouched tables and front matter.
const restoreSource = text => frontMatterSource.restore(tableSource.restore(text))
// Remembers the tables and the front matter of a document's text.
function rememberSource(text, remark) {
  tableSource.remember(text, remark)
  frontMatterSource.remember(text)
}
// Tab, Shift-Tab and Return in a table; see table-commands.js. The row that
// Tab adds in the last cell is an undo step of its own.
const tableKeys = {
  Tab: (state, dispatch, view) => {
    if (!inLastCell(state)) return nextCell(state, dispatch)
    nameNextChange(view, 'Insert Row')
    return nextCell(view.state, view.dispatch)
  },
  'Shift-Tab': previousCell,
  Enter: cellBelow,
}
// The lint extension underlines the failing line, marks it in the gutter and
// shows the message on hover. This field tints the whole line. Both move with
// the edits made after the render failed.
const setDiagnosticLine = StateEffect.define()
const diagnosticLineField = StateField.define({
  create: () => Decoration.none,
  update(decorations, transaction) {
    decorations = decorations.map(transaction.changes)
    for (const effect of transaction.effects) if (effect.is(setDiagnosticLine)) {
      decorations = effect.value === null
        ? Decoration.none
        : Decoration.set([Decoration.line({ class: 'cm-diagnostic-line' }).range(effect.value)])
    }
    return decorations
  },
  provide: field => EditorView.decorations.from(field),
})

// Marks a render error at a line, or clears the mark when there is none.
function showRenderDiagnostic(view, diagnostic) {
  const { doc } = view.state
  const line = diagnostic && diagnostic.line > 0 && diagnostic.line <= doc.lines ? doc.line(diagnostic.line) : null
  const source = sourceEditorLanguage === 'mermaid' ? 'Mermaid' : 'PlantUML'
  const diagnostics = line ? [{ from: line.from, to: line.to, severity: 'error', source, message: diagnostic.message }] : []
  const spec = setDiagnostics(view.state, diagnostics)
  view.dispatch({ effects: [spec.effects, setDiagnosticLine.of(line ? line.from : null)].flat() })
}

// Token colours come from style.css, so they follow the light or dark appearance.
const plantUMLHighlightStyle = HighlightStyle.define([
  { tag: tags.keyword, class: 'cm-keyword' },
  { tag: tags.string, class: 'cm-string' },
  { tag: tags.comment, class: 'cm-comment' },
  { tag: tags.number, class: 'cm-number' },
  { tag: tags.operator, class: 'cm-operator' },
  { tag: tags.variableName, class: 'cm-variableName' },
])

function plantUMLHighlighting() {
  const keywords = /^(?:@startuml|@enduml|title|caption|header|footer|hide|show|skinparam|left|right|up|down|top|bottom|of|as|note|end|participant|actor|boundary|control|entity|database|collections|queue|rectangle|package|folder|frame|node|cloud|component|interface|usecase|class|abstract|enum|annotation|object|state|artifact|card|circle|diamond|hexagon|storage|agent|file|person|together|namespace|autonumber|activate|deactivate|group|alt|else|opt|loop|par|break|critical|ref|box|newpage|legend|endlegend|start|stop|detach|kill|if|then|elseif|endif|repeat|while|switch|case|fork|forkagain|endfork|partition|split|splitagain|endsplit|as|is|or|and|not|is|contains|starts|ends|matches|true|false|null)(?=\b)/i
  const state = { startState: () => ({}), token(stream) {
    if (stream.eatSpace()) return null
    if (stream.match(/'.*$/)) return 'comment'
    if (stream.match(/"(?:[^"\\]|\\.)*"/)) return 'string'
    if (stream.match(/#[0-9a-f]{3,8}\b/i)) return 'number'
    if (stream.match(/(?:-->|<--|<->|->|<-|\\|\/|\*|o|x|\}|\{|\)|\()/)) return 'operator'
    if (stream.match(keywords)) return 'keyword'
    if (stream.match(/[A-Za-z_][\w.]*/)) return 'variableName'
    stream.next()
    return null
  } }
  return [StreamLanguage.define(state), syntaxHighlighting(plantUMLHighlightStyle)]
}

// The highlighting and completions of a diagram language.
function languageSupport(language) {
  if (language === 'mermaid') {
    return [
      StreamLanguage.define(mermaidTokenizer), syntaxHighlighting(plantUMLHighlightStyle),
      autocompletion({ override: [mermaidCompletions] }),
      placeholder('Press Ctrl-Space for diagram templates'),
    ]
  }
  return [
    plantUMLHighlighting(),
    autocompletion({ override: [plantUMLCompletions], activateOnCompletion: completion => completion.reopen === true }),
    placeholder('Press Ctrl-Space for diagram templates'),
  ]
}

const darkAppearance = window.matchMedia('(prefers-color-scheme: dark)')
const appearance = new Compartment()
// The source editor is read-only while a script runs on it, and while the
// app asks for it, as for the diagram inspector while a script runs on the
// Markdown document. See beginScript.
const sourceReadOnly = new Compartment()
let sourceLockedByApp = false
let sourceScriptRun = null
const sourceIsReadOnly = () => sourceLockedByApp || sourceScriptRun !== null
function applySourceReadOnly() {
  sourceEditor?.dispatch({ effects: sourceReadOnly.reconfigure(EditorState.readOnly.of(sourceIsReadOnly())) })
}
darkAppearance.addEventListener('change', () => {
  sourceEditor?.dispatch({ effects: appearance.reconfigure(EditorView.darkTheme.of(darkAppearance.matches)) })
})

// CodeMirror keeps the undo history. The app marks the document as edited
// from the change reports and sends the Edit menu's Undo and Redo here.
// Each report says whether the change was an undo or redo.
function sourceEditorState(source, selection) {
  return EditorState.create({
    doc: source,
    selection,
    extensions: [
      // Files with Windows line endings keep them.
      source.includes('\r\n') ? EditorState.lineSeparator.of('\r\n') : [],
      // The default keymap has the other Emacs-style keys of Cocoa text, such
      // as ⌃A, ⌃E, ⌃T and ⌃O. CodeMirror turns off spelling checks and
      // automatic substitutions such as smart quotes in its text.
      // Edit > Find shows the shared find bar as CodeMirror's search panel.
      // The menu has the Find keys, so the page leaves them to it.
      lineNumbers(), history(), sourceSearch, sourceNamedChanges, sourceReadOnly.of(EditorState.readOnly.of(sourceIsReadOnly())), keymap.of([...codeMirrorKillKeymap(killRing), ...sourceSearchKeymap, ...defaultKeymap, ...historyKeymap]),
      highlightSpecialChars(), highlightActiveLine(), diagnosticLineField, lintGutter(), sourceFindingsField, revealedFindingField,
      // The standard completion keys: Ctrl-Space opens the list, Return
      // accepts, Escape closes, and Tab moves between snippet fields. Snippet
      // fields with the same name are edited together with multiple cursors.
      EditorState.allowMultipleSelections.of(true), drawSelection(),
      languageSupport(sourceEditorLanguage),
      EditorView.lineWrapping,
      // VoiceOver reads the editor as a text area with this name.
      appearance.of(EditorView.darkTheme.of(darkAppearance.matches)),
      EditorView.updateListener.of(update => {
        if (update.selectionSet) reportSourceViewState()
        if (!update.docChanged) return
        sourceRevision += 1
        const isUserEvent = event => update.transactions.some(transaction => transaction.isUserEvent(event))
        const kind = isUserEvent('undo') ? 'undo' : isUserEvent('redo') ? 'redo' : 'edit'
        const change = update.transactions.find(transaction => transaction.docChanged)
        undoNames.record(kind, change.annotation(sourceChangeName) ?? codeMirrorChangeName(change), { undoDepth: undoDepth(update.state), redoDepth: redoDepth(update.state), previousUndoDepth: undoDepth(update.startState) })
        notify('diagramSourceChanged', { index: sourceEditorIndex, source: update.state.sliceDoc(), isUndoOrRedo: kind !== 'edit' })
        reportUndoState(undoNames.state(undoDepth(update.state), redoDepth(update.state)))
      }),
      EditorView.theme({ '&': { height: '100%', fontSize: '13px' }, '.cm-scroller': { overflow: 'auto', fontFamily: 'ui-monospace, SFMono-Regular, Menlo, monospace' } }),
      // The selection has the system's highlight colour, and is grey while
      // the editor does not have the focus; the app sets the colour. See
      // SystemColors.swift.
      EditorView.theme({
        '.cm-selectionBackground, &.cm-focused > .cm-scroller > .cm-selectionLayer .cm-selectionBackground': { background: 'var(--system-selection, Highlight)' },
      }),
    ],
  })
}

// Where the source editor is scrolled to and what it selects.
function sourceViewState() {
  if (!sourceEditor) return null
  const { anchor, head } = sourceEditor.state.selection.main
  return { scrollTop: Math.round(sourceEditor.scrollDOM.scrollTop), anchor, head }
}

// Tells the app the source editor's view state.
const reportSourceViewState = createViewStateReporter(sourceViewState, json => notify('viewState', json))

// Edit > Find in the source editor, with CodeMirror's search.
const sourceQuery = query => new SourceSearchQuery({ ...query, literal: true })
let sourceFindQuery = sourceQuery(createFindQuery())
let sourceFindBar = null
const sourceFinder = createFinder({
  showBar(dom) {
    sourceFindBar = dom
    openSearchPanel(sourceEditor)
  },
  hideBar() { closeSearchPanel(sourceEditor) },
  setQuery(query) {
    sourceFindQuery = sourceQuery(query)
    sourceEditor.dispatch({ effects: setSearchQuery.of(sourceFindQuery) })
  },
  find(direction, from) {
    // Text from the app replaces the editor state, and with it the query.
    if (!getSearchQuery(sourceEditor.state).eq(sourceFindQuery)) sourceEditor.dispatch({ effects: setSearchQuery.of(sourceFindQuery) })
    if (from !== 'start') return (direction > 0 ? findNext : findPrevious)(sourceEditor)
    const { state } = sourceEditor
    let match = sourceFindQuery.getCursor(state, state.selection.main.from).next()
    if (match.done) match = sourceFindQuery.getCursor(state).next()
    if (match.done) return false
    const { from: start, to: end } = match.value
    sourceEditor.dispatch({ selection: EditorSelection.single(start, end), effects: EditorView.scrollIntoView(start, { y: 'center' }), userEvent: 'select.search' })
    return true
  },
  replace() { replaceInSource(sourceEditor) },
  replaceAll() { replaceAllInSource(sourceEditor) },
  status() {
    const { state } = sourceEditor
    const { from, to } = state.selection.main
    let count = 0
    let current = 0
    if (!sourceFindQuery.valid) return { count, current }
    for (const match of { [Symbol.iterator]: () => sourceFindQuery.getCursor(state) }) {
      count += 1
      if (match.from === from && match.to === to) current = count
      if (count >= 10000) break
    }
    return { count, current }
  },
  selectedText() {
    const { from, to } = sourceEditor.state.selection.main
    return sourceEditor.state.sliceDoc(from, to)
  },
  revealSelection() { sourceEditor.dispatch({ effects: EditorView.scrollIntoView(sourceEditor.state.selection.main, { y: 'center' }) }) },
  focus() { sourceEditor.focus() },
}, { onSearchString: search => notify('findString', search) })

// CodeMirror's search with the find bar as its panel. Each replace is its
// own undo step.
const sourceSearch = [
  search({
    top: true,
    literal: true,
    createPanel: () => ({
      dom: sourceFindBar,
      top: true,
      update(update) { if (update.docChanged || update.selectionSet) sourceFinder.update() },
      // Text from the app replaces the state and closes the panel.
      destroy() { sourceFinder.detach() },
    }),
  }),
  EditorState.transactionExtender.of(transaction => transaction.isUserEvent('input.replace') ? { annotations: isolateHistory.of('full') } : null),
]

// Edit > Delete in the source editor. WebKit deletes the selection with a
// `deleteContent` input event, which CodeMirror reads as an ordinary
// deletion. The change gets the name Delete. It is its own undo step, as
// Paste and Cut are, so typing just before or after it is not undone with it.
const sourceDeleteName = createPendingName()
const sourceChangeName = Annotation.define()
const sourceNamedChanges = [
  EditorView.domEventHandlers({
    beforeinput(event) { if (inputChangeName(event.inputType) === 'Delete') sourceDeleteName.set('Delete') },
  }),
  EditorState.transactionExtender.of((transaction) => {
    if (!transaction.docChanged || transaction.isUserEvent('undo') || transaction.isUserEvent('redo')) return null
    const name = sourceDeleteName.take()
    if (name) return { annotations: [isolateHistory.of('full'), sourceChangeName.of(name)] }
    return transaction.isUserEvent('input.paste') || transaction.isUserEvent('delete.cut') ? { annotations: isolateHistory.of('full') } : null
  }),
]
// The Edit menu has ⌘F, ⌘G and ⇧⌘G, and the find bar handles Escape.
const sourceSearchKeymap = [
  ...searchKeymap.filter(binding => !['Mod-f', 'Mod-g', 'F3', 'Escape'].includes(binding.key)),
  { key: 'Mod-e', run: () => useSelectionForFind(sourceFinder) },
]

// Edit > Use Selection for Find (⌘E). The page handles the key itself, so
// it works however the key reaches the web view, and shares the selection
// on the find pasteboard through the app.
function useSelectionForFind(finder) {
  const search = finder?.perform('useSelection')
  if (search) notify('findString', search)
  return true
}

function initializeSourceEditor() {
  // VoiceOver names the web view after the page's title.
  document.title = 'Source Editor'
  window.diagramStudio = {
    ready: true,
    // Text from the app, such as a file that was opened, reverted or changed
    // by another app, replaces the editor state without reporting a change,
    // and starts a new undo history. The language comes with the text. A
    // diagnostic, or null to clear it, marks the line of a render error in
    // the current text. The first text may come with the view state that
    // the window had before the app quit.
    setSourceEditor(payload) {
      const switched = payload.index !== sourceEditorIndex
      sourceEditorIndex = payload.index
      if (payload.language) sourceEditorLanguage = payload.language
      if (!sourceEditor) {
        const host = document.createElement('div')
        host.className = 'plantuml-source-editor cm-source-editor'
        document.body.replaceChildren(host)
        sourceEditor = new EditorView({ parent: host, state: sourceEditorState(payload.source ?? '') })
        sourceEditor.scrollDOM.addEventListener('scroll', reportSourceViewState, { passive: true })
        // VoiceOver reads the editor as a text area with this name.
        sourceEditor.contentDOM.setAttribute('aria-label', 'Diagram source')
        sourceEditor.focus()
        const restored = normalizeViewState(payload.viewState, sourceEditor.state.doc.length)
        if (restored) {
          sourceEditor.dispatch({ selection: EditorSelection.single(restored.anchor, restored.head) })
          holdScrollPosition(sourceEditor.scrollDOM, restored.scrollTop)
        }
      } else if (typeof payload.source === 'string') {
        // The snapshot keeps the top line in place. A new state starts with
        // estimated line heights, so a scroll offset alone would move it.
        const scroll = sourceEditor.scrollSnapshot()
        const head = Math.min(sourceEditor.state.selection.main.head, payload.source.length)
        sourceEditor.setState(sourceEditorState(payload.source, switched ? undefined : EditorSelection.cursor(head)))
        if (switched) sourceEditor.focus()
        else sourceEditor.dispatch({ effects: scroll })
      }
      if (typeof payload.source === 'string') {
        sourceRevision += 1
        undoNames.reset()
        reportUndoState(undoNames.state(0, 0))
      }
      if ('diagnostic' in payload) showRenderDiagnostic(sourceEditor, payload.diagnostic)
    },
    viewState: sourceViewState,
    // Selects a line, counted from 1, and scrolls it to the middle, as after
    // a click on a diagram element. With `focus` the editor takes the focus.
    revealLine(number, focus = false) {
      if (!sourceEditor) return false
      const range = sourceLineRange(sourceEditor.state.doc, number)
      if (!range) return false
      sourceEditor.dispatch({ selection: EditorSelection.single(range.from, range.to), effects: EditorView.scrollIntoView(range.from, { y: 'center' }), userEvent: 'select.reveal' })
      if (focus) sourceEditor.focus()
      return true
    },
    // The assistant: the line around the selection, with its offsets.
    // See assistant.js and AssistantSession.swift.
    assistantSelection() {
      if (!sourceEditor) return null
      const { from, to, empty } = sourceEditor.state.selection.main
      return { context: sourceContext(sourceEditor.state, from, to), isEmpty: empty, markdown: '' }
    },
    assistantReplace(expected, replacement, name) {
      if (!sourceEditor || sourceIsReadOnly()) return false
      const { from, to } = sourceEditor.state.selection.main
      const spec = sourceReplacement(sourceEditor.state, from, to, expected, replacement)
      if (!spec) return false
      sourceEditor.dispatch({ ...spec, annotations: [isolateHistory.of('full'), sourceChangeName.of(name)], userEvent: 'input.assistant' })
      sourceEditor.focus()
      return true
    },
    findingContext(id) {
      if (!sourceEditor) return null
      const finding = sourceFindings(sourceEditor.state).find(item => item.id === id)
      return finding ? sourceContext(sourceEditor.state, finding.from, finding.to) : null
    },
    replaceAtFinding(id, expected, replacement, name) {
      if (!sourceEditor || sourceIsReadOnly()) return false
      const finding = sourceFindings(sourceEditor.state).find(item => item.id === id)
      const spec = finding && sourceReplacement(sourceEditor.state, finding.from, finding.to, expected, replacement)
      if (!spec) return false
      sourceEditor.dispatch({ ...spec, annotations: [isolateHistory.of('full'), sourceChangeName.of(name)], userEvent: 'input.assistant' })
      return true
    },
    // Suggest Fix: replaces the whole text when it is still `expected`, as
    // one undo step called `name`. Returns `changed`, `unchanged` or
    // `documentChanged`.
    replaceText(expected, text, name) {
      if (!sourceEditor || sourceIsReadOnly()) return 'documentChanged'
      const current = sourceEditor.state.sliceDoc()
      if (current !== expected) return 'documentChanged'
      if (current === text) return 'unchanged'
      sourceEditor.dispatch({ changes: { from: 0, to: sourceEditor.state.doc.length, insert: text }, annotations: [isolateHistory.of('full'), sourceChangeName.of(name)], userEvent: 'input.assistant', scrollIntoView: true })
      return 'changed'
    },
    undo() { if (sourceEditor) undo(sourceEditor) },
    redo() { if (sourceEditor) redo(sourceEditor) },
    // A script from the Scripts menu reads the selection, or the whole
    // text, and the editor stays read-only until the app ends the script
    // with its output, or with null for no change. The output is one undo
    // step with the script's name. See script-text.js.
    beginScript() {
      if (!sourceEditor) return null
      const input = sourceScriptInput(sourceEditor.state)
      sourceScriptRun = { input, text: sourceEditor.state.sliceDoc() }
      applySourceReadOnly()
      return { text: input.text, isSelection: input.isSelection, firstLine: input.firstLine, lastLine: input.lastLine }
    },
    // Returns `changed`, `unchanged`, or `documentChanged` when the text
    // changed while the script ran, which the app can do when the file
    // changes on disk.
    endScript(output, name) {
      const run = sourceScriptRun
      sourceScriptRun = null
      applySourceReadOnly()
      if (!run || !sourceEditor || typeof output !== 'string') return 'unchanged'
      if (sourceEditor.state.sliceDoc() !== run.text) return 'documentChanged'
      const spec = sourceScriptChange(sourceEditor.state, run.input, output)
      if (!spec) return 'unchanged'
      sourceEditor.dispatch({ ...spec, annotations: [isolateHistory.of('full'), sourceChangeName.of(name)], userEvent: 'input.script' })
      return 'changed'
    },
    setReadOnly(readOnly) {
      sourceLockedByApp = Boolean(readOnly)
      applySourceReadOnly()
    },
    // Scripts > Checkers: the text that the checkers read, and the
    // findings they give for it. See findings.js and CheckerSession.swift.
    checkText() {
      return sourceEditor ? { text: sourceEditor.state.sliceDoc(), revision: sourceRevision } : null
    },
    // Edit > Add Comment: the selection as a range of the text that
    // checkText returns. See comments.js.
    commentSelection() {
      if (!sourceEditor) return null
      const { from, to, empty } = sourceEditor.state.selection.main
      const text = sourceEditor.state.sliceDoc()
      if (empty || !text.slice(from, to).trim()) return { text, revision: sourceRevision, refused: true }
      return { text, revision: sourceRevision, from, to }
    },
    // Shows a checker's findings, unless the text changed since the
    // checker read it. Returns { status: 'applied' or 'stale', count }.
    setFindings(payload) {
      if (!sourceEditor || payload.revision !== sourceRevision) return { status: 'stale', count: 0 }
      if (payload.strings) Object.assign(suggestedEdits.strings, payload.strings)
      // CodeMirror counts a Windows line ending as one character.
      const ranges = textRanges(sourceEditor.state.doc.toString(), payload.findings)
      sourceEditor.dispatch({ effects: setSourceFindings.of({ checker: payload.checker, name: payload.name, ranges }) })
      return { status: 'applied', count: ranges.length }
    },
    // Removes the findings of the checkers that are not in `checkers`.
    keepFindings(checkers) {
      sourceEditor?.dispatch({ effects: keepSourceFindings.of(checkers ?? []) })
      return true
    },
    // Scripts > Next Finding and Previous Finding.
    revealFinding(direction) {
      if (!sourceEditor) return null
      const finding = adjacentFinding(sourceFindings(sourceEditor.state), sourceEditor.state.selection.main, direction)
      return finding ? revealSourceFinding(finding, true) : null
    },
    // The findings with their text and the line around them, for the
    // findings panel and the debug server.
    findings() {
      if (!sourceEditor) return []
      const { state } = sourceEditor
      return sourceFindings(state).map(finding => {
        const line = state.doc.lineAt(finding.from)
        return { ...finding, line: line.number, column: finding.from - line.from + 1, text: state.sliceDoc(finding.from, finding.to), context: line.text.slice(0, 300) }
      })
    },
    // The findings panel: selects a finding by its id. With `focus` the
    // editor gets the keyboard focus.
    // Returns what the app announces, or null when the editor does not show
    // the finding.
    revealFindingID(id, focus = false) {
      return sourceEditor ? revealSourceFinding(id, focus) : null
    },
    // Fix and Fix All: replaces the text of findings as one undo step
    // called `name`. Returns the number of findings that were fixed.
    fixFindings(edits, name) {
      if (!sourceEditor || sourceIsReadOnly()) return 0
      const spec = sourceFixSpec(sourceEditor.state, edits)
      if (!spec) return 0
      sourceEditor.dispatch({ ...spec, annotations: [isolateHistory.of('full'), sourceChangeName.of(name)], userEvent: 'input.fix', scrollIntoView: true })
      return spec.effects.value.length
    },
    // Ignore Once and Ignore in This Document: the findings go.
    removeFindings(ids) {
      sourceEditor?.dispatch({ effects: removeSourceFindings.of(ids ?? []) })
      return true
    },
    // Runs a command of Edit > Find. See createFinder.
    find(action, sharedSearch = null) {
      return sourceEditor ? sourceFinder.perform(action, sharedSearch) : null
    },
  }
  window.diagramStudioPageReady = true
  notify('milkdownReady', true)
}

function notify(name, value) {
  window.webkit?.messageHandlers?.[name]?.postMessage(value)
}

// Accept and Reject of a suggested edit in the text go to the app, which
// changes the text and the review. See findings.js.
suggestedEdits.choose = (id, action) => notify('reviewSuggestion', { id, action })

// Tells the app whether Edit > Undo and Redo are available and what they
// are called, when that changed.
let reportedUndoState
function reportUndoState(state) {
  const json = JSON.stringify(state)
  if (json === reportedUndoState) return
  reportedUndoState = json
  notify('undoState', state)
}

// Whether a change since the last report to the app was an undo or redo.
let changedByHistory = false
// The script that runs on the Markdown editor, which stays read-only
// meanwhile, and whether the app replaces the text, as it does when the file
// changed on disk; see beginScript.
let markdownScriptRun = null
// Ghost text of the assistant: Off, Hint (shown only) or Tab (Tab accepts
// it), whether a pause at the end of a paragraph asks for it, and the
// request that waits for an answer. See assistant.js.
let ghostTextMode = 'off'
let ghostTextPauses = false
let ghostTextRequest = null
let ghostTextRequestID = 0

// Starts a request for ghost text at the cursor, or returns null where
// there is none to give, as in a code block.
function beginGhostText(view) {
  if (ghostTextMode === 'off' || markdownScriptRun) return null
  const input = ghostTextInput(view.state)
  if (!input || !input.before.trim()) return null
  ghostTextRequestID += 1
  ghostTextRequest = { id: ghostTextRequestID, doc: view.state.doc, head: view.state.selection.head }
  return { id: ghostTextRequestID, ...input }
}

const ghostText = () => ghostTextPlugin({
  mode: () => ghostTextMode,
  pauses: () => ghostTextPauses,
  onPause: (view) => {
    const request = beginGhostText(view)
    if (request) notify('ghostTextRequest', request)
  },
  accept: (view, value) => {
    pendingChangeName.set('Accept Suggestion')
    const text = ghostInsertText(view.state, value.text)
    view.dispatch(closeHistory(view.state.tr.insertText(text, value.position).setMeta(ghostTextKey, null)).scrollIntoView())
  },
})
// The Markdown that the checkers of Scripts > Checkers read last, with the
// revision of the document it came from, and whether the app has given the
// editor its text yet. See findings.js.
let checkedMarkdown = null
let hasMarkdownFromApp = false
// The Markdown of each top-level block, which stays the same while the
// block does.
const blockMarkdown = new WeakMap()
let replacingFromApp = false

// Keeps the Markdown editor from changing while a script runs: no typing,
// commands, undo or diagram edits. Text from the app still comes in.
function scriptLockPlugin() {
  return new Plugin({
    props: { editable: () => markdownScriptRun === null },
    filterTransaction: transaction => markdownScriptRun === null || !transaction.docChanged || replacingFromApp,
  })
}
// Set while a key with ⌘ or ⌃ is handled, so its change is not named Typing.
let commandKeyDown = false
// Prepares the changes that the diagram inspector makes.
const diagramChange = createDiagramChanges()

// The name that the next change of the Markdown editor gets, such as Paste.
const pendingChangeName = createPendingName()

// Gives the next change a name and its own undo step: the step before it
// ends now, and markdownUndoPlugin ends the named step after the change.
function nameNextChange(view, name) {
  pendingChangeName.set(name)
  view.dispatch(closeHistory(view.state.tr))
}

// Names the Markdown editor's undo steps and reports them to the app. It
// comes before the key maps, so it sees a key before they handle it. Paste,
// Cut, Edit > Delete and the formatting commands are steps of their own, as
// in TextEdit, so a paste right after typing is not undone with the typing.
function markdownUndoPlugin() {
  return new Plugin({
    props: {
      handleKeyDown(view, event) {
        commandKeyDown = event.metaKey || event.ctrlKey
        queueMicrotask(() => { commandKeyDown = false })
        const name = keyChangeName(event)
        if (name) nameNextChange(view, name)
        return false
      },
      handleDOMEvents: {
        paste(view) { nameNextChange(view, 'Paste'); return false },
        cut(view) { nameNextChange(view, 'Cut'); return false },
        beforeinput(view, event) {
          const name = inputChangeName(event.inputType)
          if (name) nameNextChange(view, name)
          return false
        },
      },
    },
    appendTransaction(transactions, oldState, newState) {
      const change = transactions.find(transaction => transaction.docChanged)
      if (!change) return
      const undoDepth = proseUndoDepth(newState)
      const redoDepth = proseRedoDepth(newState)
      const isHistory = transactions.some(isHistoryTransaction)
      const kind = !isHistory ? 'edit' : undoDepth < proseUndoDepth(oldState) ? 'undo' : 'redo'
      changedByHistory ||= isHistory
      const name = proseMirrorChangeName(change, !commandKeyDown, isHistory ? '' : pendingChangeName.take())
      undoNames.record(kind, name, { undoDepth, redoDepth, previousUndoDepth: proseUndoDepth(oldState) })
      reportUndoState(undoNames.state(undoDepth, redoDepth))
      // Typing after a named change starts a new step. The changes of one
      // visit to a diagram stay one step.
      if (!isHistory && name && name !== 'Typing' && name !== 'Diagram Change') return closeHistory(newState.tr)
    },
  })
}

// Changes when the app asks to reload the diagrams, so their image URLs change
// and WebKit requests them again instead of using its image cache.
let diagramRevision = 0

function diagramImageURL(source, renderer = 'plantuml') {
  const bytes = new TextEncoder().encode(source)
  let binary = ''
  for (const byte of bytes) binary += String.fromCharCode(byte)
  const token = btoa(binary).replace(/\+/g, '-').replace(/\//g, '_').replace(/=+$/, '')
  const url = `diagramstudio://render/${renderer}/${token}`
  return diagramRevision ? `${url}?revision=${diagramRevision}` : url
}

function reloadImages(images) {
  for (const image of images) {
    if (image.src.startsWith('diagramstudio:')) image.src = `${image.src.replace(/\?.*$/, '')}?revision=${diagramRevision}`
  }
}

const browserPlaceholder = 'data:image/svg+xml,' + encodeURIComponent(
  '<svg xmlns="http://www.w3.org/2000/svg" width="560" height="88"><text x="0" y="38" font-family="sans-serif" font-size="15" fill="#555">Diagrams render in the Diagram Studio app</text><text x="0" y="63" font-family="sans-serif" font-size="12" fill="#777">The browser preview is for editing and layout checks.</text></svg>',
)

const isDiagramStudioApp = window.location.protocol === 'file:'

// Code blocks in these languages render as diagrams; the language names the
// renderer. The app's Markdown parser counts the same blocks.
const diagramLanguages = ['plantuml', 'mermaid']

function diagramLanguage(node) {
  const language = String(node.attrs.language || '').toLowerCase()
  return diagramLanguages.includes(language) ? language : null
}

// Whether a node is a diagram block, which shows as a card.
const isDiagramBlock = node => node.type.name === 'code_block' && diagramLanguage(node) !== null

// Numbers the cards, for the ids of their error messages.
let nextCardID = 0

// Names a card and its image after the diagram's description. A card that
// failed to render is described by its error message too.
function describeCard(card, description, failed) {
  card.setAttribute('aria-label', diagramCardLabel(description, failed))
  card.querySelector('img').alt = failed ? `${description.label}, could not be rendered` : description.text
  const error = card.querySelector('.plantuml-error')
  card.setAttribute('aria-describedby', failed ? `${error.id} ${diagramCardHintID}` : diagramCardHintID)
}

// The descriptions that the app reported, by image URL. WebKit may show a
// card's image from its cache without asking the app again, as when the
// editor rebuilds the card, so a new card looks its description up here.
const renderedDiagrams = new Map()

function rememberDiagram(url, description, failed) {
  if (!description) return
  renderedDiagrams.delete(url)
  renderedDiagrams.set(url, { description, failed })
  // Keeps the most recent few hundred, as an edit adds one per change.
  if (renderedDiagrams.size > 500) renderedDiagrams.delete(renderedDiagrams.keys().next().value)
}

// Names a card after the description of the diagram at the URL, or after
// its language until the app has described it.
function describeKnownCard(card, url, language) {
  const known = renderedDiagrams.get(url)
  const fallback = fallbackDiagramLabel(language)
  describeCard(card, known?.description ?? { label: fallback, text: fallback }, known?.failed ?? false)
}

// The card whose image has the URL, once the editor shows it. Calls back
// with nothing after three seconds.
function withCard(url, action, attempt = 0) {
  const cards = [...document.querySelectorAll('.plantuml-card')]
  const card = cards.find(item => item.querySelector('img')?.src === url)
  if (card) action(card, cards.indexOf(card))
  else if (attempt < 60) setTimeout(() => withCard(url, action, attempt + 1), 50)
}

// A render that failed because the engine failed or ran out of time is
// tried again a little later, at most twice for each source. The new URL
// keeps WebKit from showing the error image from its cache.
const diagramRetryDelay = 1000
const diagramRetries = new Map()

function retryDiagram(url) {
  const base = url.replace(/\?.*$/, '')
  const attempt = (diagramRetries.get(base) ?? 0) + 1
  if (attempt > 2) return
  diagramRetries.set(base, attempt)
  setTimeout(() => {
    for (const image of document.querySelectorAll('.plantuml-card img')) {
      if (image.src === url) image.src = `${base}?revision=${diagramRevision}&retry=${attempt}`
    }
  }, diagramRetryDelay)
}

// How long a diagram waits after the last change to its source before it
// renders again. Typing in the inspector then renders once per pause.
const diagramRenderDelay = 400

// Set while a card selects itself, so the focus that moves to the editor
// does not end the focus on the diagram.
let selectingCard = false

// The diagram that View > Expand Diagram acts on, and the one that the app
// shows expanded. See diagram-expand.js.
const expandTracker = createExpandTracker(index => notify('diagramExpandTarget', index))
const expandText = () => expandStrings(window.diagramStudioStrings)

// The index of a card among the diagrams, or -1.
const diagramIndex = card => [...document.querySelectorAll('.plantuml-card')].indexOf(card)

function makeCodeBlockView() {
  return (node, view, getPos) => {
    const isDiagram = diagramLanguage(node) !== null
    const dom = document.createElement(isDiagram ? 'div' : 'pre')
    let contentDOM
    let currentNode = node
    // The source that the card shows or loads, the URL that loads before it
    // replaces the shown image, and the timer of the next render.
    let shownSource = null
    let pendingURL = null
    let renderTimer = 0

    const cardIndex = () => diagramIndex(dom)
    // A diagram is a block that holds the card and its Expand Diagram
    // button. The button is not inside the card, which is a button itself.
    const root = isDiagram ? document.createElement('div') : dom
    const clearError = () => {
      dom.querySelector('.plantuml-error').hidden = true
      dom.querySelector('.plantuml-error-indicator').hidden = true
      dom.classList.remove('has-error', 'source-edited')
      delete dom.dataset.diagramError
      delete dom.dataset.diagramErrorLine
    }
    // Shows the current source: a placeholder when it is empty, or else its
    // image. A new image loads first, so the card keeps the last image until
    // the new one is ready and does not flash or change its height.
    const showSource = () => {
      clearTimeout(renderTimer)
      renderTimer = 0
      const source = currentNode.textContent
      const language = diagramLanguage(currentNode)
      if (source === shownSource) return
      shownSource = source
      const image = dom.querySelector('img')
      const placeholder = dom.querySelector('.plantuml-placeholder')
      if (source.trim() === '') {
        pendingURL = null
        image.hidden = true
        image.removeAttribute('src')
        placeholder.textContent = emptyDiagramText(language)
        placeholder.hidden = false
        clearError()
        dom.setAttribute('aria-label', emptyDiagramLabel(language))
        dom.setAttribute('aria-describedby', diagramCardHintID)
        root.classList.add('empty')
        return
      }
      const url = isDiagramStudioApp ? diagramImageURL(source, language) : browserPlaceholder
      const swap = () => {
        pendingURL = null
        placeholder.hidden = true
        image.hidden = false
        image.src = url
        root.classList.remove('empty')
        clearError()
        describeKnownCard(dom, url, language)
      }
      if (!image.getAttribute('src') || !isDiagramStudioApp) return swap()
      pendingURL = url
      const loader = new Image()
      loader.onload = loader.onerror = () => { if (pendingURL === url) swap() }
      loader.src = url
    }
    // Selects the card's diagram as a whole, like a selected image, so that
    // Delete, Backspace, Cut and Copy act on it.
    const selectCard = () => {
      const pos = typeof getPos === 'function' ? getPos() : undefined
      if (pos == null || !view.editable) return
      const { selection } = view.state
      if (selection instanceof NodeSelection && selection.from === pos) return
      selectingCard = true
      try {
        view.dispatch(view.state.tr.setSelection(NodeSelection.create(view.state.doc, pos)))
      } finally {
        setTimeout(() => { selectingCard = false })
      }
    }

    if (isDiagram) {
      // VoiceOver reads the card as a button named after the diagram, which
      // the app describes when it renders it. See describeCard.
      const label = fallbackDiagramLabel(diagramLanguage(node))
      dom.className = 'plantuml-card'
      dom.tabIndex = 0
      dom.setAttribute('role', 'button')
      dom.setAttribute('aria-label', label)
      dom.setAttribute('aria-describedby', diagramCardHintID)
      const image = document.createElement('img')
      image.className = 'plantuml-image'
      image.alt = label
      image.loading = 'lazy'
      dom.append(image)
      // An empty diagram, as just after typing its fence, shows this text
      // instead of an image.
      const placeholder = document.createElement('div')
      placeholder.className = 'plantuml-placeholder'
      placeholder.hidden = true
      dom.append(placeholder)
      const errorMessage = document.createElement('div')
      errorMessage.className = 'plantuml-error'
      errorMessage.id = `diagram-error-${nextCardID += 1}`
      errorMessage.hidden = true
      dom.append(errorMessage)
      // The card itself opens the source, so the indicator is for the
      // pointer only and stays out of the focus order and VoiceOver.
      const errorIndicator = document.createElement('button')
      errorIndicator.type = 'button'
      errorIndicator.className = 'plantuml-error-indicator'
      errorIndicator.hidden = true
      errorIndicator.tabIndex = -1
      errorIndicator.setAttribute('aria-hidden', 'true')
      errorIndicator.innerHTML = '<span aria-hidden="true">⚠</span> Diagram failed to render · Open source'
      errorIndicator.addEventListener('click', event => {
        event.stopPropagation()
        selectCard()
        const index = cardIndex()
        if (index >= 0) notify('diagramFocus', index)
      })
      dom.append(errorIndicator)
      const sourceHost = document.createElement('div')
      sourceHost.className = 'plantuml-source-editor'
      sourceHost.hidden = true
      dom.append(sourceHost)
      root.className = 'diagram-block'
      // The destination badge (setDestination) reads the language.
      root.dataset.language = diagramLanguage(node)
      root.append(dom)
      const expandButton = document.createElement('button')
      expandButton.type = 'button'
      expandButton.className = 'diagram-expand-button'
      applyExpandButtonState(expandButton, false, expandText())
      root.append(expandButton)
      // The button sits in the top-right corner of the image, which is
      // narrower than the card for most diagrams.
      const placeButton = () => {
        const shown = image.hidden ? placeholder : image
        const box = shown.getBoundingClientRect()
        const frame = root.getBoundingClientRect()
        if (!box.width) return
        expandButton.style.top = `${Math.max(0, box.top - frame.top) + 8}px`
        expandButton.style.left = `${box.right - frame.left - 8}px`
      }
      new ResizeObserver(placeButton).observe(image)
      image.addEventListener('load', placeButton)
      root.addEventListener('pointerenter', () => {
        placeButton()
        expandTracker.hover(cardIndex())
      })
      root.addEventListener('pointerleave', (event) => expandTracker.leave(cardIndex(), !event.relatedTarget))
      root.addEventListener('focusin', placeButton)
      // A press on the button keeps the selection and the focus where they
      // are, and does not end the focus on a diagram in the inspector.
      expandButton.addEventListener('mousedown', event => event.preventDefault())
      expandButton.addEventListener('click', (event) => {
        event.stopPropagation()
        const index = cardIndex()
        if (index >= 0) notify('diagramExpand', index)
      })
      // The focus on a card, by a click or the Tab key, selects its diagram.
      dom.addEventListener('focus', selectCard)
      // A click on a rendered diagram also tells the app where, so the
      // inspector can select the clicked element's line. Return and Space,
      // which click the card, do not.
      dom.addEventListener('click', (event) => {
        selectCard()
        const index = cardIndex()
        if (index < 0) return
        notify('diagramFocus', index)
        if (event.target !== image || event.detail < 1 || event.metaKey || event.ctrlKey || event.altKey || event.shiftKey || dom.classList.contains('has-error')) return
        const box = image.getBoundingClientRect()
        if (!box.width || !box.height) return
        notify('diagramClick', { index, source: currentNode.textContent, renderer: diagramLanguage(currentNode), x: (event.clientX - box.left) / box.width, y: (event.clientY - box.top) / box.height })
      })
      // The app replaces WebKit's menu with its copy commands for this diagram.
      dom.addEventListener('contextmenu', () => {
        notify('diagramContextMenu', { source: currentNode.textContent, renderer: diagramLanguage(currentNode) })
      })
      // A press on a rendered diagram lets the app prepare a drag of it.
      // When WebKit starts to drag the image, the app drags the diagram as
      // PNG, PDF and a file instead. A diagram that failed does not drag.
      image.addEventListener('mousedown', (event) => {
        if (event.button !== 0) return
        const index = cardIndex()
        const rendered = !dom.classList.contains('has-error') && index >= 0
        notify('diagramPress', rendered ? { source: currentNode.textContent, renderer: diagramLanguage(currentNode), index } : null)
      })
      image.addEventListener('dragstart', (event) => {
        if (dom.classList.contains('has-error')) event.preventDefault()
        else event.dataTransfer.effectAllowed = 'copy'
      })
      // Return and Space open the diagram, as a click does. Escape ends the
      // focus on it and closes the inspector. Other keys go to the editor,
      // which acts on the selected diagram, as Delete removes it.
      dom.addEventListener('keydown', (event) => {
        if (event.key === 'Enter' || event.key === ' ') {
          event.preventDefault()
          dom.click()
        } else if (event.key === 'Escape') {
          event.preventDefault()
          notify('diagramBlur', true)
        }
      })
      showSource()
      // The native renderer returns an SVG image for both success and failure.
      // An <img> load event therefore cannot tell whether the diagram rendered;
      // clearing errors here can race with (or hide) a real render failure.
    } else {
      dom.className = 'milkdown-code-block'
      // WebKit does not check spelling or replace quotes, dashes and text
      // in an element with spellcheck turned off.
      dom.spellcheck = false
      const codeElement = document.createElement('code')
      dom.append(codeElement)
      contentDOM = codeElement
    }

    return {
      dom: root,
      contentDOM,
      update(updatedNode) {
        if (updatedNode.type !== currentNode.type || (diagramLanguage(updatedNode) !== null) !== isDiagram) return false
        const languageChanged = diagramLanguage(updatedNode) !== diagramLanguage(currentNode)
        currentNode = updatedNode
        if (isDiagram) root.dataset.language = diagramLanguage(currentNode)
        if (isDiagram && (currentNode.textContent !== shownSource || languageChanged)) {
          if (languageChanged) shownSource = null
          // The card renders once the source has not changed for a moment.
          clearTimeout(renderTimer)
          renderTimer = setTimeout(showSource, diagramRenderDelay)
        }
        return true
      },
      selectNode() { dom.classList.add('selected') },
      deselectNode() { dom.classList.remove('selected') },
      stopEvent(event) {
        if (!isDiagram || !root.contains(event.target)) return false
        if (event.target.closest?.('.diagram-expand-button')) return true
        // The editor handles keys on a card, except the ones that open and close it.
        if (event.type.startsWith('key')) return ['Enter', ' ', 'Escape'].includes(event.key)
        return true
      },
      ignoreMutation(mutation) { return isDiagram && (mutation.type === 'selection' || root.contains(mutation.target)) },
      destroy() {
        clearTimeout(renderTimer)
        pendingURL = null
        // A card that had the focus, as when Delete removed it, gives the
        // focus back to the editor.
        if (isDiagram && root.contains(document.activeElement)) setTimeout(() => view.focus())
      },
    }
  }
}

// The headings in document order, as the app's outline counts them.
function outlineHeadings(doc) {
  const headings = []
  doc.descendants((node, position) => {
    if (node.type.name !== 'heading') return node.type.name !== 'code_block'
    headings.push({ node, position, text: node.textContent, level: node.attrs.level })
    return false
  })
  return headings
}

// Tells the app which heading's section holds the cursor or, after a scroll,
// the top of the window. Only changes are reported.
let reportedSection
function reportSection(section) {
  if (section === reportedSection) return
  reportedSection = section
  notify('outlineSection', section)
}

function reportCursorSection(view) {
  const starts = outlineHeadings(view.state.doc).map(heading => heading.position)
  reportSection(sectionAt(starts, view.state.selection.from))
}

// What the app announces for a revealed finding.
const revealedSummary = finding => ({ message: finding.message, name: finding.name, severity: finding.severity, from: finding.from, to: finding.to })

// Selects and marks a finding in the Markdown editor and scrolls it into
// the window, to the middle when it was outside. ProseMirror scrolls only
// to a selection that has the focus, and the findings panel keeps the
// focus, so this scrolls itself, below the find bar. A diagram above the
// finding can still change its height, so it looks again a moment later.
// `target` is the finding's id or the finding.
function revealMarkdownFinding(view, target, focus) {
  const revealed = proseRevealTransaction(view.state, target, (tr, from, to) => tr.setSelection(TextSelection.create(tr.doc, from, to)))
  if (!revealed) return null
  view.dispatch(revealed.transaction)
  if (focus) view.focus()
  const { from, to } = revealed.finding
  const scroll = () => {
    if (revealedKey.getState(view.state)?.from !== from) return
    const start = view.coordsAtPos(from), end = view.coordsAtPos(to)
    const barHeight = parseFloat(document.body.style.getPropertyValue('--find-bar-height')) || 0
    const distance = revealScroll(start.top, Math.max(start.bottom, end.bottom), barHeight, window.innerHeight)
    if (distance) document.scrollingElement.scrollTop += distance
  }
  scroll()
  setTimeout(scroll, 150)
  return revealedSummary(revealed.finding)
}

// Selects and marks a finding in the source editor and scrolls it into
// view, to the middle when it was outside. `target` is the finding's id or
// the finding.
function revealSourceFinding(target, focus) {
  const revealed = sourceRevealSpec(sourceEditor.state, target)
  if (!revealed) return null
  const { from, to } = revealed.finding
  const start = sourceEditor.coordsAtPos(from), end = sourceEditor.coordsAtPos(to)
  const frame = sourceEditor.scrollDOM.getBoundingClientRect()
  // A position outside the drawn part of the document has no coordinates.
  const shows = start && end && revealScroll(start.top, end.bottom, frame.top, frame.bottom) === 0
  sourceEditor.dispatch({ ...revealed.spec, effects: [revealed.spec.effects, EditorView.scrollIntoView(from, { y: shows ? 'nearest' : 'center' })] })
  if (focus) sourceEditor.focus()
  return revealedSummary(revealed.finding)
}

// Where the Markdown editor is scrolled to and what it selects.
function markdownViewState() {
  return crepe?.editor.action((ctx) => {
    const { anchor, head } = ctx.get(editorViewCtx).state.selection
    return { scrollTop: Math.round(document.scrollingElement.scrollTop), anchor, head }
  })
}

// Tells the app the Markdown editor's view state.
const reportMarkdownViewState = createViewStateReporter(markdownViewState, json => notify('viewState', json))

// Edit > Find in the Markdown editor, with prosemirror-search. The find bar
// stays at the top of the window, so the editor keeps matches below it.
let markdownFinder = null
function createMarkdownFinder() {
  const isDiagram = isDiagramBlock
  const withView = action => crepe.editor.action(ctx => action(ctx.get(editorViewCtx)))
  let query = markdownQuery(createFindQuery(), isDiagram)
  let bar = null
  // ProseMirror scrolls only to a selection that has the focus, and the
  // focus is in the find bar. This scrolls a selection outside the window,
  // or always, to the middle of the window below the bar.
  const reveal = (view, always = false) => {
    const { top, bottom } = view.coordsAtPos(view.state.selection.head)
    const barHeight = bar?.isConnected ? bar.offsetHeight : 0
    if (always || top < barHeight + 10 || bottom > window.innerHeight - 10) {
      document.scrollingElement.scrollTop += top - (barHeight + window.innerHeight) / 2
    }
    return true
  }
  const barSize = new ResizeObserver(() => {
    const height = bar?.isConnected ? bar.offsetHeight : 0
    document.body.style.setProperty('--find-bar-height', `${height}px`)
    withView(view => view.setProps({ scrollMargin: { top: height + 10, bottom: 10, left: 5, right: 5 } }))
  })
  return createFinder({
    showBar(dom) {
      bar = dom
      document.body.prepend(dom)
      document.body.classList.add('find-bar-open')
      barSize.observe(dom)
    },
    hideBar() {
      barSize.disconnect()
      bar.remove()
      document.body.classList.remove('find-bar-open')
      document.body.style.removeProperty('--find-bar-height')
      withView(view => view.setProps({ scrollMargin: 5 }))
    },
    setQuery(value, open) {
      query = markdownQuery(value, isDiagram)
      withView(view => setMarkdownQuery(view, open ? query : markdownQuery(createFindQuery())))
    },
    find: (direction, from) => withView(view => findInMarkdown(view, query, direction, from) && reveal(view)),
    replace: () => withView(view => replaceInMarkdown(view) && reveal(view)),
    replaceAll: () => withView(view => replaceAllInMarkdown(view)),
    status: () => withView(view => markdownFindStatus(view.state, query)),
    selectedText: () => withView((view) => {
      const { selection, doc } = view.state
      return selection instanceof TextSelection ? doc.textBetween(selection.from, selection.to, '\n') : ''
    }),
    revealSelection: () => withView(view => reveal(view, true)),
    focus: () => withView(view => view.focus()),
  }, { onSearchString: search => notify('findString', search) })
}

// Puts the cursor in the table cell that a right-click is on, unless the
// selection is already in it, and returns what the table commands can do
// there.
function selectClickedCell(event, cellElement) {
  return crepe.editor.action((ctx) => {
    const view = ctx.get(editorViewCtx)
    const { state } = view
    // The point can be on the border of the cell, outside its text.
    let clicked = view.posAtCoords({ left: event.clientX, top: event.clientY })?.pos
    if (clicked == null || cellPosAt(state.doc, clicked) === clicked) clicked = view.posAtDOM(cellElement, 0)
    const cell = cellPosAt(state.doc, clicked)
    let selected = false
    if (state.selection instanceof CellSelection) state.selection.forEachCell((_, pos) => { selected ||= pos === cell })
    else selected = cellPosAt(state.doc, state.selection.head) === cell
    if (!selected && cell !== clicked) view.dispatch(state.tr.setSelection(TextSelection.near(state.doc.resolve(clicked))))
    return tableState(view.state)
  })
}

function reportViewportSection(view) {
  const line = Math.max(80, window.innerHeight * 0.25)
  const tops = outlineHeadings(view.state.doc).map(heading => view.nodeDOM(heading.position)?.getBoundingClientRect().top ?? Infinity)
  reportSection(sectionAt(tops, line))
}

async function initialize() {
  document.title = 'Markdown Editor'
  const nodeView = $view(codeBlockSchema.node, () => makeCodeBlockView())
  crepe = new Crepe({
    root: '#editor',
    defaultValue: '',
    features: {
      [Crepe.Feature.CodeMirror]: false,
      [Crepe.Feature.Latex]: false,
      [Crepe.Feature.Toolbar]: false,
      [Crepe.Feature.BlockEdit]: false,
      [Crepe.Feature.TopBar]: false,
      [Crepe.Feature.AI]: false,
    },
  })
  crepe.editor.use(nodeView)
  // YAML or TOML front matter at the start of the file; see front-matter.js.
  crepe.editor.use(frontMatter)
  // VoiceOver reads the editor as a text area with this name. WebKit checks
  // spelling as you type and makes substitutions in the text; code turns
  // both off below. The page's `lang` is that of the app's own text, such as
  // the find bar. A document can be in any language, often Dutch and English
  // in one file, so its language is unknown: the spelling checker detects
  // the language of each sentence, and VoiceOver uses the system's voice.
  crepe.editor.config(ctx => ctx.update(editorViewOptionsCtx, options => ({
    ...options,
    attributes: { role: 'textbox', 'aria-multiline': 'true', 'aria-label': 'Markdown document', spellcheck: 'true', lang: '' },
  })))
  // Like code blocks, inline code gets no spelling checks or substitutions.
  crepe.editor.config(ctx => ctx.set(inlineCodeAttr.key, () => ({ spellcheck: 'false' })))
  // ⌘E is Use Selection for Find on the Mac, so it no longer makes inline
  // code. The toolbar button and backticks still do.
  crepe.editor.config(ctx => ctx.set(inlineCodeKeymap.key, { ToggleInlineCode: { shortcuts: [] } }))
  const reportFormattingState = (ctx) => {
    const { state } = ctx.get(editorViewCtx)
    const { selection } = state
    const $from = selection.$from
    let blockStyle = 'paragraph'
    if ($from.parent.type.name === 'heading') blockStyle = `heading-${$from.parent.attrs.level}`
    // Front matter shows as a code block, and the commands leave it alone.
    else if ($from.parent.type.name === 'code_block' || $from.parent.type.name === 'front_matter') blockStyle = 'code-block'

    const ancestors = []
    for (let depth = 0; depth <= $from.depth; depth += 1) ancestors.push($from.node(depth))
    const nodeActive = (name) => ancestors.some((node) => node.type.name === name)
    const selectedMarks = (name) => {
      const markType = state.schema.marks[name]
      if (!markType) return false
      if (selection.empty) return (state.storedMarks || $from.marks()).some((mark) => mark.type === markType)
      let hasText = false
      let allMarked = true
      state.doc.nodesBetween(selection.from, selection.to, (node) => {
        if (!node.isText) return
        hasText = true
        if (!node.marks.some((mark) => mark.type === markType)) allMarked = false
      })
      return hasText && allMarked
    }
    notify('formattingState', {
      blockStyle,
      bold: selectedMarks('strong'),
      italic: selectedMarks('emphasis'),
      strikethrough: selectedMarks('strike_through'),
      inlineCode: selectedMarks('inlineCode'),
      link: selectedMarks('link'),
      // The kind of the innermost list.
      ...listState(state),
      blockquote: nodeActive('blockquote'),
      inTable: nodeActive('table'),
      // What the table commands can do here; null outside a table.
      table: tableState(state),
    })
  }
  crepe.on((listener) => {
    listener.markdownUpdated((_ctx, serialized) => {
      // Loading a document re-serializes it; only report real edits.
      const isUndoOrRedo = changedByHistory
      changedByHistory = false
      const next = restoreSource(serialized)
      if (next === markdown) return
      markdown = next
      notify('markdownChanged', { markdown: next, isUndoOrRedo })
    })
    listener.mounted(reportFormattingState)
    listener.updated(reportFormattingState)
  })
  // Milkdown's selectionUpdated listener runs from ProseMirror's state
  // apply phase, before the view and DOM selection have finished updating.
  // A click can therefore report the previous block style. Report from a
  // view plugin after the update has been applied instead. The plugin is
  // added before the editor is created, so it is part of the editor state.
  crepe.editor.use((ctx) => async () => {
    await ctx.wait(SchemaReady)
    // WebKit handles the other Emacs-style keys of Cocoa text, such as ⌃T and ⌃O.
    ctx.update(prosePluginsCtx, plugins => [scriptLockPlugin(), ghostText(), findingsPlugin(() => { try { return ctx.get(parserCtx) } catch { return null } }), revealedFindingPlugin(), markdownUndoPlugin(), typingStylePlugin(), ...diagramBlockPlugins(isDiagramBlock), proseKeymap({ ...proseMirrorKillBindings(killRing), ...tableKeys, 'Mod-e': () => useSelectionForFind(markdownFinder) }), markdownSearch(), ...plugins, new Plugin({
      view: () => ({
        update: (view, previous) => {
          reportFormattingState(ctx)
          // The selected diagram is the one that View > Expand Diagram expands.
          expandTracker.select(diagramIndex(document.querySelector('.plantuml-card.selected')))
          // Without the focus, such as after loading a document, the cursor is not
          // where the user looks, so the top of the window counts instead.
          if (!previous.doc.eq(view.state.doc) || !previous.selection.eq(view.state.selection)) {
            reportMarkdownViewState()
            markdownFinder?.update()
            if (view.hasFocus()) reportCursorSection(view)
            else reportViewportSection(view)
          }
        },
      }),
    })])
  })
  await crepe.create()
  // The text that VoiceOver reads after a diagram card's name.
  const hint = document.createElement('p')
  hint.id = diagramCardHintID
  hint.hidden = true
  hint.textContent = diagramCardHint
  document.body.append(hint)
  // A click or keyboard focus anywhere outside a diagram ends the focus on a diagram.
  const blurDiagram = (event) => {
    if (!selectingCard && !event.target.closest?.('.plantuml-card, .diagram-expand-button')) notify('diagramBlur', true)
  }
  document.addEventListener('mousedown', blurDiagram)
  // A press outside a diagram's image leaves drags to WebKit, such as a drag of selected text.
  document.addEventListener('mousedown', (event) => {
    if (!event.target.closest?.('.plantuml-image')) notify('diagramPress', null)
  })
  document.addEventListener('focusin', blurDiagram)
  // Outside a diagram the editor keeps WebKit's menu. In a table cell the
  // app adds the table commands to it, for the cell that was clicked.
  document.addEventListener('contextmenu', (event) => {
    if (!event.target.closest?.('.plantuml-card')) notify('diagramContextMenu', null)
    const cellElement = event.target.closest?.('.ProseMirror td, .ProseMirror th')
    notify('tableContextMenu', cellElement ? selectClickedCell(event, cellElement) : null)
  })
  // Names Crepe's own table buttons and their undo steps.
  watchTableControls(document.querySelector('#editor'), tableStrings(window.diagramStudioTableStrings), name => crepe.editor.action(ctx => nameNextChange(ctx.get(editorViewCtx), name)))
  // The app draws an error card in the editor's appearance, so a change of
  // appearance loads the cards again. Rendered diagrams follow the diagram
  // appearance setting, and the app reloads them when that changes.
  darkAppearance.addEventListener('change', () => {
    diagramRevision += 1
    reloadImages(document.querySelectorAll('.plantuml-card.has-error img'))
  })
  let scrollFrame = 0
  window.addEventListener('scroll', () => {
    if (scrollFrame) return
    reportMarkdownViewState()
    scrollFrame = requestAnimationFrame(() => {
      scrollFrame = 0
      crepe.editor.action(ctx => reportViewportSection(ctx.get(editorViewCtx)))
    })
  }, { passive: true })
  markdownFinder = createMarkdownFinder()
  window.diagramStudio = {
    ready: true,
    // Runs a command of Edit > Find. See createFinder.
    find(action, sharedSearch = null) {
      return markdownFinder.perform(action, sharedSearch)
    },
    // Scrolls to an item of the app's outline. A heading gets the cursor at
    // its start; a diagram opens in the inspector, as a click on it does.
    revealOutlineItem(target) {
      if (target.kind === 'diagram') {
        const card = document.querySelectorAll('.plantuml-card')[target.index]
        if (!card) return
        card.scrollIntoView({ block: 'center' })
        notify('diagramFocus', target.index)
        return
      }
      crepe.editor.action((ctx) => {
        const view = ctx.get(editorViewCtx)
        const headings = outlineHeadings(view.state.doc)
        const index = matchHeading(headings, target)
        if (index < 0) return
        const { position } = headings[index]
        view.dispatch(view.state.tr.setSelection(TextSelection.create(view.state.doc, position + 1)))
        view.focus()
        view.nodeDOM(position)?.scrollIntoView({ block: 'start' })
        reportSection(index)
      })
    },
    viewState: markdownViewState,
    // Puts back the scroll position and selection that the window had before
    // the app quit. The selection stays inside the current document.
    restoreViewState(value) {
      crepe.editor.action((ctx) => {
        const view = ctx.get(editorViewCtx)
        const { doc } = view.state
        const state = normalizeViewState(value, doc.content.size)
        if (!state) return
        view.dispatch(view.state.tr.setSelection(TextSelection.between(doc.resolve(state.anchor), doc.resolve(state.head))))
        holdScrollPosition(document.scrollingElement, state.scrollTop)
      })
    },
    // The window's copy destination, such as `github`. In GitHub mode a
    // badge marks the diagrams that GitHub does not render; see style.css.
    // `badge` is the localised badge text as a CSS string.
    setDestination(name, badge) {
      document.documentElement.dataset.destination = name || ''
      if (badge) document.documentElement.style.setProperty('--github-badge-text', badge)
    },
    // Marks the diagram that the app shows in the whole editor area, or none
    // for -1. Its button then reads Collapse Diagram.
    setExpandedDiagram(index) {
      const cards = [...document.querySelectorAll('.plantuml-card')]
      const previous = expandTracker.setExpanded(index)
      for (const changed of new Set([previous, index])) {
        const block = cards[changed]?.closest('.diagram-block')
        if (!block) continue
        block.classList.toggle('expanded', changed === index && index >= 0)
        applyExpandButtonState(block.querySelector('.diagram-expand-button'), changed === index && index >= 0, expandText())
      }
    },
    reloadDiagrams() {
      diagramRevision += 1
      reloadImages(document.querySelectorAll('.plantuml-card img'))
    },
    // The app reports each render with the image's URL and the diagram's
    // description. A failed render shows the error on the card.
    reportDiagramError(payload) {
      // A diagram that fails before the app can describe it is named after
      // its language.
      const language = /^diagramstudio:\/\/render\/([^/]+)/.exec(payload.url)?.[1]
      const fallback = fallbackDiagramLabel(language)
      const description = payload.description ?? { label: fallback, text: fallback }
      rememberDiagram(payload.url, description, true)
      withCard(payload.url, (card, index) => {
        const message = card.querySelector('.plantuml-error')
        message.textContent = payload.message
        message.hidden = true
        const indicator = card.querySelector('.plantuml-error-indicator')
        indicator.hidden = false
        indicator.setAttribute('title', payload.message)
        card.classList.remove('source-edited')
        card.classList.add('has-error')
        card.dataset.diagramError = payload.message
        card.dataset.diagramErrorLine = payload.line || ''
        describeCard(card, description, true)
        notify('diagramRenderFailed', { index, message: payload.message, line: payload.line || null })
      })
      if (payload.retry) retryDiagram(payload.url)
    },
    // A render can finish after the source editor already cleared the
    // previous error, so this clears only the card that shows the URL, now
    // and once more after the editor has updated it.
    diagramRendered(payload) {
      diagramRetries.delete(payload.url.replace(/\?.*$/, ''))
      rememberDiagram(payload.url, payload.description, false)
      withCard(payload.url, (card, index) => {
        const clear = () => {
          if (card.querySelector('img')?.src !== payload.url) return
          const failed = card.classList.contains('has-error')
          card.classList.remove('has-error', 'source-edited')
          delete card.dataset.diagramError
          delete card.dataset.diagramErrorLine
          card.querySelector('.plantuml-error-indicator').hidden = true
          if (payload.description) describeCard(card, payload.description, false)
          if (failed) notify('diagramRendered', index)
        }
        requestAnimationFrame(clear)
        setTimeout(clear, 120)
      })
    },
    // Changes the code of a diagram from the inspector. `session` names the
    // visit to the diagram; its changes are one undo step.
    setDiagramSource(index, source, session) {
      crepe.editor.action((ctx) => {
        const view = ctx.get(editorViewCtx)
        let diagramIndex = 0
        let target = null
        // Returning false only skips a node's children; the walk still visits
        // later siblings. Stop matching once the target has been found.
        view.state.doc.descendants((node, position) => {
          if (target) return false
          if (node.type.name === 'code_block' && diagramLanguage(node)) {
            if (diagramIndex === index) target = { node, position }
            diagramIndex += 1
            return false
          }
          return true
        })
        if (!target || target.node.textContent === source) return
        const replacement = target.node.type.create(
          target.node.attrs,
          view.state.schema.text(source),
          target.node.marks,
        )
        view.dispatch(diagramChange(view.state.tr.replaceWith(
          target.position,
          target.position + target.node.nodeSize,
          replacement,
        ), session))
      })
    },
    // Text from the app, such as a file that was opened, reverted or changed
    // by another app, replaces the document and starts a new undo history.
    // Text that gives the same document is ignored, unless `resetsHistory`.
    setMarkdown(value, resetsHistory = false) {
      hasMarkdownFromApp = true
      if (value === markdown && !resetsHistory) return
      try {
        crepe.editor.action((ctx) => {
          rememberSource(value, ctx.get(remarkCtx))
          if (!resetsHistory && ctx.get(parserCtx)(value)?.eq(ctx.get(editorViewCtx).state.doc)) return
          replacingFromApp = true
          try { replaceAll(value, true)(ctx) } finally { replacingFromApp = false }
          markdownFinder.restore()
          undoNames.reset()
          reportUndoState(undoNames.state(0, 0))
        })
        markdown = restoreSource(crepe.getMarkdown())
        requestAnimationFrame(() => {
          const renderedBlocks = document.querySelector('#editor .ProseMirror')?.childElementCount ?? 0
          notify('milkdownState', { sourceCharacters: value.length, renderedBlocks })
          if (value.trim().length > 0 && renderedBlocks === 0) {
            notify('milkdownFailed', 'Milkdown accepted the document but rendered no content.')
          }
        })
      } catch (error) {
        notify('milkdownFailed', String(error?.stack || error))
      }
    },
    // Scripts > Checkers: the document's Markdown as the editor writes it,
    // and the findings of the checkers that read it. See findings.js and
    // CheckerSession.swift.
    checkText() {
      if (!hasMarkdownFromApp) return null
      return crepe.editor.action((ctx) => {
        const view = ctx.get(editorViewCtx)
        const revision = findingsKey.getState(view.state).revision
        if (checkedMarkdown?.revision !== revision) {
          checkedMarkdown = { revision, text: restoreSource(ctx.get(serializerCtx)(view.state.doc)) }
        }
        return { text: checkedMarkdown.text, revision }
      })
    },
    // Edit > Add Comment: the selection as a range of the Markdown that
    // checkText returns, or the selected text when the range is not
    // certain. See comments.js.
    commentSelection() {
      const checked = window.diagramStudio.checkText()
      if (!checked) return null
      return crepe.editor.action((ctx) => {
        const { state } = ctx.get(editorViewCtx)
        const serialize = ctx.get(serializerCtx)
        const blockText = (node) => {
          if (!blockMarkdown.has(node)) blockMarkdown.set(node, restoreSource(serialize(state.schema.topNodeType.create(null, [node]))))
          return blockMarkdown.get(node)
        }
        return { ...checked, ...commentSelection(state, checked.text, blockText, selection => selection instanceof CellSelection) }
      })
    },
    // Shows a checker's findings, unless the document changed since the
    // checker read it. Returns { status: 'applied' or 'stale', count }.
    setFindings(payload) {
      return crepe.editor.action((ctx) => {
        const view = ctx.get(editorViewCtx)
        const { state } = view
        if (payload.revision !== findingsKey.getState(state).revision || checkedMarkdown?.revision !== payload.revision) return { status: 'stale', count: 0 }
        if (payload.strings) Object.assign(suggestedEdits.strings, payload.strings)
        const serialize = ctx.get(serializerCtx)
        const blockText = (node) => {
          if (!blockMarkdown.has(node)) blockMarkdown.set(node, restoreSource(serialize(state.schema.topNodeType.create(null, [node]))))
          return blockMarkdown.get(node)
        }
        const ranges = documentRanges(state.doc, checkedMarkdown.text, payload.findings, blockText, isDiagramBlock)
        view.dispatch(state.tr.setMeta(findingsKey, { set: payload.checker, name: payload.name, ranges }).setMeta('addToHistory', false))
        return { status: 'applied', count: ranges.length }
      })
    },
    // Removes the findings of the checkers that are not in `checkers`.
    keepFindings(checkers) {
      crepe.editor.action((ctx) => {
        const view = ctx.get(editorViewCtx)
        view.dispatch(view.state.tr.setMeta(findingsKey, { keep: checkers ?? [] }).setMeta('addToHistory', false))
      })
      return true
    },
    // Scripts > Next Finding and Previous Finding.
    revealFinding(direction) {
      return crepe.editor.action((ctx) => {
        const view = ctx.get(editorViewCtx)
        const finding = adjacentFinding(proseFindings(view.state), view.state.selection, direction)
        return finding ? revealMarkdownFinding(view, finding, true) : null
      })
    },
    // The findings with their text and the paragraph around them, for the
    // findings panel and the debug server.
    findings() {
      return crepe.editor.action((ctx) => {
        const { state } = ctx.get(editorViewCtx)
        return proseFindings(state).map(finding => ({
          ...finding, text: state.doc.textBetween(finding.from, finding.to, ' '),
          context: state.doc.resolve(finding.from).parent.textContent.slice(0, 300),
        }))
      })
    },
    // The findings panel: selects a finding by its id. With `focus` the
    // editor gets the keyboard focus. Returns what the app announces, or
    // null when the editor does not show the finding.
    revealFindingID(id, focus = false) {
      return crepe.editor.action(ctx => revealMarkdownFinding(ctx.get(editorViewCtx), id, focus))
    },
    // Fix and Fix All: replaces the text of findings as one undo step
    // called `name`. Returns the number of findings that were fixed.
    fixFindings(edits, name) {
      if (markdownScriptRun) return 0
      return crepe.editor.action((ctx) => {
        const view = ctx.get(editorViewCtx)
        const serialize = ctx.get(serializerCtx)
        const transaction = proseFixTransaction(view.state, edits, ctx.get(parserCtx), node => serialize(view.state.schema.topNodeType.create(null, [node])))
        if (!transaction) return 0
        const count = transaction.getMeta(findingsKey).remove.length
        // A step of its own, as nameNextChange makes.
        pendingChangeName.set(name)
        view.dispatch(closeHistory(transaction).scrollIntoView())
        return count
      })
    },
    // Ignore Once and Ignore in This Document: the findings go.
    removeFindings(ids) {
      crepe.editor.action((ctx) => {
        const view = ctx.get(editorViewCtx)
        view.dispatch(view.state.tr.setMeta(findingsKey, { remove: ids ?? [] }).setMeta('addToHistory', false))
      })
      return true
    },
    undo() { crepe.editor.action(ctx => { const view = ctx.get(editorViewCtx); proseUndo(view.state, view.dispatch) }) },
    redo() { crepe.editor.action(ctx => { const view = ctx.get(editorViewCtx); proseRedo(view.state, view.dispatch) }) },
    // A script from the Scripts menu reads the selection, or the whole
    // document, as Markdown. The editor stays read-only until the app ends
    // the script with its output, or with null for no change. The output is
    // one undo step with the script's name. See script-text.js.
    beginScript() {
      return crepe.editor.action((ctx) => {
        const view = ctx.get(editorViewCtx)
        const input = markdownScriptInput(view.state, ctx.get(serializerCtx), markdown)
        markdownScriptRun = { input, doc: view.state.doc, focused: view.hasFocus() }
        // The plugin's editable prop applies with the next state.
        view.dispatch(view.state.tr)
        return { text: input.text, isSelection: input.isSelection, firstLine: input.firstLine, lastLine: input.lastLine }
      })
    },
    // Returns `changed`, `unchanged`, or `documentChanged` when the
    // document changed while the script ran, as when the file changed on disk.
    endScript(output, name) {
      return crepe.editor.action((ctx) => {
        const view = ctx.get(editorViewCtx)
        const run = markdownScriptRun
        markdownScriptRun = null
        view.dispatch(view.state.tr)
        if (run?.focused) view.focus()
        if (!run || typeof output !== 'string') return 'unchanged'
        if (!view.state.doc.eq(run.doc)) return 'documentChanged'
        const transaction = markdownScriptChange(view.state, run.input, output, ctx.get(parserCtx))
        if (!transaction) return 'unchanged'
        // Tables and front matter in the output keep the script's text
        // until they are edited.
        if (run.input.mode === 'document') rememberSource(output, ctx.get(remarkCtx))
        // A step of its own, as nameNextChange makes.
        pendingChangeName.set(name)
        view.dispatch(closeHistory(transaction))
        return 'changed'
      })
    },
    // The assistant: the paragraph around the selection, with the
    // selection's offsets in it, or null outside a paragraph. `markdown`
    // is the selection as Markdown, as a script reads it, for Diagram from
    // Selection; it is empty without a selection. See AssistantSession.swift.
    assistantSelection() {
      return crepe.editor.action((ctx) => {
        const { state } = ctx.get(editorViewCtx)
        const { from, to, empty } = state.selection
        const input = markdownScriptInput(state, ctx.get(serializerCtx), markdown)
        return { context: proseContext(state.doc, from, to), isEmpty: empty, markdown: input.isSelection ? input.text : '' }
      })
    },
    // Replaces `expected` in the paragraph of the selection, as one undo
    // step called `name`. Returns false when the paragraph no longer has it.
    assistantReplace(expected, replacement, name) {
      if (markdownScriptRun) return false
      return crepe.editor.action((ctx) => {
        const view = ctx.get(editorViewCtx)
        const { from, to } = view.state.selection
        const transaction = proseReplacement(view.state, from, to, expected, replacement)
        if (!transaction) return false
        pendingChangeName.set(name)
        view.dispatch(closeHistory(transaction))
        view.focus()
        return true
      })
    },
    // The paragraph around a finding, with the finding's offsets in it.
    findingContext(id) {
      return crepe.editor.action((ctx) => {
        const { state } = ctx.get(editorViewCtx)
        const finding = proseFindings(state).find(item => item.id === id)
        return finding ? proseContext(state.doc, finding.from, finding.to) : null
      })
    },
    // Replaces `expected`, such as the sentence of a finding, in the
    // finding's paragraph, as one undo step called `name`.
    replaceAtFinding(id, expected, replacement, name) {
      if (markdownScriptRun) return false
      return crepe.editor.action((ctx) => {
        const view = ctx.get(editorViewCtx)
        const finding = proseFindings(view.state).find(item => item.id === id)
        const transaction = finding && proseReplacement(view.state, finding.from, finding.to, expected, replacement)
        if (!transaction) return false
        pendingChangeName.set(name)
        view.dispatch(closeHistory(transaction))
        return true
      })
    },
    // Ghost text: the mode ('off', 'hint' or 'tab') and whether a pause
    // asks for it.
    setGhostText(mode, pauses) {
      ghostTextMode = ['off', 'hint', 'tab'].includes(mode) ? mode : 'off'
      ghostTextPauses = Boolean(pauses)
      if (ghostTextMode === 'off') {
        crepe.editor.action((ctx) => {
          const view = ctx.get(editorViewCtx)
          if (ghostTextKey.getState(view.state)) view.dispatch(view.state.tr.setMeta(ghostTextKey, null).setMeta('addToHistory', false))
        })
      }
      return true
    },
    // Assistant > Suggest Next Words: the text around the cursor for a
    // request, or null where ghost text cannot show.
    requestGhostText() {
      return crepe.editor.action(ctx => beginGhostText(ctx.get(editorViewCtx)))
    },
    // Shows the answer of a request at the cursor, unless the document or
    // the cursor changed since the request. Returns whether it shows.
    showGhostText(id, text) {
      return crepe.editor.action((ctx) => {
        const view = ctx.get(editorViewCtx)
        const request = ghostTextRequest
        if (!request || request.id !== id || typeof text !== 'string' || !text.trim()) return false
        ghostTextRequest = null
        if (!view.state.doc.eq(request.doc) || view.state.selection.head !== request.head || !view.state.selection.empty) return false
        view.dispatch(view.state.tr.setMeta(ghostTextKey, { position: request.head, text: text.trim() }).setMeta('addToHistory', false))
        return true
      })
    },
    command(name, payload = '') {
      crepe.editor.action((ctx) => {
        const commands = ctx.get(commandsCtx)
        const view = ctx.get(editorViewCtx)
        const node = (schema) => schema.type(ctx)
        const changeName = commandChangeName(name)
        // Converting quotes changes the prose of the selection, or of the
        // whole document, so it runs with the cursor in front matter too.
        if (name === 'smartQuotes' || name === 'straightQuotes') {
          const style = name === 'smartQuotes' ? 'smart' : 'straight'
          if (!quotesTransaction(view.state, style)) return
          // Naming the change ends the undo step before it, which changes
          // the state, so the transaction is made again after it.
          nameNextChange(view, changeName)
          view.dispatch(quotesTransaction(view.state, style).scrollIntoView())
          return
        }
        // Formatting and inserting do not apply in front matter.
        if (inFrontMatter(view.state)) return
        if (changeName) nameNextChange(view, changeName)
        switch (name) {
          case 'bold': commands.call(toggleStrongCommand.key); break
          case 'italic': commands.call(toggleEmphasisCommand.key); break
          case 'strikethrough': commands.call(toggleStrikethroughCommand.key); break
          case 'inlineCode': {
            const mark = node(inlineCodeSchema)
            if (view.state.selection.empty) {
              const has = (view.state.storedMarks || view.state.selection.$from.marks()).some((item) => item.type === mark)
              view.dispatch(has ? view.state.tr.removeStoredMark(mark) : view.state.tr.addStoredMark(mark.create()))
            } else commands.call(toggleInlineCodeCommand.key)
            break
          }
          case 'link': {
            const mark = node(linkSchema)
            if (view.state.selection.empty && (view.state.storedMarks || view.state.selection.$from.marks()).some((item) => item.type === mark)) {
              view.dispatch(view.state.tr.removeStoredMark(mark))
            } else commands.call(toggleLinkCommand.key, payload ? { href: payload } : undefined)
            break
          }
          case 'heading': commands.call(wrapInHeadingCommand.key, Number(payload)); break
          case 'paragraph': commands.call(setBlockTypeCommand.key, { nodeType: node(paragraphSchema) }); break
          case 'codeBlock': commands.call(setBlockTypeCommand.key, { nodeType: node(codeBlockSchema) }); break
          // In a list these change its kind, or end it; outside one they start one.
          case 'bulletList': if (!toggleList('bullet')(view.state, view.dispatch)) commands.call(wrapInBlockTypeCommand.key, { nodeType: node(bulletListSchema) }); break
          case 'orderedList': if (!toggleList('ordered')(view.state, view.dispatch)) commands.call(wrapInBlockTypeCommand.key, { nodeType: node(orderedListSchema) }); break
          case 'taskList': if (!toggleList('task')(view.state, view.dispatch)) commands.call(wrapInBlockTypeCommand.key, { nodeType: node(listItemSchema), attrs: { checked: false } }); break
          case 'quote': commands.call(wrapInBlockTypeCommand.key, { nodeType: node(blockquoteSchema) }); break
          case 'horizontalRule': commands.call(addBlockTypeCommand.key, { nodeType: node(hrSchema) }); break
          case 'insertTable': insertTable(payload)(view.state, view.dispatch); break
          case 'insertDiagram': {
            // A diagram from the assistant, after the selection.
            let diagram = null
            try { diagram = JSON.parse(payload) } catch { break }
            if (typeof diagram?.source !== 'string' || !['mermaid', 'plantuml'].includes(diagram.language)) break
            // It goes after the top-level block that ends the selection.
            const $end = view.state.doc.resolve(view.state.selection.to)
            const position = $end.depth > 0 ? $end.after(1) : $end.pos
            const codeBlock = node(codeBlockSchema).create({ language: diagram.language }, diagram.source ? view.state.schema.text(diagram.source) : null)
            const tr = view.state.tr.insert(position, codeBlock)
            view.dispatch(tr.setSelection(TextSelection.near(tr.doc.resolve(position + 1))).scrollIntoView())
            break
          }
          case 'insertPlantUML':
          case 'insertMermaid': {
            const isMermaid = name === 'insertMermaid'
            const template = isMermaid ? mermaidTemplates.find(item => item.label === 'flowchart').template : templates.find(item => item.label === 'sequence diagram').template
            const source = snippetText(template).replace(/\t/g, '    ')
            const codeBlock = node(codeBlockSchema).create({ language: isMermaid ? 'mermaid' : 'plantuml' }, view.state.schema.text(source))
            commands.call(addBlockTypeCommand.key, { nodeType: codeBlock })
            commands.call(selectTextNearPosCommand.key, { pos: view.state.selection.from })
            break
          }
          default: tableCommands[name]?.(view.state, view.dispatch)
        }
      })
    },
  }
  notify('milkdownReady', true)
}

window.addEventListener('message', (event) => {
  const message = event.data
  if (message?.type === 'setMarkdown') window.diagramStudio?.setMarkdown(message.value)
})

if (new URLSearchParams(window.location.search).has('sourceEditor')) {
  initializeSourceEditor()
} else {
  initialize().catch((error) => {
    document.body.textContent = `Milkdown could not start: ${error?.message || error}`
    notify('milkdownFailed', String(error?.stack || error))
  })
}
