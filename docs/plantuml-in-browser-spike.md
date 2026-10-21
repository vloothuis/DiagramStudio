# Spike: PlantUML in the browser with @plantuml/core

Question: can the official in-browser PlantUML build replace or complement the native engine? It would render in a hidden WKWebView, as Mermaid does.

Short answer: yes. Every diagram in the test set rendered, and the output matched the native engine. The browser build cannot read files, environment variables or the network. Recommendation: (b), the browser build by default and the native engine as an opt-in for local includes.

## Setup

- Package: `@plantuml/core` 1.2026.9, the latest on npm (21 October 2026). It is MIT licensed since 1.2026.6; the LICENSE file says so. It was fetched with `npm pack` into `/tmp/puml-spike`, outside the repo. No install scripts ran.
- The package has no stdlib. The stdlib bundles (`c4.min.js`, `awslib.min.js`, `awslib14.min.js`, `archimate.min.js`) were downloaded once from `plantuml.github.io/plantuml/js-plantuml/` and served locally.
- Native engine: the copy the app already downloaded, `~/Library/Application Support/DiagramStudio/engines/plantuml/1.2026.9/plantuml`. It ran as the app runs it: `--http-server:<port>:127.0.0.1`, with GET `/plantuml/svg/<encoded>`. Both engines are the same PlantUML version.
- Prototype: `Scripts/plantuml-web-spike/`, now removed; it is in the git history. `run.sh` copies the engine files into a scratch folder and compiles `main.swift` with the app's `SVGSanitizer.swift`. It then renders every case with both engines and writes SVGs, side-by-side PNGs and a report. The app is not involved.
- Page: `index.html` uses the Mermaid page's CSP plus `'wasm-unsafe-eval'`: `default-src 'none'; script-src 'self' 'wasm-unsafe-eval'; style-src 'unsafe-inline'; img-src data:; font-src data:; connect-src 'none'; base-uri 'none'; form-action 'none'`.
- `plantuml.js` is an ES module. WebKit does not load modules from `file://` URLs, whose origin is null, so the page cannot use `loadFileURL` as the Mermaid page does. The prototype serves the folder through a `WKURLSchemeHandler` (`diagramstudio-plantuml://app/`). The handler serves only files in that one folder and logs every request.
- Cases: the two PlantUML fences in `Examples/Getting Started.md` and 33 cases in `cases.txt`. These cover 19 diagram types and features, one syntax error, and 13 security probes.

Run it with:

```sh
Scripts/plantuml-web-spike/run.sh <package dir> <stdlib dir> <native plantuml>
```

## Results

All 21 diagram cases rendered with both engines. "Cold" is the first render of that source. "Warm" is the second render of the same source. Browser times come from inside the page. Native times include the loopback HTTP request.

| Case | Browser | Native | Browser cold / warm ms | Native cold / warm ms |
|---|---|---|---|---|
| Getting Started fence 1 (sequence) | ok | ok | 139 (first render of the page) / 11 | 3 / 2 |
| Getting Started fence 2 (state) | ok | ok | 84 / 15 | 132 / 27 |
| sequence | ok | ok | 25 / 10 | 4 / 2 |
| class | ok | ok | 36 / 15 | 58 / 29 |
| activity (new syntax) | ok | ok | 31 / 10 | 5 / 2 |
| component | ok | ok | 19 / 10 | 27 / 28 |
| state | ok | ok | 16 / 13 | 52 / 50 |
| use case | ok | ok | 13 / 9 | 28 / 28 |
| deployment | ok | ok | 11 / 8 | 28 / 27 |
| object | ok | ok | 12 / 7 | 29 / 27 |
| timing | ok | ok | 18 / 4 | 12 / 16 |
| mindmap | ok | ok | 8 / 3 | 2 / 1 |
| gantt | ok | ok | 34 / 12 | 6 / 2 |
| wbs | ok | ok | 6 / 2 | 2 / 1 |
| json | ok | ok | 40 / 13 | 6 / 2 |
| yaml | ok | ok | 11 / 8 | 3 / 2 |
| salt | ok | ok | 7 / 4 | 2 / 1 |
| C4 (`!include <C4/C4_Container>`) | ok | ok | 369 / 183 | 103 / 90 |
| `!theme cerulean` | ok | ok | 32 / 21 | 11 / 5 |
| AWS (`!include <awslib/...>`) | ok | ok | 51 / 14 | 74 / 29 |
| emoji and OpenIconic | ok | ok | 29 / 8 | 29 / 2 |
| syntax error | error image | HTTP 400 | 4 / 2 | 14 / 5 |

Visual check: the side-by-side PNGs of class, C4, AWS and timing show the same layout, shapes and colours. The differences are small. Text is a few pixels narrower in the browser, the letters in class circles use another font, and the native timing diagram has a little more top margin. The browser's own dark mode (`{ dark: true }`) also works.

Every SVG from both engines passed the app's `SVGSanitizer`. For browser output, the sanitizer kept 98 to 100% of the bytes. Native output keeps 95 to 100%, because the sanitizer removes its comments.

Error handling differs. The browser build reports a syntax error through the success callback, as an ordinary SVG error image. The only marker is the text `[From textarea (line N) ]`. The error callback is only for engine failures. The app would need to detect that text to show its error banner and mark the line. The error image also shows `PlantUML version $version$ / $git.commit.id$`, a build bug in the package.

## Timings and memory

| | Browser (WKWebView) | Native server |
|---|---|---|
| Start to ready | 250 to 400 ms (page and module load) | 920 to 990 ms (process start) |
| First diagram after start | 140 ms | 3 ms |
| Warm render, simple diagram | 3 to 15 ms; 4.7 ms average over 50 repeats | 1 to 30 ms |
| Warm render, C4 | 183 ms | 90 ms |
| Memory after load | 78 MB (web content process) | not measured |
| Memory after first diagram | 151 MB | |
| Memory after all cases | 370 to 480 MB; C4 alone adds about 190 MB | 175 to 194 MB |

The browser is faster from a cold start and comparable when warm. Memory is the weak point. After C4 the web content process peaked near 480 MB, and it did not drop much after 50 more renders. The native server stayed under 200 MB. A long-lived renderer page should be reloaded after heavy use, or after some number of renders.

## Sizes

| File | Raw | gzip |
|---|---|---|
| `plantuml.js` (engine) | 3.36 MB | 1.11 MB |
| `viz-global.js` (Graphviz wasm, required) | 1.45 MB | 0.60 MB |
| `emoji.js` (optional) | 1.88 MB | 0.62 MB |
| `themes.js` (needed for `!theme`) | 0.33 MB | 0.03 MB |
| `openiconic.js` (optional) | 0.05 MB | 0.01 MB |
| Package core total | 7.1 MB | 2.4 MB |
| stdlib `c4.min.js` | 0.18 MB | |
| stdlib `archimate.min.js` | 0.14 MB | |
| stdlib `awslib14.min.js` | 8.2 MB | |

The current bundled Mermaid folder is 5.5 MB. The browser engine without stdlib adds 7.1 MB to the app, which is about 2.4 MB compressed in a disk image. The full stdlib was not measured. One large library (AWS) is 8.2 MB, so it is better to ship a chosen set than all of it. For comparison, the native engine is a 142 MB download per version.

## Security findings

The browser build has no file system and makes no requests of its own. The CSP recorded no violations, and the scheme handler saw no requests outside the bundled files. The page requested only the bundled files: the engine, `themes.js`, `emoji.js`, `openiconic.js` and the stdlib bundles that a diagram names.

| Probe | Browser | Native as the app runs it |
|---|---|---|
| `!include /etc/hosts` | fails: "cannot include" | fails (HTTP 400) |
| `!include` of a readable local `.puml` file | fails: "cannot include" | works: file content used |
| `!include https://...`, `!includeurl` | fails: "cannot include" | fails for the test URL |
| `%getenv("HOME")` | empty | empty |
| `%load_json` of a local file | empty result | works: file read |
| `%load_json` of a URL | empty result | empty result |
| `%file_exists("/etc/hosts")` | false | false |
| `<img:/local/file.png>` | placeholder text `[img ...]` | works: file embedded as a data URL |
| `<img:https://...>` | placeholder text | works: image downloaded and embedded |
| `!theme x from /tmp` | fails: "Cannot load theme" | fails |
| `[[javascript:...]]` link | href emptied | href emptied |
| stdlib offline (`<C4/...>`, `<awslib/...>`) | works when the bundles ship with the app | works (built in) |

The native engine, as the app runs it today, reads any local file the user can read and embeds it in the SVG. This works through `!include`, `%load_json` and `<img:>`. It also downloads images from the network. A diagram from someone else can therefore copy a local file into an exported SVG. It can also signal to a server when the diagram is opened. The browser build removes both risks by design, not only through the CSP.

Features that need files or network:

- Local `!include`, `!include_many`, `!includesub` and `!theme ... from DIR` need files. The browser build supports them through a `PLANTUML_FILE_LOADER` callback. The host chooses which files to deliver, for example only files in the document's folder.
- `<img:...>` with a file or URL, `%load_json` and `!include` of a URL need files or network. The browser build does not support them.
- stdlib, themes, emoji and OpenIconic need bundled files, but no network.
- `%getenv` returns nothing in both engines.

## Quick Look feasibility

This was reasoned through, not tested in the extension. The Quick Look extension already runs `MermaidEngine` in its sandbox, in a hidden WKWebView. It uses the `network.client` entitlement that WebKit needs. A PlantUML page works the same way. The scheme handler reads only from the extension's bundle, so the sandbox needs no new file access. Graphviz wasm runs in the WebKit content process, which may JIT; the CSP only needs `'wasm-unsafe-eval'`. Measured start to first SVG is about 0.4 to 0.55 s. The extension waits 6 s and gives Mermaid 5 s, so a cold PlantUML render fits. Memory for one simple diagram is about 150 MB in the content process. Quick Look could then render PlantUML that the app has not cached yet. Today it shows "Open in Diagram Studio". One caution: the shared engine bundle would add 7 MB to the extension unless the extension loads it from the app's resources.

## Risks

- The package calls itself beta. TeaVM output is a single 3.4 MB minified file, which is hard to debug.
- Syntax errors come back as an ordinary SVG. The app must detect the error text, which can change between versions.
- Memory reaches several hundred MB after large stdlib diagrams. The page needs a reload policy.
- The engine loads stdlib, themes and emoji with injected script tags, which need `script-src 'self'`. `PLANTUML_STDLIB_LOADER` can deliver the data without running scripts if that is preferred.
- ES modules need a custom URL scheme instead of `file://`. `WebPagePolicy` must accept that page URL.
- Small font metric differences mean the native and browser engines give slightly different SVGs. Cache keys must include the engine.
- Dark mode differs. The browser has its own `dark` option. The native path uses the app's `reversecolor` skinparams. The app should choose one per engine.
- PNG and PDF export would go through WebKit, as Mermaid's do. They would no longer use PlantUML's own PNG and PDF output.
- Users who rely on local includes or local images would see "cannot include" until the file loader exists, or until they turn on the native engine.

## Recommendation

Option (b): use the browser build by default, and keep the native engine as an opt-in in Settings for local includes and images.

Reasons:

- All 21 diagram cases render, with the same output as the native engine, offline, including C4 and AWS.
- It cannot read files, environment variables or the network, so a diagram from someone else cannot copy local data. It needs no 142 MB download and no server process.
- Cold start is about twice as fast (0.4 to 0.55 s against 1 s).
- Quick Look can render PlantUML.
- The native engine stays for users who need `<img:>` with local files, `%load_json`, or includes that a file loader does not cover. It should then also get a security profile and a sandbox, but that is a separate task.

Option (a) is close. A `PLANTUML_FILE_LOADER` that serves `.puml` files from the document's folder covers most local includes. If that proves enough, the native engine can be removed later. Option (c) keeps the download, the server and a larger attack surface, and gives Quick Look nothing.

Rough effort for (b), about 4 to 5 days:

- A `PlantUMLWebEngine` based on `MermaidEngine`, with a URL scheme handler, timeout and reload policy, and `WebPagePolicy` support: 1 day.
- Bundle the engine, themes, emoji and a chosen stdlib set, and add a script to update them with license notes: 0.5 day.
- Error detection and line mapping, dark mode, and cache key: 1 day.
- Settings: the browser engine as default and native as opt-in. Optionally, a file loader limited to the document's folder: 0.5 to 1 day.
- PNG and PDF export through WebKit, and Quick Look wiring: 1 day.
- Tests: 0.5 to 1 day.

## Outcome

The user chose option (a). The app now renders PlantUML only with `@plantuml/core` 1.2026.9. The native engine, its download, its server and its settings are gone. A release build removes the old engine folders and settings at launch.

`PlantUMLEngine` in `DiagramStudioCore` has a hidden web view with a page served through the `diagramstudio-plantuml` scheme. The page's content security policy allows `'wasm-unsafe-eval'` and a worker from the page's own scripts, and no network. The scheme handler sends the same policy as a header, because a worker takes its policy from its script's response.

The engine runs in a module Web Worker, not on the page. This works, with three changes:

- The worker has no `document`. `worker-dom.js` gives the engine the few DOM parts it uses: elements, text, attributes, `XMLSerializer`, `DOMParser` for SVG sprites, and a canvas. Text widths come from `OffscreenCanvas.measureText`. Text heights come from `getBBox` on the page, measured once for the common fonts and sizes and sent to the worker. The output is byte for byte the same as the page's for all spike cases and the Getting Started examples. Only bitmaps differ: the worker writes them as uncompressed PNG, so a C4 diagram is about 14 KB larger.
- Themes, emoji, icons and the standard library load through `PLANTUML_STDLIB_LOADER` with `import()`, because a worker has no script tags.
- A worker's stack holds about 4,200 frames; the page's holds about 76,000. A few diagrams overflow the worker's stack, such as `<:smile:>` in a note. The page renders those with its own copy of the engine.

The worker brings two gains. A render that does not finish within 20 seconds is stopped by ending the worker, so a stuck Graphviz layout no longer needs a new page. Memory comes back by ending the worker after 50 renders: the web content process went from 497 to 569 MB after 31 renders to 25 to 30 MB after `terminate()`. The page closes after 90 seconds without renders. If the page engine was used, the page closes after 50 renders instead.

WebKit runs the timers of a hidden page late. The engine waits for `setTimeout(callback, 0)` between steps, so 31 renders on the hidden page took 112 to 169 seconds. Workers are not slowed down like this. For the page fallback, `renderer.js` runs zero-delay timers through a `MessageChannel`, which brings 31 renders down to 0.7 to 1.4 seconds. The app also sets `inactiveSchedulingPolicy` to `.none` on the web view.

There is one worker, not a pool. Renders run one at a time because the file loader serves the includes of the current document. Renders are fast enough that a pool would mostly add memory.

Measured on this machine, which was under heavy load from other work: a worker starts in about 170 ms; 31 spike cases take 1.4 to 1.6 seconds the first time and 0.7 seconds after that; a C4 diagram takes about 330 ms. In the app, an uncached diagram opens and renders in about 0.4 to 0.6 seconds including the window. When the machine was very busy, the web content process sometimes stalled for 20 to 50 seconds; the render then timed out and the next one worked.

The app recognises the error image by `[From textarea (line N) ]` and its red text, and reports the line to the editor. `PlantUMLFileLoader` serves includes from the document's folder only. The app bundles a small standard library (C4, Archimate, Azure, cloudinsight, EIP, k8s, kubernetes, DomainStory) and leaves out AWS. The prototype in `Scripts/plantuml-web-spike/` was removed. Step 2 renders PlantUML in the Quick Look extension with the same engine, as the README describes under Quick Look.
