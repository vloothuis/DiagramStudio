// Builds the theme sources, the render jobs and the gallery page.
//
//   node build.mjs jobs <out>     writes <out>/themes/* and <out>/jobs.json
//   node build.mjs gallery <out>  writes <out>/index.html from <out>/render.log
//   node build.mjs app <out>      writes the app's themes to <out>, the
//                                 Themes folder of DiagramStudioCore
import { mkdirSync, readFileSync, writeFileSync, existsSync, rmSync } from 'node:fs'
import { join } from 'node:path'
import { pathToFileURL } from 'node:url'
import { themes } from './themes.mjs'
import * as samples from './samples.mjs'

const panels = { light: '#FFFFFF', dark: '#1E1E1E' }

// MARK: PlantUML

const fontList = (theme) => theme.font

function block (selector, props, indent) {
  const lines = Object.entries(props).filter(([, v]) => v != null && v !== '').map(([k, v]) => `${indent}  ${k} ${v}`)
  return lines.length ? `${indent}${selector} {\n${lines.join('\n')}\n${indent}}` : ''
}

// The browser build of PlantUML draws no gradients: a gradient shows its
// first colour, and in some rules it fails with UnsupportedOperationException.
// So PlantUML gets the solid colour between the two.
function fillOf (fill, gradTo) { return gradTo ? mix(fill, gradTo) : fill }
function mix (a, b) {
  const n = (h) => [1, 3, 5].map((i) => parseInt(h.slice(i, i + 2), 16))
  return '#' + n(a).map((x, i) => Math.round((x + n(b)[i]) / 2).toString(16).padStart(2, '0')).join('').toUpperCase()
}

// The rules for one appearance.
function plantumlRules (theme, t, indent) {
  const kind = (name) => ({ fill: t.fill, line: t.line, text: t.fillText ?? t.text, ...(t.kinds?.[name] ?? {}) })
  const box = (name, extra = {}) => {
    const k = kind(name)
    return { BackgroundColor: fillOf(k.fill, t.gradTo), LineColor: k.line, FontColor: k.text, ...extra }
  }
  const bold = theme.bold ? 'bold' : null
  const shadow = theme.shadow ? 3 : 0
  const group = { BackgroundColor: t.groupFill, LineColor: t.groupLine, FontColor: t.muted, LineThickness: Math.max(theme.stroke * 0.75, 0.5) }
  const note = { BackgroundColor: fillOf(t.noteFill, t.noteGradTo), LineColor: t.noteLine, FontColor: t.noteText ?? t.text, RoundCorner: Math.min(theme.radius, 8), LineThickness: Math.min(theme.stroke, 1) }
  const arrow = { LineColor: t.arrow, LineThickness: theme.arrowWidth, FontColor: t.muted, FontSize: theme.fontSize - 1, FontStyle: 'normal' }
  const parts = [
    block('root', { FontName: fontList(theme), FontSize: theme.fontSize, FontColor: t.text, LineColor: t.line, LineThickness: theme.stroke, RoundCorner: theme.radius, Shadowing: shadow, HyperLinkColor: t.accent }, indent),
    // Dark mode paints a background behind class and component diagrams.
    block('document', { BackgroundColor: t.bg ?? 'transparent' }, indent),
    block('element', { BackgroundColor: fillOf(t.fill, t.gradTo), LineColor: t.line, FontColor: t.fillText ?? t.text, FontStyle: bold }, indent),
    // The diagram's title. A `title` rule outside `document` also matches
    // the shapes of component, use case and deployment diagrams, which
    // then lose their fill and outline.
    `${indent}document {`,
    block('title', { FontSize: theme.fontSize + 4, FontStyle: 'bold', FontColor: t.text, BackgroundColor: 'transparent', LineThickness: 0 }, indent + '  '),
    `${indent}}`,
    block('arrow', arrow, indent),
    block('note', note, indent),
    `${indent}sequenceDiagram {`,
    block('participant', box('participant'), indent + '  '),
    // Actor and database labels sit outside the shape, on the background.
    block('actor', { ...box('participant'), BackgroundColor: kind('participant').fill, FontColor: t.text }, indent + '  '),
    block('database', { ...box('database'), FontColor: t.text }, indent + '  '),
    block('lifeLine', { LineColor: t.groupLine, LineStyle: '4-4', BackgroundColor: kind('participant').fill }, indent + '  '),
    block('group', { ...group, BackgroundColor: 'transparent' }, indent + '  '),
    block('groupHeader', { ...group, FontColor: t.text, FontStyle: 'bold' }, indent + '  '),
    block('arrow', arrow, indent + '  '),
    block('note', note, indent + '  '),
    `${indent}}`,
    `${indent}classDiagram {`,
    block('class', box('class'), indent + '  '),
    block('arrow', arrow, indent + '  '),
    block('note', note, indent + '  '),
    `${indent}}`,
    `${indent}activityDiagram {`,
    block('activity', box('activity'), indent + '  '),
    block('diamond', { ...box('activity'), FontColor: t.fillText ?? t.text, FontStyle: 'normal' }, indent + '  '),
    block('partition', { ...group, RoundCorner: theme.radius }, indent + '  '),
    block('circle', { BackgroundColor: t.accent, LineColor: t.accent }, indent + '  '),
    block('arrow', arrow, indent + '  '),
    `${indent}}`,
    `${indent}componentDiagram {`,
    block('component', box('component'), indent + '  '),
    block('database', box('database'), indent + '  '),
    block('cloud', box('component'), indent + '  '),
    block('interface', { BackgroundColor: t.accent, LineColor: t.accent, FontColor: t.text }, indent + '  '),
    block('package', group, indent + '  '),
    block('arrow', arrow, indent + '  '),
    `${indent}}`,
  ]
  return parts.filter(Boolean).join('\n')
}

function c4Variables (theme) {
  const c = { text: '#FFFFFF', arrow: '#8E8E93', boundary: '#8E8E93', external: '#7C7C80', ...theme.c4 }
  const v = {
    PERSON_BG_COLOR: c.person, PERSON_BORDER_COLOR: c.person,
    SYSTEM_BG_COLOR: c.person, SYSTEM_BORDER_COLOR: c.person,
    CONTAINER_BG_COLOR: c.container, CONTAINER_BORDER_COLOR: c.container,
    COMPONENT_BG_COLOR: c.component ?? c.container, COMPONENT_BORDER_COLOR: c.component ?? c.container,
    EXTERNAL_PERSON_BG_COLOR: c.external, EXTERNAL_PERSON_BORDER_COLOR: c.external,
    EXTERNAL_SYSTEM_BG_COLOR: c.external, EXTERNAL_SYSTEM_BORDER_COLOR: c.external,
    EXTERNAL_CONTAINER_BG_COLOR: c.external, EXTERNAL_CONTAINER_BORDER_COLOR: c.external,
    ELEMENT_FONT_COLOR: c.text, ARROW_COLOR: c.arrow, BOUNDARY_COLOR: c.boundary,
  }
  return Object.entries(v).map(([k, value]) => `!$${k} = "${value}"`)
}

// The text to put after @startuml. One <style> block covers both
// appearances: PlantUML applies the @media rules when it renders dark.
export function plantumlTheme (theme, name = theme.name) {
  return [
    `' Diagram Studio theme: ${name}`,
    '<style>',
    plantumlRules(theme, theme.light, ''),
    '@media (prefers-color-scheme:dark) {',
    plantumlRules(theme, theme.dark, '  '),
    '}',
    '</style>',
    // Settings <style> has no property for.
    'skinparam classAttributeIconSize 0',
    // C4-PlantUML sets its colours with ?=, so values set before its
    // include win. They cannot follow the appearance: the preprocessor
    // does not know whether the render is dark.
    ...c4Variables(theme),
  ].join('\n')
}

// MARK: Mermaid

const mermaidFont = {
  'system-ui': '-apple-system, system-ui, "Helvetica Neue", sans-serif',
  'ui-monospace': 'ui-monospace, Menlo, monospace',
  'ui-rounded': 'ui-rounded, -apple-system, system-ui, sans-serif',
}

export function mermaidConfig (theme, mode) {
  const t = theme[mode]
  const dark = mode === 'dark'
  const k = (name) => ({ fill: t.fill, line: t.line, text: t.fillText ?? t.text, ...(t.kinds?.[name] ?? {}) })
  const node = k('activity')
  const actor = k('participant')
  const cls = k('class')
  const bg = t.bg ?? panels[mode]
  const v = {
    darkMode: dark,
    background: bg,
    fontFamily: mermaidFont[theme.font],
    fontSize: `${theme.fontSize + 1}px`,
    primaryColor: node.fill,
    primaryTextColor: node.text,
    primaryBorderColor: node.line,
    secondaryColor: cls.fill,
    secondaryTextColor: cls.text,
    secondaryBorderColor: cls.line,
    tertiaryColor: t.groupFill,
    tertiaryTextColor: t.text,
    tertiaryBorderColor: t.groupLine,
    mainBkg: node.fill,
    nodeBorder: node.line,
    nodeTextColor: node.text,
    clusterBkg: t.groupFill,
    clusterBorder: t.groupLine,
    titleColor: t.text,
    textColor: t.text,
    lineColor: t.arrow,
    edgeLabelBackground: bg,
    noteBkgColor: t.noteFill,
    noteBorderColor: t.noteLine,
    noteTextColor: t.noteText ?? t.text,
    actorBkg: actor.fill,
    actorBorder: actor.line,
    actorTextColor: actor.text,
    actorLineColor: t.groupLine,
    signalColor: t.arrow,
    signalTextColor: t.text,
    labelBoxBkgColor: t.groupFill,
    labelBoxBorderColor: t.groupLine,
    labelTextColor: t.text,
    loopTextColor: t.muted,
    activationBkgColor: t.groupFill,
    activationBorderColor: t.line,
    sequenceNumberColor: bg,
    classText: cls.text,
    compositeBackground: t.groupFill,
    compositeTitleBackground: t.groupFill,
    altBackground: t.groupFill,
    stateBkg: node.fill,
    stateBorder: node.line,
    transitionColor: t.arrow,
    transitionLabelColor: t.muted,
    stateLabelColor: node.text,
    specialStateColor: t.accent,
    innerEndBackground: t.accent,
    radius: theme.radius,
    strokeWidth: theme.stroke,
    useGradient: Boolean(t.gradTo),
    gradientStart: t.gradTo ? t.line : undefined,
    gradientStop: t.gradTo ? t.gradTo : undefined,
    dropShadow: theme.shadow ? (dark ? 'drop-shadow(0 2px 4px rgba(0,0,0,0.45))' : 'drop-shadow(0 2px 4px rgba(0,0,0,0.10))') : 'none',
  }
  for (const key of Object.keys(v)) if (v[key] === undefined) delete v[key]
  const config = { theme: 'base', look: theme.look, themeVariables: v }
  const css = mermaidCSS(theme, t)
  if (css) config.themeCSS = css
  return config
}

// CSS for what the theme variables do not reach in the classic look:
// corner radius, label weight, the diagram background, and class colours.
function mermaidCSS (theme, t) {
  const rules = []
  if (theme.radius) {
    const r = theme.radius
    rules.push(`.node rect, .cluster rect, rect.actor, .statediagram-state rect.basic, .statediagram-cluster rect { rx: ${r}px; ry: ${r}px; }`)
    rules.push(`.note rect, rect.note, .labelBox, rect.rect { rx: ${Math.min(r, 8)}px; ry: ${Math.min(r, 8)}px; }`)
  }
  // Labels outside filled shapes: stick figures and composite state titles.
  rules.push(`text.actor-man, text.actor-man tspan { fill: ${t.text} !important; }`)
  rules.push(`.statediagram-cluster .cluster-label .nodeLabel, .statediagram-cluster .cluster-label p { color: ${t.text} !important; }`)
  if (theme.bold) rules.push('.nodeLabel, .actor, text.actor > tspan, .classTitle, .label { font-weight: 600; }')
  if (t.bg) rules.push(`& { background-color: ${t.bg}; }`)
  const cls = t.kinds?.class
  if (cls) {
    rules.push(`g.node[id*="-classId-"] .outer-path > path:first-child { fill: ${cls.fill} !important; }`)
    rules.push(`g.node[id*="-classId-"] .outer-path > path:nth-child(2), g.node[id*="-classId-"] .divider path { stroke: ${cls.line} !important; }`)
    if (cls.text) rules.push(`g.node[id*="-classId-"] .nodeLabel, g.node[id*="-classId-"] span { color: ${cls.text} !important; fill: ${cls.text} !important; }`)
  }
  return rules.join('\n')
}

// MARK: Jobs

function jobs (out) {
  mkdirSync(join(out, 'themes'), { recursive: true })
  mkdirSync(join(out, 'renders'), { recursive: true })
  const list = []
  const add = (themeId, renderer, sample, mode, source, config) =>
    list.push({ file: `renders/${themeId}-${renderer}-${sample.id}-${mode}.svg`, renderer, source, dark: mode === 'dark', ...(config ? { config: JSON.stringify(config) } : {}) })
  // The app's current defaults, for comparison.
  for (const mode of ['light', 'dark']) {
    for (const s of samples.plantuml) add('current', 'plantuml', s, mode, `@startuml\n${s.source}\n@enduml`)
    for (const s of samples.mermaid) add('current', 'mermaid', s, mode, s.source)
  }
  for (const theme of themes) {
    const puml = plantumlTheme(theme)
    const configs = { light: mermaidConfig(theme, 'light'), dark: mermaidConfig(theme, 'dark') }
    writeFileSync(join(out, 'themes', `${theme.id}.puml`), puml + '\n')
    writeFileSync(join(out, 'themes', `${theme.id}.mermaid.json`), JSON.stringify(configs, null, 2) + '\n')
    for (const mode of ['light', 'dark']) {
      for (const s of samples.plantuml) add(theme.id, 'plantuml', s, mode, `@startuml\n${puml}\n${s.source}\n@enduml`)
      for (const s of samples.mermaid) add(theme.id, 'mermaid', s, mode, s.source, configs[mode])
    }
  }
  const only = process.env.ONLY
  const selected = only ? list.filter((j) => only.split(',').some((id) => j.file.startsWith(`renders/${id}-`))) : list
  writeFileSync(join(out, 'jobs.json'), JSON.stringify(selected))
  console.log(`${selected.length} jobs`)
}

// MARK: Gallery

const esc = (s) => String(s).replace(/&/g, '&amp;').replace(/</g, '&lt;').replace(/>/g, '&gt;').replace(/"/g, '&quot;')

function gallery (out) {
  const log = existsSync(join(out, 'render.log')) ? readFileSync(join(out, 'render.log'), 'utf8') : ''
  const errors = new Map()
  for (const line of log.split('\n')) {
    const m = /^error (\S+): (.*)$/.exec(line)
    if (m) errors.set(m[1], m[2])
  }
  const only = process.env.ONLY?.split(',')
  const all = [{ id: 'current', name: 'Current default', description: 'What the app renders today: PlantUML’s own default and dark mode, Mermaid’s default and dark themes.' }, ...themes].filter((t) => !only || only.includes(t.id))
  // The natural width of a render, so wide diagrams get a whole row.
  const widthOf = (file) => {
    try { return Number(/width="([\d.]+)"/.exec(readFileSync(join(out, file), 'utf8').slice(0, 600))?.[1] ?? 0) } catch { return 0 }
  }
  const half = (theme, renderer, sample, mode) => {
    const file = `renders/${theme.id}-${renderer}-${sample.id}-${mode}.svg`
    const error = errors.get(file)
    const body = error ? `<div class="error">${esc(error)}</div>` : `<a href="${file}"><img src="${file}" alt="${esc(`${theme.name}, ${sample.name}, ${mode}`)}"></a>`
    return `<div class="half ${mode}">${body}</div>`
  }
  const card = (theme, renderer, sample) => {
    const wide = widthOf(`renders/${theme.id}-${renderer}-${sample.id}-light.svg`) > 640
    return `<figure class="card${wide ? ' wide' : ''}"><figcaption>${esc(sample.name)}<span>Light · Dark</span></figcaption><div class="halves">${half(theme, renderer, sample, 'light')}${half(theme, renderer, sample, 'dark')}</div></figure>`
  }
  const row = (theme, renderer, list) => `
      <div class="row">
        <h3>${renderer === 'plantuml' ? 'PlantUML' : 'Mermaid'}</h3>
        <div class="grid">${list.map((s) => card(theme, renderer, s)).join('')}</div>
      </div>`
  const sections = all.map((theme) => `
    <section id="${theme.id}">
      <header>
        <h2>${esc(theme.name)}</h2>
        <p>${esc(theme.description)}</p>
        ${theme.id === 'current' ? '' : `<nav class="files"><a href="themes/${theme.id}.puml">PlantUML</a><a href="themes/${theme.id}.mermaid.json">Mermaid</a></nav>`}
      </header>
      ${row(theme, 'plantuml', samples.plantuml)}
      ${row(theme, 'mermaid', samples.mermaid)}
    </section>`).join('\n')
  const toc = all.map((t) => `<a href="#${t.id}">${esc(t.name)}</a>`).join('')
  const html = `<!doctype html>
<html lang="en">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<meta name="color-scheme" content="light dark">
<title>Diagram Studio theme mockups</title>
<style>
  :root { color-scheme: light dark; --bg: #F5F5F7; --card: #FFFFFF; --text: #1D1D1F; --muted: #6E6E73; --sep: rgba(60,60,67,0.18); --accent: AccentColor; }
  @media (prefers-color-scheme: dark) { :root { --bg: #161617; --card: #232325; --text: #F5F5F7; --muted: #98989D; --sep: rgba(235,235,245,0.14); } }
  * { box-sizing: border-box; }
  body { margin: 0; background: var(--bg); color: var(--text); font: 13px/1.45 -apple-system, system-ui, sans-serif; -webkit-font-smoothing: antialiased; }
  .top { position: sticky; top: 0; z-index: 2; padding: 14px 32px; background: color-mix(in srgb, var(--bg) 78%, transparent); backdrop-filter: saturate(180%) blur(20px); -webkit-backdrop-filter: saturate(180%) blur(20px); border-bottom: 0.5px solid var(--sep); }
  .top h1 { margin: 0 0 6px; font-size: 22px; font-weight: 700; letter-spacing: -0.01em; }
  .top nav { display: flex; flex-wrap: wrap; gap: 6px; }
  .top nav a, .files a { color: var(--text); text-decoration: none; padding: 3px 10px; border-radius: 999px; background: var(--card); border: 0.5px solid var(--sep); font-size: 12px; }
  .top nav a:hover, .files a:hover { background: var(--accent); color: AccentColorText; }
  main { padding: 8px 32px 64px; }
  section { margin: 24px 0; padding: 20px 22px 8px; background: var(--card); border-radius: 18px; border: 0.5px solid var(--sep); box-shadow: 0 1px 2px rgba(0,0,0,0.04), 0 8px 24px rgba(0,0,0,0.04); scroll-margin-top: 110px; }
  section header { display: flex; flex-wrap: wrap; align-items: baseline; gap: 4px 14px; margin-bottom: 8px; }
  .notes { color: var(--muted); } .notes h2 { color: var(--text); margin-bottom: 6px !important; } .notes code { font: 12px ui-monospace, monospace; }
  section h2 { margin: 0; font-size: 19px; font-weight: 650; }
  section header p { margin: 0; color: var(--muted); flex: 1 1 360px; }
  .files { display: flex; gap: 6px; }
  .row { margin: 10px 0 16px; }
  .row h3 { margin: 0 0 6px; font-size: 11px; font-weight: 600; letter-spacing: 0.06em; text-transform: uppercase; color: var(--muted); }
  .grid { display: grid; grid-template-columns: repeat(auto-fill, minmax(620px, 1fr)); gap: 14px; }
  .card { margin: 0; border-radius: 12px; border: 0.5px solid var(--sep); overflow: hidden; }
  .card.wide { grid-column: 1 / -1; }
  .card figcaption { display: flex; justify-content: space-between; padding: 6px 12px; font-size: 12px; font-weight: 600; border-bottom: 0.5px solid var(--sep); }
  .card figcaption span { font-weight: 400; color: var(--muted); }
  .halves { display: grid; grid-template-columns: 1fr 1fr; }
  .half { display: flex; align-items: center; justify-content: center; padding: 14px; min-height: 120px; }
  .half.light { background: ${panels.light}; }
  .half.dark { background: ${panels.dark}; }
  .half a { display: contents; }
  .half img { display: block; max-width: 100%; max-height: 460px; height: auto; }
  .error { font: 11px ui-monospace, monospace; color: #FF3B30; max-width: 260px; white-space: pre-wrap; }
</style>
</head>
<body>
<div class="top">
  <h1>Diagram Studio theme mockups</h1>
  <nav>${toc}</nav>
</div>
<main>
<section class="notes">
  <h2>How these were made</h2>
  <p>Every image was rendered by the app's bundled engines (@plantuml/core and mermaid.js) in hidden web views, as the app renders. Each PlantUML theme is one text block to insert after <code>@startuml</code>: a <code>&lt;style&gt;</code> with an <code>@media (prefers-color-scheme:dark)</code> part, which PlantUML applies in its dark mode. Each Mermaid theme is a light and a dark configuration for <code>mermaid.initialize</code>, with <code>theme: 'base'</code>.</p>
  <ul>
    <li>WebKit knows the system fonts only by their generic names: <code>system-ui</code>, <code>ui-monospace</code>, <code>ui-rounded</code>. Names such as "SF Pro Text", "SF Mono" or "New York" fall back to Times.</li>
    <li>In a Mermaid <code>%%{init}%%</code> directive, theme variables may not contain hyphens or quotes, so <code>system-ui</code> and <code>drop-shadow(…)</code> are dropped there. Through <code>mermaid.initialize</code> they work.</li>
    <li>PlantUML's browser build draws no shadows and no gradients. A gradient shows its first colour, and in some rules it fails with UnsupportedOperationException.</li>
    <li>PlantUML dark mode keeps explicit skinparam colours but turns text light, so a skinparam-only theme gets light text on light fills. The <code>@media</code> block avoids that.</li>
    <li>C4-PlantUML sets its own colours. A theme can preset them before the include, but only one set, for both appearances.</li>
  </ul>
</section>
${sections}
</main>
</body>
</html>
`
  const name = process.env.PAGE ?? 'index.html'
  writeFileSync(join(out, name), html)
  console.log(`gallery: ${join(out, name)} (${errors.size} errors)`)
}

// MARK: App

// The themes that the app offers, by the identifier that its settings store,
// with the mockup each comes from and the name the app shows. Settings in
// the app lists them in this order, followed by Classic, which has no files.
export const appThemes = [
  { id: 'softPastel', from: 'freeform', name: 'Soft Pastel' },
  { id: 'graphite', from: 'graphite', name: 'Graphite' },
  { id: 'notes', from: 'notes', name: 'Notes' },
  { id: 'glass', from: 'glass', name: 'Glass' },
  { id: 'code', from: 'xcode', name: 'Code' },
  { id: 'increasedContrast', from: 'contrast', name: 'Increased Contrast' },
  { id: 'playground', from: 'playground', name: 'Playground' },
]

// Writes <id>.puml, the text the app puts after @startuml, and
// <id>.mermaid.json, the light and dark configurations for
// mermaid.initialize.
function app (out) {
  rmSync(out, { recursive: true, force: true })
  mkdirSync(out, { recursive: true })
  for (const { id, from, name } of appThemes) {
    const theme = themes.find((t) => t.id === from)
    writeFileSync(join(out, `${id}.puml`), plantumlTheme(theme, name) + '\n')
    const configs = { light: mermaidConfig(theme, 'light'), dark: mermaidConfig(theme, 'dark') }
    writeFileSync(join(out, `${id}.mermaid.json`), JSON.stringify(configs, null, 2) + '\n')
  }
  console.log(`${appThemes.length} themes: ${out}`)
}

if (import.meta.url === pathToFileURL(process.argv[1]).href) {
  const [command, out] = process.argv.slice(2)
  if (command === 'jobs') jobs(out)
  else if (command === 'gallery') gallery(out)
  else if (command === 'app') app(out)
  else { console.error('usage: node build.mjs jobs|gallery|app <out>'); process.exit(2) }
}
