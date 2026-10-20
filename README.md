# Diagram Studio

A native macOS diagram editor with a live preview and a Milkdown WYSIWYG editor for Markdown documents. PlantUML source uses a native monospaced text editor, while Markdown uses Milkdown with a compact native formatting toolbar. PlantUML fences render as clickable diagrams through an app-handled image URL scheme. The renderer protocol keeps future diagram engines independent of the editor.

## Run

Requirements: macOS 14+. No Java is required on Apple Silicon. On first launch, Diagram Studio downloads the latest stable official macOS native image from PlantUML's GitHub releases, verifies the published SHA-256 digest, and stores the executable in Application Support. It starts one loopback-only PlantUML server and keeps it alive while the editor window is open, so subsequent edits avoid process startup. Rendering remains local. Settings also lets you update the native engine or choose a JAR.

Build a standalone app bundle with `./build-app.sh`, then open `Diagram Studio.app`. The Milkdown web editor is bundled with the source. To rebuild its assets after changing `WebEditor`, run `./build-web-editor.sh` and commit the result. The built files are committed so that `swift build` works without Node. Git treats `milkdown.js` and `milkdown.css` as generated and hides their diffs. Run `./check-web-editor.sh` to verify that the committed bundle matches `WebEditor`. You can also launch the development build with `swift run`. It has no `Info.plist`, so use the app bundle to open files from Finder or with `open`.

Run the unit tests with `swift test`. They cover the Markdown diagram parser, PlantUML encoding, error messages and engine choice, how the PlantUML server picks a port and checks that it started, document export, the document model (file reading and writing, read errors, content types, diagram block edits, diagram selection, render scheduling, skipping renders of unchanged source, and edit tracking), how the app responds to outside file changes, and the document types in `Info.plist` without starting PlantUML or the UI.

To inspect the bundled Milkdown page in a regular browser, run `./build-web-editor.sh` and then `./serve-editor.sh`; open <http://127.0.0.1:4173/>. Set `PORT` to use a different port. This serves the same built HTML, JavaScript, and CSS used by the macOS app. The browser view shows a placeholder for PlantUML cards; the native app resolves their `diagramstudio://render/<renderer>/…` image URLs and renders each diagram locally.

Diagram Studio is a standard macOS document app. Each document opens in its own window. File > New creates a PlantUML diagram from a small starter, and File > New Markdown Document (⌥⌘N) creates an empty Markdown document. The File menu has the usual Open, Open Recent, Save, Duplicate, Rename, Move To, Revert To and Browse All Versions commands, plus Export. macOS saves your changes automatically in place, shows the edited state in the title bar, and asks about unsaved changes when you close an untitled document. When another app changes an open file, for example another editor or `git checkout`, a document without unsaved changes reloads the new contents. If you have unsaved changes, macOS asks whether to keep your version or revert to the one on disk. The window follows a file that is moved or renamed. If the file is deleted or moved to the Trash, the window stays open and offers to save it again or close it. The app opens `.puml`, `.plantuml`, `.pu`, `.iuml` and `.wsd` files as PlantUML, `.md` and `.markdown` files as Markdown, and other plain text as PlantUML. Files must be UTF-8 text; the app explains why when it cannot open a file. Saving a document under a Markdown name turns it into a Markdown document, and the reverse. Renderer choices and diagram navigation are in the Diagram menu; renderer settings are in the native Settings window. Markdown documents open in Milkdown's WYSIWYG editor, with native formatting controls integrated into the unified window toolbar. The toolbar follows the current selection and includes GFM formatting, table controls, and an Insert PlantUML button that adds a ready-to-render diagram. Each fenced `plantuml` block appears as a live diagram. Click a diagram to open its source in the adaptive native inspector while keeping the document visible; edits update the matching fence and its rendered diagram. Click elsewhere in the document or close the inspector to end the selection. The inspector is structured to host more selection-specific tools in future updates. The native PlantUML executable is preferred automatically. A local JAR plus Java remains available as a fallback in Settings, including for Intel Macs. When a JAR is set, the app uses it without downloading the native engine. Settings shows when the chosen engine or JAR is missing.

## Add another diagram engine

Implement `DiagramRenderer` in `Sources/DiagramStudio/DiagramRenderer.swift` and register an instance in `RendererRegistry`. The protocol accepts source text and returns SVG, keeping each engine isolated from the editor and preview. Then expose its ID in the diagram type picker. Mermaid can be implemented as a local JavaScript/WKWebView renderer or an external local CLI renderer.

## Current scope

- Split source editor and debounced live SVG preview
- Fit-to-pane default, actual-size and incremental zoom controls, trackpad panning and ⌘-scroll zoom
- Export diagrams as SVG, PNG or PDF, and source as `.puml`
- Native monospaced source editor for PlantUML files and focused diagram code
- Native Markdown formatting controls for paragraph styles, all heading levels, bold, italic, strikethrough, inline code, links, bullet/numbered/task lists, quotes, tables, and horizontal rules; active controls follow the current selection
- Open, save and autosave PlantUML and Markdown documents with the standard macOS document commands
- Edit and render Markdown documents with Milkdown, embedded PlantUML diagrams, and focus/edit for each diagram
- Local PlantUML execution; one-click download of the official engine with SHA-256 verification
- Renderer protocol and registry for future engines

The official prebuilt native image currently targets Apple Silicon. It is built from PlantUML's Java source with GraalVM Native Image, so it is the official full PlantUML engine packaged as a platform executable rather than a separate reimplementation. The `.app` bundle is unsigned and not notarized, so Gatekeeper may ask you to confirm opening it. Source and build script are included.
