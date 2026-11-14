// Writes the third-party notices of the app to <resources>/Notices/notices.json.
// <resources> is a folder with the built Milkdown, Mermaid, PlantUML, Pandoc,
// Document and Preview folders, such as Sources/DiagramStudioCore/Resources.
//
// Each shipped file must be the app's own or come from a known source:
// - milkdown.js, milkdown.css, document-html.js and the pandoc worker.js: the
//   npm packages whose modules Vite puts in the bundle.
// - mermaid.min.js: the packages in the source map that ships with it.
// - purify.min.js and the PlantUML engine files: their npm packages.
// - the PlantUML standard library bundles: the library named in each bundle.
// - other files: the components in components.json that list them.
// Every bundled component needs a licence text. The script fails when one has
// none, or when a shipped file has no source. It reads nothing from the
// network, so the same packages always give the same file.
//
// Each notice lists the resource folders that contain the component. The app
// leaves out a notice when its folders are not in the bundle, such as Pandoc
// in the App Store build. "{sourceURL}" in a note becomes sourceURL from
// components.json: where the source code of copyleft components is published.
//
// The window shows the components in the groups of components.json, such as
// Mermaid with the packages in its bundle. A group takes the components that
// its packages name, then the other components in its folders. The script
// fails when a component is in no group. Each group lists its different
// licence texts once, without their copyright lines.
import fs from 'node:fs'
import os from 'node:os'
import path from 'node:path'
import vm from 'node:vm'
import { build } from 'vite'

const here = import.meta.dirname
const root = path.resolve(here, '..')
const modules = path.join(root, 'node_modules')
const resources = path.resolve(process.argv[2] ?? '')
if (!process.argv[2]) {
  console.error('Usage: node notices/build.js <resources folder>')
  process.exit(1)
}
const config = JSON.parse(fs.readFileSync(path.join(here, 'components.json'), 'utf8'))
const errors = []

// What each resource folder is for, as the Acknowledgements window shows it.
const uses = {
  Milkdown: 'Editors',
  Document: 'Document export',
  Mermaid: 'Mermaid diagrams',
  PlantUML: 'PlantUML diagrams',
  Pandoc: 'Word and OpenDocument export',
  Vale: 'Checks',
  Reviewers: 'Review mode',
}

// The app's own files.
const ownFiles = new Set([
  'Milkdown/index.html', 'Mermaid/index.html', 'Mermaid/renderer.js',
  'PlantUML/index.html', 'PlantUML/renderer.js', 'PlantUML/worker.js', 'PlantUML/worker-dom.js',
  'Pandoc/index.html', 'Pandoc/converter.js',
  'Preview/index.html', 'Preview/preview.js',
])

// Components by name, each with its versions and the folders that use it.
const components = new Map()
function add(name, fields, folder) {
  const component = components.get(name) ?? { name, versions: new Set(), uses: new Set(), folders: new Set(), ...fields }
  if (fields.version) component.versions.add(fields.version)
  if (folder) {
    component.uses.add(uses[folder])
    component.folders.add(folder)
  }
  components.set(name, component)
}

// The folder of an installed npm package, or null.
function packageFolder(name, version) {
  const top = path.join(modules, name)
  if (!fs.existsSync(top)) return null
  if (!version || readJSON(path.join(top, 'package.json')).version === version) return top
  // npm puts other versions in the node_modules folder of a dependent package.
  for (const candidate of fs.globSync(`**/node_modules/${name}/package.json`, { cwd: modules })) {
    if (readJSON(path.join(modules, candidate)).version === version) return path.dirname(path.join(modules, candidate))
  }
  return top
}

function readJSON(file) {
  return JSON.parse(fs.readFileSync(file, 'utf8'))
}

// Adds an npm package. The licence text comes from the package, or from
// components.json for packages without one and packages that are not
// installed because they come inside another package's bundle.
function addPackage(name, version, folder, directory = packageFolder(name, version)) {
  const override = config.packages[name] ?? {}
  const json = directory ? readJSON(path.join(directory, 'package.json')) : {}
  version ??= json.version
  const licenseText = override.licenseFile ? readLicense(override.licenseFile) : directory ? packageLicense(directory) : ''
  add(name, {
    version,
    license: override.license ?? spdx(json),
    url: override.url ?? projectURL(json),
    copyright: override.copyright ?? copyrightLines(licenseText) ?? author(json),
    note: override.note,
    licenseText,
  }, folder)
}

function packageLicense(directory) {
  const files = fs.readdirSync(directory).filter((file) => /^(licen[cs]e|copying)([-._].*)?$/i.test(file)).sort()
  return files.map((file) => fs.readFileSync(path.join(directory, file), 'utf8').replace(/\r\n?/g, '\n').replace(/^\s*\n/, '').trimEnd()).join('\n\n')
}

function readLicense(file) {
  return fs.readFileSync(path.join(here, 'licenses', file), 'utf8').replace(/\r\n?/g, '\n').replace(/^\s*\n/, '').trimEnd()
}

// The SPDX expression of a package, without the parentheses around a choice.
function spdx(json) {
  if (typeof json.license === 'string') return json.license.replace(/^\((.*)\)$/, '$1')
  if (json.license?.type) return json.license.type
  if (Array.isArray(json.licenses)) return json.licenses.map((license) => license.type ?? license).join(' OR ')
  return ''
}

function projectURL(json) {
  const repository = typeof json.repository === 'string' ? json.repository : json.repository?.url
  let url = json.homepage ?? repository ?? ''
  url = url.replace(/^git\+/, '').replace(/^git:\/\//, 'https://').replace(/\.git$/, '').replace(/#readme$/, '')
  if (/^[\w-]+\/[\w.-]+$/.test(url)) url = `https://github.com/${url}`
  if (url.startsWith('github:')) url = `https://github.com/${url.slice('github:'.length)}`
  return url
}

// The copyright lines at the start of lines in a licence text. Licence
// templates, such as "Copyright [yyyy] [name of copyright owner]", do not count.
function copyrightLines(text) {
  const lines = text.split('\n').map(copyrightLine).filter(Boolean)
  return lines.length ? [...new Set(lines)].join('\n') : null
}

// The line without comment marks when it is a copyright line, or null.
function copyrightLine(line) {
  const text = line.trim().replace(/^[*#/\s]+/, '')
  return /^(copyright\s*(\(c\)|©|\d)|\(c\)\s*(\d|copyright)|©)/i.test(text) ? text : null
}

function author(json) {
  const name = typeof json.author === 'string' ? json.author.replace(/\s*[<(].*$/, '') : json.author?.name
  return name ? `Copyright (c) ${name}` : ''
}

// The package name and version of a path inside node_modules. A path from
// a pnpm store, such as ".pnpm/d3-array@3.2.4/node_modules/d3-array", also
// gives the version.
function packageOfPath(file) {
  const names = [...file.matchAll(/node_modules\/((?:@[^/]+\/)?[^/]+)/g)]
  if (!names.length) return null
  const last = names.at(-1)
  const store = file.slice(0, last.index).match(/\.pnpm\/(?:@[^/@]+)?[^/@]*@([^/_]+)[^/]*\/$/)
  if (store) return { name: last[1], version: store[1] }
  return { name: last[1], directory: file.slice(0, last.index) + last[0] }
}

// The npm packages in a Vite bundle. Modules that tree shaking removed
// completely do not count, but style sheets do.
async function vitePackages(configFile) {
  const ids = new Set()
  const collect = {
    name: 'collect-modules',
    generateBundle(_, bundle) {
      for (const chunk of Object.values(bundle)) {
        if (chunk.type !== 'chunk') continue
        for (const [id, info] of Object.entries(chunk.modules)) {
          if (info.renderedLength > 0 || id.endsWith('.css')) ids.add(id)
        }
      }
    },
  }
  await build({
    root, configFile: path.join(root, configFile), logLevel: 'silent', plugins: [collect],
    build: { write: false, outDir: path.join(os.tmpdir(), 'diagram-studio-notices') },
  })
  return [...ids].map(packageOfPath).filter(Boolean)
}

// The npm packages in a bundle with a source map. Sources in the bundled
// files of another package, such as Mermaid's parser, come from that
// package's own source maps. Some bundles name their sources without a
// node_modules path; components.json maps those to their packages.
function sourceMapPackages(mapFile, base = path.dirname(mapFile), seen = new Set()) {
  const found = []
  const map = readJSON(mapFile)
  for (const source of map.sources) {
    const alias = Object.entries(config.sourceAliases).find(([prefix]) => source.startsWith(prefix))
    if (alias) {
      found.push(alias[1])
      continue
    }
    const known = packageOfPath(source)
    if (known) {
      found.push(known)
      continue
    }
    // A file of a sibling package of the monorepo that built the bundle,
    // such as ../../parser/dist/..., is in that installed package.
    const sibling = source.match(/^\.\.\/\.\.\/([^/]+)\/(dist\/.*)$/)
    if (sibling) {
      const owner = Object.entries(config.siblingPackages).find(([folder]) => folder === sibling[1])
      if (!owner) {
        errors.push(`${path.relative(root, mapFile)} has sources in ../../${sibling[1]}; add the package to siblingPackages in components.json.`)
        continue
      }
      found.push({ name: owner[1], directory: path.join(modules, owner[1]) })
      const nested = path.join(modules, owner[1], sibling[2]) + '.map'
      if (fs.existsSync(nested) && !seen.has(nested)) {
        seen.add(nested)
        found.push(...sourceMapPackages(nested, path.dirname(nested), seen))
      }
    }
  }
  return found
}

function addPackages(found, folder) {
  for (const { name, version, directory } of found) {
    const installed = directory && fs.existsSync(path.join(directory, 'package.json')) ? directory : undefined
    addPackage(name, version ?? (installed ? readJSON(path.join(installed, 'package.json')).version : undefined), folder, installed ?? packageFolder(name, version))
  }
}

// The standard library that a PlantUML bundle registers in PLANTUML_STDLIB_INFO.
function stdlibInfo(file) {
  const window = {}
  vm.runInNewContext(fs.readFileSync(file, 'utf8'), { window })
  return Object.values(window.PLANTUML_STDLIB_INFO ?? {})[0]
}

const shipped = fs.globSync('*/**', { cwd: resources, withFileTypes: true })
  .filter((entry) => entry.isFile() && !entry.parentPath.includes(`${path.sep}Notices`))
  .map((entry) => path.relative(resources, path.join(entry.parentPath, entry.name)).split(path.sep).join('/'))
  .sort()
const covered = new Set(ownFiles)

for (const [file, configFile] of [['Milkdown/milkdown.js', 'vite.config.js'], ['Document/document-html.js', 'vite.document.config.js'], ['Pandoc/worker.js', 'vite.pandoc.config.js']]) {
  if (!shipped.includes(file)) continue
  addPackages(await vitePackages(configFile), file.split('/')[0])
  covered.add(file)
  if (file === 'Milkdown/milkdown.js') covered.add('Milkdown/milkdown.css')
}
if (shipped.includes('Mermaid/mermaid.min.js')) {
  addPackage('mermaid', undefined, 'Mermaid')
  addPackages(sourceMapPackages(path.join(modules, 'mermaid/dist/mermaid.min.js.map')), 'Mermaid')
  covered.add('Mermaid/mermaid.min.js')
}
if (shipped.includes('Mermaid/purify.min.js')) {
  addPackage('dompurify', undefined, 'Mermaid')
  covered.add('Mermaid/purify.min.js')
}
for (const file of ['plantuml.js', 'viz-global.js', 'themes.js', 'emoji.js', 'openiconic.js']) {
  if (!shipped.includes(`PlantUML/${file}`)) continue
  addPackage('@plantuml/core', undefined, 'PlantUML')
  covered.add(`PlantUML/${file}`)
}
for (const file of shipped.filter((file) => /^PlantUML\/[^/]+\.min\.js$/.test(file))) {
  const info = stdlibInfo(path.join(resources, file))
  const library = info && config.stdlib[info.name.toLowerCase()]
  if (!library) {
    errors.push(`${file} has no entry in stdlib in components.json.`)
    continue
  }
  add(library.name, {
    version: info.version,
    license: library.license,
    url: library.url ?? info.source,
    copyright: library.copyright ?? copyrightLines(readLicense(library.licenseFile)) ?? '',
    note: library.note,
    licenseText: readLicense(library.licenseFile),
  }, 'PlantUML')
  covered.add(file)
}
// A component can also be a program outside the resources, such as
// Helpers/dot, which `program` names relative to the app's Contents folder,
// or a program that the app downloads, with `bundled: false`, or a Swift
// package that is compiled into the app, with `linked: true`. None has
// files in the resources, so `use` names the resource folder whose use they
// share: the window lists them only when that folder ships, or always for
// a linked package. The app also checks that `program` is in the bundle.
for (const component of config.components) {
  const files = (component.files ?? []).filter((file) => shipped.includes(file))
  if (component.bundled !== false && !component.program && !component.linked && !files.length) continue
  for (const file of files) covered.add(file)
  add(component.name, {
    version: component.version,
    license: component.license,
    url: component.url,
    copyright: component.copyright ?? (component.licenseFile && copyrightLines(readLicense(component.licenseFile))) ?? '',
    note: component.note,
    bundled: component.bundled,
    program: component.program,
    licenseText: component.licenseFile ? readLicense(component.licenseFile) : '',
  }, null)
  if (component.use) {
    components.get(component.name).uses.add(uses[component.use])
    components.get(component.name).folders.add(component.use)
  }
  for (const file of files) {
    components.get(component.name).uses.add(uses[file.split('/')[0]])
    components.get(component.name).folders.add(file.split('/')[0])
  }
}

// The diagram themes are the app's own, built by Scripts/theme-mockups, and
// so are the scripts and checkers of the Scripts menu, the built-in Vale
// style with Vale's output template and sandbox profile, the assistant's
// prompts and starter reviewers, and the sandbox profile of the native PlantUML engine.
const isOwn = (file) => file.startsWith('Themes/') || file.startsWith('Scripts/') || file.startsWith('Vale/') || file.startsWith('Assistant/') || file.startsWith('Reviewers/') || file === 'PlantUMLNative/plantuml-native.sb'
for (const file of shipped.filter((file) => !covered.has(file) && !isOwn(file))) {
  errors.push(`${file} has no known source. Add it to notices/build.js or to a component in notices/components.json.`)
}
const notices = [...components.values()].map((component) => ({
  name: component.name,
  version: [...component.versions].sort((a, b) => a.localeCompare(b, 'en', { numeric: true })).join(', '),
  license: component.license,
  copyright: component.copyright,
  url: component.url,
  usedIn: [...component.uses].sort(),
  folders: [...component.folders].sort(),
  ...(component.note ? { note: component.note.replaceAll('{sourceURL}', config.sourceURL) } : {}),
  bundled: component.bundled !== false,
  ...(component.program ? { program: component.program } : {}),
  group: groupOf(component.name, [...component.folders])?.name,
  licenseText: component.licenseText,
})).sort((a, b) => sortKey(a.name).localeCompare(sortKey(b.name), 'en') || a.name.localeCompare(b.name, 'en'))
const groups = config.groups.map((group) => {
  const members = notices.filter((notice) => notice.group === group.name)
  const main = members.find((notice) => notice.name === group.main)
  if (group.main && members.length && !main) errors.push(`The group ${group.name} names ${group.main}, which it does not contain.`)
  return {
    name: group.name,
    summary: group.summary,
    ...(main ? { main: main.name } : {}),
    url: group.url ?? main?.url ?? '',
    components: members.map((notice) => notice.name),
    licenses: licenseTexts(members),
  }
}).filter((group) => group.components.length)
for (const notice of notices) {
  if (!notice.group) errors.push(`${notice.name} is in no group. Add it to a group in notices/components.json.`)
  if (!notice.bundled) continue
  if (!notice.licenseText) errors.push(`${notice.name} ${notice.version} has no licence text. Add a licence file to notices/licenses and to packages in components.json.`)
  if (!notice.license) errors.push(`${notice.name} ${notice.version} has no licence name. Add it to packages in components.json.`)
}
if (!/^https:\/\//.test(config.sourceURL ?? '')) errors.push('Set sourceURL in notices/components.json.')
if (errors.length) {
  for (const error of errors) console.error(error)
  process.exit(1)
}

function sortKey(name) {
  return name.replace(/^@/, '').toLowerCase()
}

// The group of a component: the first group whose packages name it, such as
// "@codemirror/*", or else the first group with one of its folders.
function groupOf(name, folders) {
  const named = (pattern) => pattern.endsWith('*') ? name.startsWith(pattern.slice(0, -1)) : name === pattern
  return config.groups.find((group) => (group.packages ?? []).some(named))
    ?? config.groups.find((group) => (group.folders ?? []).some((folder) => folders.includes(folder)))
}

// The different licence texts of a group, each once, with the components
// that use it, most used first. Texts that differ only in their copyright
// lines, a title such as "(The MIT License)", quote marks, case and white
// space are the same. The window lists the copyright lines of the
// components apart, so the text leaves them out.
function licenseTexts(members) {
  const texts = new Map()
  for (const notice of members) {
    if (!notice.licenseText) continue
    const text = notice.licenseText.split('\n').filter((line) => !copyrightLine(line)).join('\n').replace(/\n{3,}/g, '\n\n').replace(/^\s*\n/, '').trimEnd()
    const key = text.replace(/^\(?(the )?[\w.-]+ licen[cs]e( \([\w.-]+\))?\)?\s*\n/i, '')
      .replace(/all rights reserved\.?/gi, '').replace(/['"`“”‘’]/g, '"').replace(/\s+/g, ' ').trim().toLowerCase()
    const entry = texts.get(key) ?? { licenses: new Set(), components: [], text }
    entry.licenses.add(notice.license)
    entry.components.push(notice.name)
    texts.set(key, entry)
  }
  return [...texts.values()]
    .sort((a, b) => b.components.length - a.components.length)
    .map(({ licenses, components, text }) => ({ license: [...licenses].sort().join(', '), components, text }))
}

fs.mkdirSync(path.join(resources, 'Notices'), { recursive: true })
fs.writeFileSync(path.join(resources, 'Notices', 'notices.json'), JSON.stringify({ groups, components: notices }, null, 1) + '\n')
console.log(`Wrote the notices of ${notices.length} components.`)
if (new URL(config.sourceURL).hostname.endsWith('.invalid')) {
  console.warn(`sourceURL in notices/components.json is a placeholder: ${config.sourceURL}`)
}
