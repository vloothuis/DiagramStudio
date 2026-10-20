import { Crepe } from '@milkdown/crepe'
import '@milkdown/crepe/theme/common/style.css'
import '@milkdown/crepe/theme/classic.css'
import { SchemaReady, commandsCtx, editorViewCtx, prosePluginsCtx } from '@milkdown/kit/core'
import { Plugin } from '@milkdown/kit/prose/state'
import { $view, replaceAll } from '@milkdown/kit/utils'
import {
  addBlockTypeCommand,
  blockquoteSchema,
  bulletListSchema,
  codeBlockSchema,
  hrSchema,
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
import {
  addColAfterCommand,
  addColBeforeCommand,
  addRowAfterCommand,
  addRowBeforeCommand,
  deleteSelectedCellsCommand,
  insertTableCommand,
  toggleStrikethroughCommand,
} from '@milkdown/kit/preset/gfm'
import { wrapInHeadingCommand } from '@milkdown/kit/preset/commonmark'
import './style.css'
import { Compartment, EditorSelection, EditorState, StateEffect, StateField } from '@codemirror/state'
import { EditorView, Decoration, keymap, lineNumbers, highlightActiveLine, highlightSpecialChars, placeholder, drawSelection } from '@codemirror/view'
import { autocompletion } from '@codemirror/autocomplete'
import { defaultKeymap, history, historyKeymap, redo, redoDepth, undo, undoDepth } from '@codemirror/commands'
import { syntaxHighlighting, HighlightStyle, StreamLanguage } from '@codemirror/language'
import { lintGutter, setDiagnostics } from '@codemirror/lint'
import { findNext, findPrevious, openSearchPanel, search, searchKeymap } from '@codemirror/search'
import { tags } from '@lezer/highlight'
import { plantUMLCompletions, snippetText, templates } from './plantuml-completions.js'

let crepe
let markdown = ''
let sourceEditor
let sourceEditorIndex = 0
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
  const diagnostics = line ? [{ from: line.from, to: line.to, severity: 'error', source: 'PlantUML', message: diagnostic.message }] : []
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

const darkAppearance = window.matchMedia('(prefers-color-scheme: dark)')
const appearance = new Compartment()
darkAppearance.addEventListener('change', () => {
  sourceEditor?.dispatch({ effects: appearance.reconfigure(EditorView.darkTheme.of(darkAppearance.matches)) })
})

// CodeMirror keeps the undo history. The app marks the document as edited
// from the change reports and sends the Edit menu's Undo and Redo here.
function sourceEditorState(source, selection) {
  return EditorState.create({
    doc: source,
    selection,
    extensions: [
      // Files with Windows line endings keep them.
      source.includes('\r\n') ? EditorState.lineSeparator.of('\r\n') : [],
      lineNumbers(), history(), search({ top: true }), keymap.of([...searchKeymap, ...defaultKeymap, ...historyKeymap]),
      highlightSpecialChars(), plantUMLHighlighting(), highlightActiveLine(), diagnosticLineField, lintGutter(),
      // The standard completion keys: Ctrl-Space opens the list, Return
      // accepts, Escape closes, and Tab moves between snippet fields. Snippet
      // fields with the same name are edited together with multiple cursors.
      EditorState.allowMultipleSelections.of(true), drawSelection(),
      autocompletion({ override: [plantUMLCompletions], activateOnCompletion: completion => completion.reopen === true }),
      placeholder('Press Ctrl-Space for diagram templates'),
      EditorView.lineWrapping,
      appearance.of(EditorView.darkTheme.of(darkAppearance.matches)),
      EditorView.updateListener.of(update => {
        if (!update.docChanged) return
        notify('diagramSourceChanged', {
          index: sourceEditorIndex,
          source: update.state.sliceDoc(),
          isUndoOrRedo: update.transactions.some(transaction => transaction.isUserEvent('undo') || transaction.isUserEvent('redo')),
          canUndo: undoDepth(update.state) > 0,
          canRedo: redoDepth(update.state) > 0,
        })
      }),
      EditorView.theme({ '&': { height: '100%', fontSize: '13px' }, '.cm-scroller': { overflow: 'auto', fontFamily: 'ui-monospace, SFMono-Regular, Menlo, monospace' } }),
    ],
  })
}

function initializeSourceEditor() {
  window.diagramStudio = {
    ready: true,
    // Text from the app, such as a file that was opened, reverted or changed
    // by another app, replaces the editor state without reporting a change,
    // and starts a new undo history. A diagnostic, or null to clear it, marks
    // the line of a render error in the current text.
    setSourceEditor(payload) {
      const switched = payload.index !== sourceEditorIndex
      sourceEditorIndex = payload.index
      if (!sourceEditor) {
        const host = document.createElement('div')
        host.className = 'plantuml-source-editor cm-source-editor'
        document.body.replaceChildren(host)
        sourceEditor = new EditorView({ parent: host, state: sourceEditorState(payload.source ?? '') })
        sourceEditor.focus()
      } else if (typeof payload.source === 'string') {
        const scrollTop = sourceEditor.scrollDOM.scrollTop
        const head = Math.min(sourceEditor.state.selection.main.head, payload.source.length)
        sourceEditor.setState(sourceEditorState(payload.source, switched ? undefined : EditorSelection.cursor(head)))
        if (switched) sourceEditor.focus()
        else sourceEditor.scrollDOM.scrollTop = scrollTop
      }
      if ('diagnostic' in payload) showRenderDiagnostic(sourceEditor, payload.diagnostic)
    },
    undo() { if (sourceEditor) undo(sourceEditor) },
    redo() { if (sourceEditor) redo(sourceEditor) },
    find(action) {
      if (!sourceEditor) return
      if (action === 'next') findNext(sourceEditor)
      else if (action === 'previous') findPrevious(sourceEditor)
      else openSearchPanel(sourceEditor)
    },
  }
  window.diagramStudioPageReady = true
  notify('milkdownReady', true)
}

function notify(name, value) {
  window.webkit?.messageHandlers?.[name]?.postMessage(value)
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

const browserPlaceholder = 'data:image/svg+xml,' + encodeURIComponent(
  '<svg xmlns="http://www.w3.org/2000/svg" width="560" height="88"><text x="0" y="38" font-family="sans-serif" font-size="15" fill="#555">PlantUML diagrams render in the Diagram Studio app</text><text x="0" y="63" font-family="sans-serif" font-size="12" fill="#777">The browser preview is for editing and layout checks.</text></svg>',
)

const isDiagramStudioApp = window.location.protocol === 'file:'

function makeCodeBlockView() {
  return (node, _view, getPos) => {
    const isPlantUML = String(node.attrs.language || '').toLowerCase() === 'plantuml'
    const dom = document.createElement(isPlantUML ? 'div' : 'pre')
    let contentDOM
    let currentNode = node

    if (isPlantUML) {
      dom.className = 'plantuml-card'
      dom.tabIndex = 0
      dom.setAttribute('role', 'button')
      dom.setAttribute('aria-label', 'Open PlantUML source and preview')
      const image = document.createElement('img')
      image.className = 'plantuml-image'
      image.alt = 'PlantUML diagram'
      image.loading = 'lazy'
      dom.append(image)
      const errorMessage = document.createElement('div')
      errorMessage.className = 'plantuml-error'
      errorMessage.hidden = true
      dom.append(errorMessage)
      const errorIndicator = document.createElement('button')
      errorIndicator.type = 'button'
      errorIndicator.className = 'plantuml-error-indicator'
      errorIndicator.hidden = true
      errorIndicator.setAttribute('aria-label', 'Diagram failed to render. Open source and error details.')
      errorIndicator.innerHTML = '<span aria-hidden="true">⚠</span> Diagram failed to render · Open source'
      errorIndicator.addEventListener('click', event => {
        event.stopPropagation()
        const index = [...document.querySelectorAll('.plantuml-card')].indexOf(dom)
        if (index >= 0) notify('diagramFocus', index)
      })
      dom.append(errorIndicator)
      const sourceHost = document.createElement('div')
      sourceHost.className = 'plantuml-source-editor'
      sourceHost.hidden = true
      dom.append(sourceHost)
      dom.addEventListener('click', () => {
        const index = [...document.querySelectorAll('.plantuml-card')].indexOf(dom)
        if (index >= 0) notify('diagramFocus', index)
      })
      dom.addEventListener('keydown', (event) => {
        if (event.key === 'Enter' || event.key === ' ') {
          event.preventDefault()
          dom.click()
        }
      })
      image.src = isDiagramStudioApp
        ? diagramImageURL(currentNode.textContent, String(currentNode.attrs.language || 'plantuml').toLowerCase())
        : browserPlaceholder
      // The native renderer returns an SVG image for both success and failure.
      // An <img> load event therefore cannot tell whether the diagram rendered;
      // clearing errors here can race with (or hide) a real render failure.
    } else {
      dom.className = 'milkdown-code-block'
      const codeElement = document.createElement('code')
      dom.append(codeElement)
      contentDOM = codeElement
    }

    return {
      dom,
      contentDOM,
      update(updatedNode) {
        if (updatedNode.type !== currentNode.type || (String(updatedNode.attrs.language || '').toLowerCase() === 'plantuml') !== isPlantUML) return false
        currentNode = updatedNode
        if (isPlantUML) {
          const image = dom.querySelector('img')
          const nextURL = isDiagramStudioApp
            ? diagramImageURL(currentNode.textContent, String(currentNode.attrs.language || 'plantuml').toLowerCase())
            : browserPlaceholder
          if (image && image.src !== nextURL) {
            image.src = nextURL
            // This error belongs to the previous source. A failure for the new
            // URL will add it back through reportDiagramError.
            dom.querySelector('.plantuml-error').hidden = true
            dom.querySelector('.plantuml-error-indicator').hidden = true
            dom.classList.remove('has-error', 'source-edited')
            delete dom.dataset.diagramError
            delete dom.dataset.diagramErrorLine
          }
        }
        return true
      },
      selectNode() { dom.classList.add('selected') },
      deselectNode() { dom.classList.remove('selected') },
      stopEvent(event) { return isPlantUML && dom.contains(event.target) },
      ignoreMutation(mutation) { return isPlantUML && (mutation.type === 'selection' || mutation.target === dom || mutation.target === dom.querySelector('.plantuml-error')) },
    }
  }
}

async function initialize() {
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
  const reportFormattingState = (ctx) => {
    const { state } = ctx.get(editorViewCtx)
    const { selection } = state
    const $from = selection.$from
    let blockStyle = 'paragraph'
    if ($from.parent.type.name === 'heading') blockStyle = `heading-${$from.parent.attrs.level}`
    else if ($from.parent.type.name === 'code_block') blockStyle = 'code-block'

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
      bulletList: nodeActive('bullet_list'),
      orderedList: nodeActive('ordered_list'),
      taskList: nodeActive('list_item') && ancestors.some((node) => node.type.name === 'list_item' && node.attrs.checked != null),
      blockquote: nodeActive('blockquote'),
      inTable: nodeActive('table'),
    })
  }
  crepe.on((listener) => {
    listener.markdownUpdated((_ctx, next) => {
      // Loading a document re-serializes it; only report real edits.
      if (next === markdown) return
      markdown = next
      notify('markdownChanged', next)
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
    ctx.update(prosePluginsCtx, plugins => [...plugins, new Plugin({
      view: () => ({
        update: () => reportFormattingState(ctx),
      }),
    })])
  })
  await crepe.create()
  // A click or keyboard focus anywhere outside a diagram ends the focus on a diagram.
  const blurDiagram = (event) => {
    if (!event.target.closest?.('.plantuml-card')) notify('diagramBlur', true)
  }
  document.addEventListener('mousedown', blurDiagram)
  document.addEventListener('focusin', blurDiagram)
  window.diagramStudio = {
    ready: true,
    reloadDiagrams() {
      diagramRevision += 1
      for (const image of document.querySelectorAll('.plantuml-card img')) {
        if (image.src.startsWith('diagramstudio:')) image.src = `${image.src.replace(/\?.*$/, '')}?revision=${diagramRevision}`
      }
    },
    reportDiagramError(payload) {
      const applyError = (attempt = 0) => {
        const cards = [...document.querySelectorAll('.plantuml-card')]
        const card = cards.find((item) => item.querySelector('img')?.src === payload.url)
        if (!card) {
          if (attempt < 60) setTimeout(() => applyError(attempt + 1), 50)
          return
        }
        const index = cards.indexOf(card)
        const message = card.querySelector('.plantuml-error')
        if (!message || index < 0) return
        message.textContent = payload.message
        message.hidden = true
        const indicator = card.querySelector('.plantuml-error-indicator')
        if (indicator) {
          indicator.hidden = false
          indicator.setAttribute('title', payload.message)
        }
        card.classList.remove('source-edited')
        card.classList.add('has-error')
        card.dataset.diagramError = payload.message
        card.dataset.diagramErrorLine = payload.line || ''
        notify('diagramRenderFailed', { index, message: payload.message, line: payload.line || null })
      }
      applyError()
    },
    setDiagramSource(index, source) {
      crepe.editor.action((ctx) => {
        const view = ctx.get(editorViewCtx)
        let diagramIndex = 0
        let target = null
        // Returning false only skips a node's children; the walk still visits
        // later siblings. Stop matching once the target has been found.
        view.state.doc.descendants((node, position) => {
          if (target) return false
          if (node.type.name === 'code_block' && String(node.attrs.language || '').toLowerCase() === 'plantuml') {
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
        view.dispatch(view.state.tr.replaceWith(
          target.position,
          target.position + target.node.nodeSize,
          replacement,
        ))
      })
    },
    setMarkdown(value) {
      if (value === markdown) return
      try {
        crepe.editor.action(replaceAll(value))
        markdown = crepe.getMarkdown()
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
    command(name, payload = '') {
      crepe.editor.action((ctx) => {
        const commands = ctx.get(commandsCtx)
        const view = ctx.get(editorViewCtx)
        const node = (schema) => schema.type(ctx)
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
          case 'bulletList': commands.call(wrapInBlockTypeCommand.key, { nodeType: node(bulletListSchema) }); break
          case 'orderedList': commands.call(wrapInBlockTypeCommand.key, { nodeType: node(orderedListSchema) }); break
          case 'taskList': commands.call(wrapInBlockTypeCommand.key, { nodeType: node(listItemSchema), attrs: { checked: false } }); break
          case 'quote': commands.call(wrapInBlockTypeCommand.key, { nodeType: node(blockquoteSchema) }); break
          case 'horizontalRule': commands.call(addBlockTypeCommand.key, { nodeType: node(hrSchema) }); break
          case 'insertTable': commands.call(insertTableCommand.key, { row: 3, col: 3 }); break
          case 'insertPlantUML': {
            const source = snippetText(templates.find(item => item.label === 'sequence diagram').template)
            const codeBlock = node(codeBlockSchema).create({ language: 'plantuml' }, view.state.schema.text(source))
            commands.call(addBlockTypeCommand.key, { nodeType: codeBlock })
            commands.call(selectTextNearPosCommand.key, { pos: view.state.selection.from })
            break
          }
          case 'addRowBefore': commands.call(addRowBeforeCommand.key); break
          case 'addRowAfter': commands.call(addRowAfterCommand.key); break
          case 'addColBefore': commands.call(addColBeforeCommand.key); break
          case 'addColAfter': commands.call(addColAfterCommand.key); break
          case 'deleteCells': commands.call(deleteSelectedCellsCommand.key); break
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
