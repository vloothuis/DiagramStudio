// PlantUML completions and snippets for the source editor. Each list below
// holds plain data, so a new keyword, skin parameter, theme or template is one
// more entry. Templates and keyword snippets use CodeMirror's snippet syntax:
// `${name}` is a field that Tab moves to, and fields with the same name are
// edited together.
import { snippetCompletion } from '@codemirror/autocomplete'

// Diagram templates. `start` is the tag of the diagram type, as in `@startuml`.
export const templates = [
  { label: 'sequence diagram', start: 'uml', template: '@startuml\n${Alice} -> ${Bob}: ${Hello}\n${Bob} --> ${Alice}: ${Hi there}\n@enduml' },
  { label: 'class diagram', start: 'uml', template: '@startuml\nclass ${Animal} {\n\t${name: String}\n\t${move()}\n}\nclass ${Dog}\n${Animal} <|-- ${Dog}\n@enduml' },
  { label: 'component diagram', start: 'uml', template: '@startuml\n[${Web App}] as ${web}\n[${API}] as ${api}\ndatabase "${Database}" as ${db}\n${web} --> ${api}: ${HTTPS}\n${api} --> ${db}\n@enduml' },
  { label: 'activity diagram', start: 'uml', template: '@startuml\nstart\n:${Receive order};\nif (${In stock?}) then (yes)\n\t:${Ship order};\nelse (no)\n\t:${Order from supplier};\nendif\nstop\n@enduml' },
  { label: 'state diagram', start: 'uml', template: '@startuml\n[*] --> ${Idle}\n${Idle} --> ${Running}: ${start}\n${Running} --> ${Idle}: ${stop}\n${Running} --> [*]\n@enduml' },
  { label: 'use case diagram', start: 'uml', template: '@startuml\nleft to right direction\nactor ${User} as ${user}\nrectangle ${System} {\n\tusecase "${Log in}" as ${login}\n\tusecase "${Search}" as ${search}\n}\n${user} --> ${login}\n${user} --> ${search}\n@enduml' },
  { label: 'mind map', start: 'mindmap', template: '@startmindmap\n* ${Topic}\n** ${Idea}\n*** ${Detail}\n** ${Another idea}\n@endmindmap' },
  { label: 'gantt chart', start: 'gantt', template: '@startgantt\nProject starts ${2026-01-05}\n[${Design}] requires ${10 days}\n[${Build}] requires ${15 days}\n[${Build}] starts at [${Design}]\'s end\n@endgantt' },
]

// Keywords at the start of a line in any diagram: [label, snippet, detail].
// A label without a snippet inserts itself.
const commonKeywords = [
  ['@startuml', '@startuml\n${}\n@enduml', 'diagram'],
  ['@enduml'],
  ['!include', '!include ${file.puml}', 'include a file'],
  ['!theme', '!theme ', 'apply a theme'],
  ['!pragma', '!pragma ${layout smetana}'],
  ['!define', '!define ${NAME} ${value}'],
  ['skinparam', 'skinparam ', 'style setting'],
  ['title', 'title ${Title}'],
  ['caption', 'caption ${Caption}'],
  ['header', 'header ${Header}'],
  ['footer', 'footer ${Footer}'],
  ['legend', 'legend ${right}\n\t${Legend}\nendlegend'],
]

// Keywords at the start of a line in `@startuml` diagrams.
const umlKeywords = [
  ['participant', 'participant ${Name}'],
  ['actor', 'actor ${Name}'],
  ['boundary', 'boundary ${Name}'],
  ['control', 'control ${Name}'],
  ['entity', 'entity ${Name}'],
  ['database', 'database ${Name}'],
  ['collections', 'collections ${Name}'],
  ['queue', 'queue ${Name}'],
  ['class', 'class ${Name} {\n\t${}\n}'],
  ['abstract class', 'abstract class ${Name} {\n\t${}\n}'],
  ['interface', 'interface ${Name} {\n\t${}\n}'],
  ['enum', 'enum ${Name} {\n\t${VALUE}\n}'],
  ['object', 'object ${Name}'],
  ['component', 'component ${Name}'],
  ['node', 'node ${Name}'],
  ['package', 'package ${Name} {\n\t${}\n}'],
  ['namespace', 'namespace ${Name} {\n\t${}\n}'],
  ['folder', 'folder ${Name} {\n\t${}\n}'],
  ['frame', 'frame ${Name} {\n\t${}\n}'],
  ['cloud', 'cloud ${Name} {\n\t${}\n}'],
  ['rectangle', 'rectangle ${Name} {\n\t${}\n}'],
  ['usecase', 'usecase "${Use case}" as ${UC1}'],
  ['state', 'state ${Name} {\n\t${}\n}'],
  ['note', 'note ${right} of ${Name}\n\t${Note}\nend note', 'note block'],
  ['note over', 'note over ${Name}: ${Note}'],
  ['alt', 'alt ${condition}\n\t${}\nelse ${otherwise}\n\t${}\nend', 'alt / else / end'],
  ['else', 'else ${condition}'],
  ['opt', 'opt ${condition}\n\t${}\nend'],
  ['loop', 'loop ${condition}\n\t${}\nend'],
  ['par', 'par\n\t${}\nelse\n\t${}\nend'],
  ['break', 'break ${condition}\n\t${}\nend'],
  ['critical', 'critical ${condition}\n\t${}\nend'],
  ['group', 'group ${label}\n\t${}\nend'],
  ['end'],
  ['box', 'box "${label}"\n\t${}\nend box'],
  ['ref over', 'ref over ${Name}: ${reference}'],
  ['activate', 'activate ${Name}'],
  ['deactivate', 'deactivate ${Name}'],
  ['destroy', 'destroy ${Name}'],
  ['return', 'return ${message}'],
  ['autonumber'],
  ['newpage', 'newpage ${title}'],
  ['hide footbox'],
  ['left to right direction'],
  ['top to bottom direction'],
  ['start'],
  ['stop'],
  ['if', 'if (${condition}) then (${yes})\n\t${}\nelse (${no})\n\t${}\nendif', 'if / else / endif'],
  ['elseif', 'elseif (${condition}) then (${yes})'],
  ['endif'],
  ['while', 'while (${condition}) is (${yes})\n\t${}\nendwhile (${no})', 'while / endwhile'],
  ['repeat', 'repeat\n\t${}\nrepeat while (${condition})', 'repeat / repeat while'],
  ['fork', 'fork\n\t${}\nfork again\n\t${}\nend fork', 'fork / fork again / end fork'],
  ['switch', 'switch (${test})\ncase (${value})\n\t${}\nendswitch', 'switch / case / endswitch'],
  ['partition', 'partition ${Name} {\n\t${}\n}'],
]

// Words that commonly follow the first word of a line.
const followers = {
  note: ['left of', 'right of', 'over', 'top of', 'bottom of', 'as'],
  hide: ['footbox', 'empty members', 'empty methods', 'empty fields', 'circle', 'stereotype', 'unlinked'],
  show: ['footbox', 'members', 'methods', 'fields', 'circle', 'stereotype'],
  autonumber: ['stop', 'resume'],
}

// Keywords that declare an element.
const elements = ['participant', 'actor', 'boundary', 'control', 'entity', 'database', 'collections', 'queue', 'class', 'abstract', 'interface', 'enum', 'annotation', 'object', 'component', 'node', 'package', 'namespace', 'folder', 'frame', 'cloud', 'rectangle', 'usecase', 'state', 'artifact', 'card', 'storage', 'agent', 'file', 'person', 'struct', 'protocol', 'exception', 'map', 'json']

// Keywords whose next word names something new or is free text, so no names
// are offered there.
const declarations = [...elements, 'title', 'caption', 'header', 'footer', 'legend', 'group', 'alt', 'else', 'opt', 'loop', 'par', 'break', 'critical', 'partition', 'box', 'as']

export const arrows = [
  ['->', 'message or association'],
  ['-->', 'reply or dependency'],
  ['->>', 'asynchronous message'],
  ['->x', 'lost message'],
  ['<-', 'message to the left'],
  ['<->', 'two-way'],
  ['..>', 'dependency'],
  ['--|>', 'inheritance'],
  ['..|>', 'implementation'],
  ['--*', 'composition'],
  ['--o', 'aggregation'],
  ['--', 'link'],
  ['..', 'dotted link'],
  ['-up->', 'arrow pointing up'],
  ['-down->', 'arrow pointing down'],
  ['-left->', 'arrow pointing left'],
  ['-right->', 'arrow pointing right'],
]

// The common skin parameters; PlantUML has several hundred.
export const skinparams = [
  'backgroundColor', 'handwritten', 'monochrome', 'shadowing', 'dpi', 'linetype', 'nodesep', 'ranksep', 'padding',
  'roundCorner', 'wrapWidth', 'maxMessageSize', 'defaultFontName', 'defaultFontSize', 'defaultFontColor',
  'defaultTextAlignment', 'ArrowColor', 'ArrowThickness', 'ArrowFontSize', 'ArrowFontColor', 'TitleFontSize',
  'TitleFontColor', 'NoteBackgroundColor', 'NoteBorderColor', 'NoteFontColor', 'LegendBackgroundColor',
  'responseMessageBelowArrow', 'sequenceMessageAlign', 'sequenceArrowThickness', 'ParticipantPadding', 'BoxPadding',
  'ParticipantBackgroundColor', 'ParticipantBorderColor', 'ParticipantFontColor', 'ActorBackgroundColor',
  'ActorBorderColor', 'ActorStyle', 'LifeLineBorderColor', 'LifeLineBackgroundColor', 'SequenceGroupBackgroundColor',
  'SequenceBoxBackgroundColor', 'ClassBackgroundColor', 'ClassBorderColor', 'ClassFontColor', 'ClassAttributeIconSize',
  'groupInheritance', 'minClassWidth', 'ComponentStyle', 'ComponentBackgroundColor', 'ComponentBorderColor',
  'PackageStyle', 'PackageBackgroundColor', 'PackageBorderColor', 'DatabaseBackgroundColor', 'NodeBackgroundColor',
  'ActivityBackgroundColor', 'ActivityBorderColor', 'ActivityDiamondBackgroundColor', 'PartitionBackgroundColor',
  'StateBackgroundColor', 'StateBorderColor', 'UsecaseBackgroundColor', 'UsecaseBorderColor', 'HyperlinkColor',
  'svgLinkTarget', 'style',
]

// The themes in PlantUML's standard library.
export const themes = [
  '_none_', 'amiga', 'aws-orange', 'black-knight', 'bluegray', 'blueprint', 'carbon-gray', 'cerulean',
  'cerulean-outline', 'cloudscape-design', 'crt-amber', 'crt-green', 'cyborg', 'cyborg-outline', 'hacker',
  'lightgray', 'mars', 'materia', 'materia-outline', 'metal', 'mimeograph', 'minty', 'mono', 'plain',
  'reddress-darkblue', 'reddress-darkgreen', 'reddress-darkorange', 'reddress-darkred', 'reddress-lightblue',
  'reddress-lightgreen', 'reddress-lightorange', 'reddress-lightred', 'sandstone', 'silver', 'sketchy',
  'sketchy-outline', 'spacelab', 'spacelab-white', 'sunlust', 'superhero', 'superhero-outline', 'toy', 'united',
  'vibrant',
]

// The text a template inserts with its fields filled with their names.
export function snippetText(template) {
  return template.replace(/[#$]\{(?:(\d+)(?::([^{}]*))?|((?:\\[{}]|[^{}])*))\}/g, (_, _seq, named, name) => named || name || '')
}

const name = String.raw`(?:"([\w.]+)"|([A-Za-z_][\w.]*))`
const declarationPattern = new RegExp(String.raw`^\s*(?:${elements.join('|')})(?:\s+class)?\s+(?:${name}|"[^"]*"|\[[^\]]*\]|\([^)]*\))(?:\s+as\s+${name})?`, 'i')
const aliasPattern = new RegExp(String.raw`^\s*(?:"[^"]*"|\[[^\]]*\]|\([^)]*\))\s+as\s+${name}`)
const arrowPattern = /^\s*([A-Za-z_][\w.]*)\s*(?:"[^"]*"\s*)?(?:<<?|<\||[*ox}](?=[-.]))?[-.=]+(?:\[[^\]]*\])?(?:(?:left|right|up|down|l|r|u|d)[-.]+)?(?:>>?|\|>|\\\\?|\/\/?|[*ox{](?=\s))?\s*(?:"[^"]*"\s*)?([A-Za-z_][\w.]*)/

// Names declared in PlantUML source: participants, classes and other elements,
// their aliases defined with `as`, and the names used on both ends of an arrow.
export function declaredIdentifiers(source) {
  const names = new Set()
  const add = (...values) => { for (const value of values) if (value) names.add(value) }
  for (const line of source.split(/\r?\n/)) {
    if (/^\s*'/.test(line)) continue
    let match
    if ((match = declarationPattern.exec(line))) add(match[1], match[2], match[3], match[4])
    else if ((match = aliasPattern.exec(line))) add(match[1], match[2])
    else if ((match = arrowPattern.exec(line))) add(match[1], match[2])
  }
  for (const keyword of declarations) names.delete(keyword)
  return [...names]
}

// The diagram type of a document, such as `uml` for `@startuml`, or null.
export function diagramStart(source) {
  return /^\s*@start(\w+)/m.exec(source)?.[1].toLowerCase() ?? null
}

// Whether a document has no content apart from `@start` and `@end` lines.
export function isNearlyEmpty(source) {
  return source.split(/\r?\n/).every(line => /^\s*(?:@(?:start|end)\w*)?\s*$/.test(line))
}

// The names in the document without the word being typed, so that the word
// does not complete itself.
function identifierOptions(state, from, to) {
  return declaredIdentifiers(state.sliceDoc(0, from) + state.sliceDoc(to)).map(label => ({ label, type: 'variable' }))
}

const keywordOption = ([label, template, detail]) => {
  const reopen = template?.endsWith(' ')
  if (!template || reopen) return { label, apply: template ?? label, detail, type: 'keyword', reopen }
  return snippetCompletion(template, { label, detail, type: 'keyword' })
}
const commonOptions = commonKeywords.map(keywordOption)
const umlOptions = umlKeywords.map(keywordOption)
const skinparamOptions = skinparams.map(label => ({ label, type: 'property' }))
const themeOptions = themes.map(label => ({ label, type: 'constant' }))
const arrowOptions = arrows.map(([label, detail]) => ({ label, detail, type: 'operator' }))

// A template in a document without content replaces the document. In other
// documents of the same diagram type it inserts the lines between `@start`
// and `@end`.
function templateOptions(state, word) {
  const source = state.sliceDoc(0, word.from) + state.sliceDoc(word.to)
  const empty = isNearlyEmpty(source)
  const start = diagramStart(source)
  return templates.filter(item => empty || item.start === start).map(item => {
    const body = empty ? item.template : item.template.split('\n').slice(1, -1).join('\n')
    const option = snippetCompletion(body, { label: item.label, detail: 'template', type: 'text', boost: empty ? 2 : -1 })
    return empty ? { ...option, apply: (view, completion) => option.apply(view, completion, 0, view.state.doc.length) } : option
  })
}

// The completion source. It offers nothing in comments, strings and message
// text. While typing, it also offers nothing once the word matches an option
// exactly, so Return still starts a new line; Ctrl-Space shows every option.
export function plantUMLCompletions(context) {
  const { state, pos, explicit } = context
  const line = state.doc.lineAt(pos)
  const before = line.text.slice(0, pos - line.from)
  if (/^\s*'/.test(before) || /:/.test(before) || (before.match(/"/g)?.length ?? 0) % 2 === 1) return null

  let from = pos
  let options
  let match
  // After `skinparam` and `!theme` a name is expected, so the list also opens
  // before the first letter.
  let expectsName = false
  if ((match = /^\s*skinparam\s+(\w*)$/i.exec(before))) {
    from = pos - match[1].length
    options = skinparamOptions
    expectsName = true
  } else if ((match = /^\s*!theme\s+([\w-]*)$/i.exec(before))) {
    from = pos - match[1].length
    options = themeOptions
    expectsName = true
  } else if ((match = /^\s*([@!]?[\w]*)$/.exec(before))) {
    from = pos - match[1].length
    const word = { from, to: pos }
    const start = diagramStart(state.doc.toString())
    const keywords = start === 'uml' || !start ? [...commonOptions, ...umlOptions] : commonOptions
    options = [...templateOptions(state, word), ...keywords, ...identifierOptions(state, from, pos)]
  } else if ((match = /[\s\w\])"]((?:<\|?)?[-.][-.<>|*o\\/]*)$/.exec(before)) && before.trim() !== match[1]) {
    from = pos - match[1].length
    options = arrowOptions
  } else if ((match = /(?:^|\s)(\w*)$/.exec(before))) {
    from = pos - match[1].length
    const words = before.trim().split(/\s+/)
    const previous = words.length > 1 || match[1] === '' ? words[words.length - (match[1] ? 2 : 1)].toLowerCase() : ''
    if (declarations.includes(previous)) return null
    const first = words[0].toLowerCase()
    options = [...(followers[first] ?? []).map(label => ({ label, type: 'keyword' })), ...identifierOptions(state, from, pos)]
  } else return null

  const typed = state.sliceDoc(from, pos)
  if (!explicit && ((typed === '' && !expectsName) || options.some(option => option.label.toLowerCase() === typed.toLowerCase()))) return null
  return { from, options }
}
