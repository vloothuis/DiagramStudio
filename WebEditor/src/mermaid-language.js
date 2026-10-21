// Mermaid highlighting and templates for the source editor. The highlighting
// is a simple tokenizer, like the PlantUML one in main.js; the templates use
// CodeMirror's snippet syntax, where `${name}` is a field that Tab moves to.
import { snippetCompletion } from '@codemirror/autocomplete'

export const mermaidTemplates = [
  { label: 'flowchart', template: 'flowchart TD\n\t${A}[${Start}] --> ${B}{${Decision}}\n\t${B} -->|${yes}| ${C}[${Done}]\n\t${B} -->|${no}| ${A}' },
  { label: 'sequence diagram', template: 'sequenceDiagram\n\t${Alice}->>${Bob}: ${Hello}\n\t${Bob}-->>${Alice}: ${Hi there}' },
  { label: 'class diagram', template: 'classDiagram\n\tclass ${Animal} {\n\t\t+${String name}\n\t\t+${move()}\n\t}\n\t${Animal} <|-- ${Dog}' },
  { label: 'state diagram', template: 'stateDiagram-v2\n\t[*] --> ${Idle}\n\t${Idle} --> ${Running}: ${start}\n\t${Running} --> ${Idle}: ${stop}\n\t${Running} --> [*]' },
  { label: 'entity relationship diagram', template: 'erDiagram\n\t${CUSTOMER} ||--o{ ${ORDER} : ${places}\n\t${ORDER} ||--|{ ${LINE_ITEM} : ${contains}' },
  { label: 'gantt chart', template: 'gantt\n\ttitle ${Project}\n\tdateFormat YYYY-MM-DD\n\t${Design} :${a1}, ${2026-01-05}, ${10d}\n\t${Build} :after ${a1}, ${15d}' },
  { label: 'pie chart', template: 'pie title ${Pets}\n\t"${Dogs}" : ${3}\n\t"${Cats}" : ${2}' },
  { label: 'mind map', template: 'mindmap\n\t${Topic}\n\t\t${Idea}\n\t\t\t${Detail}\n\t\t${Another idea}' },
]

const keywords = /^(?:flowchart|graph|sequenceDiagram|classDiagram|stateDiagram(?:-v2)?|erDiagram|journey|gantt|pie|quadrantChart|requirementDiagram|gitGraph|C4Context|mindmap|timeline|sankey(?:-beta)?|xychart(?:-beta)?|block(?:-beta)?|packet(?:-beta)?|kanban|architecture(?:-beta)?|radar(?:-beta)?|treemap(?:-beta)?|subgraph|end|direction|TB|TD|BT|RL|LR|participant|actor|activate|deactivate|note|over|left of|right of|loop|alt|else|opt|par|and|critical|break|rect|autonumber|class|state|section|title|dateFormat|axisFormat|excludes|click|style|classDef|linkStyle|accTitle|accDescr|showData)(?=\b|$)/

// A tokenizer for CodeMirror's StreamLanguage.
export const mermaidTokenizer = {
  startState: () => ({}),
  token(stream) {
    if (stream.eatSpace()) return null
    if (stream.match(/%%.*$/)) return 'comment'
    if (stream.match(/"(?:[^"\\]|\\.)*"/)) return 'string'
    if (stream.match(/#[0-9a-f]{3,8}\b/i) || stream.match(/\d+(?:\.\d+)?\b/)) return 'number'
    if (stream.match(/(?:<<?|[ox*]?)(?:-{2,}|={2,}|-\.+-|~{3})(?:>>?|[ox*]|\|>)?|-+>>?|--[x)]|\|\|--[o|]\{|\}[o|]--\|\||<\|--|\.\.>|\*--|o--/)) return 'operator'
    if (stream.match(keywords)) return 'keyword'
    // A hyphen joins words in names, but not the start of an arrow.
    if (stream.match(/[A-Za-z_]\w*(?:-\w+)*/)) return 'variableName'
    stream.next()
    return null
  },
}

// Offers the templates in a document without content. A template replaces
// the document. While typing, it offers nothing once the word is a template's
// name, so Return still starts a new line.
export function mermaidCompletions(context) {
  const { state, pos, explicit } = context
  const word = context.matchBefore(/\w*/)
  const rest = state.sliceDoc(0, word.from) + state.sliceDoc(word.to)
  if (rest.trim() !== '' || (!explicit && word.from === word.to)) return null
  if (!explicit && mermaidTemplates.some(item => item.label === word.text)) return null
  return {
    from: word.from,
    to: pos,
    options: mermaidTemplates.map(item => {
      const option = snippetCompletion(item.template, { label: item.label, detail: 'template', type: 'text' })
      return { ...option, apply: (view, completion) => option.apply(view, completion, 0, view.state.doc.length) }
    }),
  }
}
