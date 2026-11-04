# Making Diagram Studio a great Mac app

This note sums up what Mac critics value in a Mac app. It then compares Diagram Studio with that standard and plans the work to close the gaps.

## What makes a great Mac app

### The "Mac-assed Mac app"

Brent Simmons coined the term in 2020 for apps that are "unapologetically Mac". These apps are built for the Mac only. They do not try to impress with custom UI, which "often isn't very accessible". John Gruber of Daring Fireball adopted the term and named these traits:

- **Familiarity.** The app works "the Macintosh way" in large and small things. You can use it from the first click.
- **Customisation.** The user can "shape the tool into something personal".
- **Depth.** These are deep tools for professional work.
- **Craft.** The app is a careful, beautiful piece of work.

In July 2026, Gruber wrote that native, idiomatic Mac apps are coming back and that Electron's spread has stalled. He named BBEdit as an app to emulate. He criticised Apple's Journal app because, for example, its entries cannot open in their own windows.

### The good Mac citizen

A Coyote Tracks essay gives the most concrete test:

1. The standard menus appear in order: App, File, Edit, View, Window, Help. Each holds the expected items.
2. Settings opens with ⌘, in its own window.
3. The Services menu works, including from the context menu.
4. Text fields support the system's Emacs-style key bindings, custom key bindings, text replacements and the smart-quotes setting. Code editors get some leeway.
5. Icons, controls and fonts look like the Mac: SF fonts and SF Symbols.

### Apple's principles

At WWDC21, Apple named four principles for Mac apps:

- **Flexible:** the app adapts to how each person works.
- **Familiar:** standard menus and predictable windows.
- **Expansive:** the app makes good use of large and multiple displays.
- **Precise:** the app supports exact pointer and keyboard control.

### Performance

Simmons treats performance as the foundation of every decision. Speed is not a feature you add later. Low memory use and quick launch are a large part of why critics prefer native apps to Electron apps.

### Stock UI and Mac behaviour

In September 2026, Simmons argued that stock macOS UI is no longer automatically right. He dislikes Liquid Glass toolbar buttons, full-height sidebars and content that slides under the sidebar. Gruber agreed. The standard has moved from stock widgets to Mac behaviour: menus, the keyboard, documents, accessibility and system integration. Custom chrome is acceptable when it is quiet and clear.

### Checklist

| Area | What users expect |
|---|---|
| Documents | Autosave, Versions (File > Revert To), Duplicate, Rename, Move To, unlimited undo |
| State | Windows, scroll positions and selections come back after quitting and relaunching. Untitled documents are restored too. |
| Keyboard | Every command is in a menu with a standard shortcut. The app can be used without a mouse. |
| Windows | Native tabs, full screen, Split View and Stage Manager work. Each document has its own window. |
| Integration | Quick Look, Spotlight, Services, Share, drag and drop in both directions, rich clipboard, Shortcuts (App Intents), AppleScript |
| Accessibility | VoiceOver labels and order, keyboard focus, contrast, Reduce Motion |
| Appearance | Dark mode, accent colour, SF Symbols, a well-made icon |
| Performance | Fast launch, low memory use, no lag while typing |
| Finish | Help book, first-run experience, localisation, signed and notarised builds, updates |

## Where Diagram Studio stands

### Strengths

- It uses DocumentGroup and NSDocument, so autosave, Versions, Revert and the standard File menu work.
- It notices when another app changes an open file.
- The Quick Look extension previews `.puml`, `.mmd` and `.md` files. A diagram file's preview fits the diagram to the window, as Preview does with an image.
- A Spotlight import extension indexes the titles, names, labels and notes in their diagrams, and the headings of Markdown.
- It has Print and Page Setup with a print preview.
- Copy Diagram (⌥⌘C) copies a diagram as an image.
- Export covers SVG, PNG, PDF, HTML, PDF document, Word and ODT. Word and ODT use the bundled WebAssembly build of pandoc, so they need no download either.
- Settings opens in its own window.
- The Acknowledgements window groups its components by what ships, shows each licence text once per group, and reflows hard-wrapped licences. Its sidebar starts below the title bar, the arrow keys open and close groups, and the licence text is a selectable `NSTextView`.
- Diagrams render dark in dark appearance.
- Settings has diagram themes for PlantUML and Mermaid, with Soft Pastel as the default and Classic for the engines' own look. Each has a light and a dark version, and Quick Look and exports use the same theme.
- A Diagram menu holds the renderer choice.
- Render errors appear as editor diagnostics.
- It sanitises SVG and uses a content security policy. pandoc runs in a hidden web view without network access and sees only the files that an export allows.
- It caches renders.
- PlantUML and Mermaid render in bundled web views. The app needs no Java and no server process, and the renderers have no network access. PlantUML reads included files only from the document's folder. On Apple Silicon, PlantUML renders by default with PlantUML's native image, which the app downloads once and runs in a `sandbox-exec` sandbox with its own Graphviz `dot`; the web view engine renders until then, and for diagrams that include local files.

### Gaps and risks

These come from reading `DiagramStudioApp.swift`, `Info.plist` and the source tree, not from a full manual audit.

1. **Web-view editors.** CodeMirror and Milkdown run in WebKit. Critics notice this first. Phase 2 task 4 checked the system's text services: the key bindings, spelling in Dutch and English, substitutions, transformations, speech and Services work in the Markdown editor, and the source editors leave spelling and substitutions off on purpose. Still open: Writing Tools and Look Up need a check by hand on a Mac with Apple Intelligence, and Check Document Now also stops at words in code.
2. **Undo.** The web editors keep their own undo history. Undo across editor switches and after Revert needs testing.
3. **State restoration.** There is no explicit restoration of scroll position, selection, outline state or zoom.
4. **System integration.** The app has no App Intents, Services, Spotlight importer, AppleScript support or drag-out of rendered diagrams. Share appears only in a few places.
5. **Accessibility.** There is one `accessibilityLabel` in the app target. Task 14 labels the app and adds an audit.
6. **Keyboard.** Export, renderer choice and Return to Markdown Document have no shortcuts. There is no zoom (⌘+, ⌘-, ⌘0) for the preview.
7. **Toolbar.** The toolbar cannot be customised. Task 15 makes it customisable.
8. **Distribution.** The bundle identifier is `com.codex.diagramstudio` and both versions are `0`. The builds are signed ad hoc, not notarised, and there is no updater.
9. **Finish.** There is no Help book, no localisation and no About panel credits for PlantUML, Mermaid, Milkdown and CodeMirror.
10. **Commands.** Menu commands go through `NotificationCenter`. This makes it hard to know which window handles a command. Focused actions would also let App Intents call the same code.

## Plan

Each task is small enough for one branch. The order puts quick wins and foundations first.

### Phase 1: Foundations

1. **Set the app identity.** Choose a real bundle identifier for the app and the Quick Look extension. Set a version scheme and fill in the About panel with credits. *Done when* About shows a version and credits, and Quick Look still registers.
2. **Replace notification commands with focused actions.** Pass each window's actions through `FocusedValue` closures instead of `NotificationCenter` posts. *Done when* every menu command acts only on the key window, menu items disable correctly, and no `diagram*Requested` notifications remain.
3. **Audit menus and shortcuts.** Check every menu against the Human Interface Guidelines. Add View > Zoom In, Zoom Out and Actual Size for the preview. Zoom In and Zoom Out start from the scale that the preview shows. The preview page reports the scale that Fit shows, so from Fit at 37% Zoom In goes to 50%, not to 125%. Give Export a shortcut (⇧⌘E), and add shortcuts for Return to Markdown Document and renderer choice. *Done when* each command is in a menu and has a shortcut where one fits.

   Zoom and scrolling, as in Preview. The rule. Zoom In and Zoom Out go through fixed steps from 5% to 800% (`PreviewZoom.steps`); a pinch and ⌘-scroll can stop between them, and Fit can go below 5% for a very large diagram. The preview header, and the corner of an expanded diagram, show the zoom as a percentage. The preview page draws the SVG image at the zoom's width and height, so WebKit draws the vector image again and it stays sharp; WebKit's own magnification stays off, because it scales a bitmap. A zoom keeps a point in place: the pointer for a pinch, ⌘-scroll and smart zoom, and the middle of the pane for the View menu. `PreviewWebView` sends the trackpad's pinch and two-finger double tap to the page. A diagram larger than the pane scrolls in an `overflow: auto` element, whose scroll bars follow the system setting; a smaller one is centred. At Fit the pane hides its scroll bars, so scroll bars that show at all times do not take the room that Fit counted on. A drag on the empty space, or with Space held, moves the diagram with the open and closed hand; a drag on the diagram itself still drags it to other apps. The pane takes the keyboard focus, so the arrow keys and Page Up and Page Down scroll. A render after an edit keeps the zoom and the scroll position, and the app keeps the scroll position for the new pane after an error. VoiceOver announces the zoom 0.4 seconds after it stops changing. The View menu's zooms glide for 160 ms, unless Reduce Motion is on. Diagrams in the text of a Markdown document do not zoom; Expand Diagram shows one in the same preview. `Scripts/check-zoom.sh` checks this through the debug server. A real pinch, smart zoom and mouse drag cannot be sent to an app in the background, so the check calls the code that they call, and they need a check by hand.

### Phase 2: Editing feels native

4. **Make editor text behave like Cocoa text.** In CodeMirror and Milkdown, support the Emacs-style bindings (⌃A, ⌃E, ⌃K and the rest). Turn on the system spelling checker in Milkdown. Follow the smart-quotes and text-replacement settings in Markdown text. *Done when* a test checklist of system text behaviours passes in both editors.

   `swift Scripts/check-text-bindings.swift` checks the items marked (auto) in both editors. It sends key events to the bundled editor page in a WKWebView. `npm test` in `WebEditor` tests the kill ring. Check the other items by hand in the app, in the source editor of a diagram file (S) and in the Markdown editor (M).

   - [ ] (auto, S, M) ⌃A, ⌃E, ⌃B, ⌃F, ⌃N and ⌃P move the cursor as in TextEdit.
   - [ ] (auto, S, M) ⌃D and ⌃H delete forward and back. ⌃T swaps the characters around the cursor. ⌃O splits the line and keeps the cursor before the break.
   - [ ] (auto, S, M) ⌃K deletes to the end of the line, or the line break at its end. ⌃K several times in a row collects the text, and ⌃Y inserts it.
   - [ ] (auto, S, M) ⌥← and ⌥→ move by word, ⌘← and ⌘→ to the line ends, ⌘↑ and ⌘↓ to the document ends. ⌥⌫, ⌥⌦ and ⌘⌫ delete a word back, a word forward and to the line start.
   - [ ] (auto, M) With Smart Quotes and Smart Dashes on, typing `"hi" a--b` gives “hi” a—b.
   - [ ] (auto, S, M) Code gets straight quotes: the source editor, a code block and inline code.
   - [ ] (auto, M) Check Spelling While Typing is on in a new installation.
   - [ ] (M) A misspelt word gets a red underline. Right-click it for suggestions. Edit > Spelling and Grammar > Show Spelling and Grammar opens the spelling panel. Code and the source editor get no underlines.
   - [x] (auto, M) Check Document Now finds a misspelt Dutch word and a misspelt English word in one document, and passes the correct words of both. The spelling language is found for each sentence.
   - [x] (auto, S, M) The Edit menu's spelling, substitution, transformation and speech items are enabled in the Markdown editor, the source editor and the inspector. Make Upper Case changes the text in both kinds of editor.
   - [x] (auto, S, M) Services get the selected text in both editors.
   - [ ] (S, M) Look Up: force click, ⌃⌘D and the context menu item show the dictionary popover.
   - [ ] (M) Writing Tools, on a Mac with Apple Intelligence. See the checks under Text services below.
   - [ ] (M) Edit > Substitutions shows the system settings for Smart Quotes, Smart Dashes and Text Replacement. Turning one off stops it in the editor, and the choice stays after a relaunch.
   - [ ] (M) A text replacement from System Settings > Keyboard > Text Replacements, such as "omw", is replaced as you type.
   - [ ] (S, M) ⌘Z undoes ⌃K, ⌃Y and ⌃T.
   - [ ] (S) Edit > Find (⌘F), Find Next (⌘G) and Find Previous (⇧⌘G) work in the source editor. ⌘B and ⌘I still format text in the Markdown editor. (Since task 7, ⌘E is Use Selection for Find.)
   - [ ] (auto, M) ⌘B and ⌘I with no selection set the style of the text typed next, not of the word at the cursor, and ⌘B again turns it off. The toolbar shows the style. A selection change to the same cursor, as WebKit reports in a window in front, keeps the style (`WebEditor/src/typing-style.js`, tested by `npm test`).
   - [ ] (auto, S, M) ⌘E puts the selection in the find field and on the find pasteboard.

   Text services. The rule. The Markdown editor offers all of the system's text services; the source editor and the inspector offer those that do not change code by themselves. `EditorTextServices` sets Writing Tools to `.complete` for the Markdown editor's web view and `.none` for the source editors, on macOS 15 and later; WebKit's default is `.limited`, which shows results in a panel with a Replace button. A rewrite or a proofread of diagram source changes keywords and arrows and breaks the diagram, for the same reason that CodeMirror turns off spelling and autocorrect. The Markdown text has `spellcheck="true"` and `lang=""`. WebKit does not pass `lang` to `NSSpellChecker`, and with its automatic language the checker finds the language of each sentence; with `lang="en"`, VoiceOver read Dutch text with an English voice. Smart Dashes follows the user's setting, although the app's own text has no em dashes. The checks' findings are wavy lines in the colour of their severity; spelling marks are red dots that WebKit draws, and both show on the same word.

   Before this task the Markdown editor already checked spelling and followed the substitution settings, and the source editors had them off. The task added the Writing Tools behaviours, the explicit `spellcheck` and the unknown `lang`, and the checks. Writing Tools could not be tried: Apple Intelligence is not available on the Mac where this was built (`NSWritingToolsCoordinator.isWritingToolsAvailable` is false), and the Edit menu then has no Writing Tools item.

   `Scripts/check-text-services.sh` checks the attributes, the behaviours, the menu items, Check Document Now and Make Upper Case through the debug server, in all three editors. The server validates the menu for the window it names, so this works in the background. `swift Scripts/check-text-bindings.swift` checks Services and Check Spelling While Typing, and `swift test` (`EditorTextServicesTests`) the configuration, the attributes of the page and the menu items.

   Check by hand, with Apple Intelligence on:
   - Edit > Writing Tools and the context menu's Writing Tools show in the Markdown editor, and not in the source editor or the inspector.
   - Proofread a paragraph with a mistake. The fix shows in place, and the document is edited: the window shows the edited dot and the outline follows. ⌘Z undoes the change and ⌘⇧Z redoes it.
   - Rewrite a selection over two paragraphs, a list and a heading. The structure stays Markdown, and saving gives the expected text.
   - Rewrite a selection that contains a diagram. If the diagram is lost or its source changes, undo restores it; if not, set the Markdown editor to `.limited` in `EditorTextServices`.
   - Writing Tools' own Revert or Show Original puts the text back, and ⌘Z afterwards does not corrupt the document.
   - Look Up with force click and ⌃⌘D in both editors, and the spelling context menu with suggestions, Learn Spelling and Ignore Spelling. Learning a word changes the user's dictionary for all apps.

   Known limits of the text services. Check Document Now and the spelling panel also stop at misspelt words in inline code and code blocks, because WebKit checks the `spellcheck` of the editor, not of the word; the underlines while typing skip code. Grammar marks depend on the languages that macOS supports. The source editors cannot turn spelling on: Edit > Spelling and Grammar acts on the Markdown editor.

   Known limits. The editors keep their own kill ring, so ⌃K in an editor and ⌃Y in a text field, or the reverse, do not share text. In the source editor ⌥↑ and ⌥↓ move the line, as in other code editors, instead of moving to the paragraph ends. Custom bindings in `DefaultKeyBinding.dict` work in the Markdown editor where WebKit supports the command. In the source editor they work only for keys that CodeMirror does not handle.

   Diagrams in the Markdown editor act like images, as in Pages. A click or the Tab key selects a diagram as a whole, and so do the arrow keys next to it; Backspace after a diagram and Delete before it select it first. A selection that ends inside a diagram takes all of it. Delete, Cut and Select All then act on whole diagrams (`WebEditor/src/diagram-blocks.js`). An empty fence, as just after typing ```` ```plantuml ````, shows "Empty PlantUML diagram. Click to edit." instead of an error, and the cursor goes on below it. A card renders 400 ms after its source stops changing and keeps its last image until the new one has loaded. `npm test` checks the selection rules, and `swift test` that the app finds and fills an empty fence. Check by hand: type a fence and click the card, select a diagram with ⇧↓ and delete it, and type quickly in the inspector.
5. **Unify undo.** Make undo and redo work as one history across the source editor, the Markdown editor and Revert. Reflect the editors' undo state in the Edit menu titles. *Done when* undo steps match keystrokes and the document's edited state is right after each undo.

   The rule. Each editor keeps its own history, and Undo and Redo act on the editor with the keyboard focus. The window's undo manager stays empty, so WebKit's own undo steps no longer show in the Edit menu. The pages report whether they can undo and redo, and the name of the step: Typing, Paste, Cut, Delete, Replace, Replace All, Diagram Change, and in the Markdown editor the formatting, such as Bold, Italic, Paragraph Style, List or Insert Diagram. Paste, Cut, Edit > Delete and formatting are steps of their own, as in TextEdit. Before, a paste within half a second of typing joined the typing step and was named Typing, and Milkdown's paste carried no name at all. The Markdown editor now names the next change from the DOM event (`paste`, `cut`, `beforeinput` with `deleteContent`), the key (⌘B, ⌘I) or the toolbar command, and closes the history before and after it. The source editor isolates Paste, Cut and Delete in CodeMirror's history. All changes from one visit to a diagram in the inspector are one step in the Markdown editor. Text from the app (open, Revert, reload) starts a new history in every editor; before, ⌘Z after opening a Markdown file emptied the document. After an undo or redo the document compares its text with the saved file, or with its starting text when untitled, and clears the edited state when they match.

   `swift Scripts/check-undo.swift` checks this in both editors, the names Paste, Cut, Delete, Bold and Italic included, and `npm test` in `WebEditor` tests the step names and the grouping of diagram changes. Check by hand in the app: the Edit menu titles, and the close button's edited dot after undoing back to the saved text.

   Known limits. When neither editor has the focus, such as in the outline, Undo is disabled. A Markdown change from another ⌘ or ⌃ key, such as ⌃K, has no name.
6. **Restore state.** Save and restore each window's editor scroll position, selection, outline visibility, preview zoom and split position. *Done when* quitting and relaunching shows each window as it was, untitled documents included.

   The rule. Each window keeps its editor's scroll position and selection, its preview zoom and the diagram in its inspector in SwiftUI scene storage. The editor pages report their place after a short pause, and the app sends it back with the first text after a relaunch. macOS restores the frames and the documents; autosave brings back untitled documents. The untitled diagram that SwiftUI opens at launch closes again when windows come back. A file shows in one window: when the system opens a file at launch that a window already shows, for example while it restores that window, the second document closes and the first window comes forward. The app compares files by their file system identity, so another path to the file counts as the same file. This was reported after a quit and a relaunch with "Close windows when quitting an application" on; it could not be reproduced with the app in the background, so the debug server's `open` command with `duplicate` makes the second document directly. Show Outline stays a setting for all windows. `Scripts/check-restore-state.sh` checks this.

   Known limits. macOS keeps the windows only when "Close windows when quitting an application" is off, or after ⌥⌘Q. The source and preview panes have a fixed split, so there is no split position to save. The widths of the outline and the inspector are not saved per window.
7. **Add Find and Replace in the Markdown editor.** Use the standard Find bar (⌘F, ⌘G, ⌘E) if the Milkdown editor lacks it. *Done when* the Find commands work in every editor.

   The rule. Both editors share one find bar (`WebEditor/src/find-bar.js`) and the same commands: Find (⌘F), Find and Replace (⌥⌘F), Find Next (⌘G), Find Previous (⇧⌘G), Use Selection for Find (⌘E) and Jump to Selection (⌘J). The bar uses WebKit's standard controls, so it looks like a Mac find bar. The source editor shows it as CodeMirror's search panel; the Markdown editor uses `prosemirror-search`. Case is ignored by default, Whole Words is optional, and each Replace and Replace All is one undo step. The search string goes to the find pasteboard, as in other Mac apps. The Markdown editor does not search diagram fences: they show as diagrams, so a match could not be seen or selected. The inspector's source editor searches a diagram's source, and the text of rendered diagrams is not searched. ⌘E follows the Mac convention and is Use Selection for Find; inline code keeps its toolbar button and backticks. The pages handle ⌘E themselves, as they do ⌘F's bar, so it does not depend on how WebKit passes the key back to the menu; before, ⌘E did nothing in the app in front, while the debug server's path worked.

   `Scripts/check-find.sh` checks this in both editors through the debug server, and `npm test` in `WebEditor` tests the search and the find bar's logic. Check by hand in the app with the app in front: that the keys reach the menu as they do through the server, and how the bar looks in dark mode.

   Known limits. While the focus is in the find bar, Undo acts on the editor's text, not on the search field. Find does not search a selection only, and there are no regular expressions.

### Phase 3: System integration

8. **Drag out diagrams.** Let users drag a rendered diagram from the preview into other apps as PNG, PDF or SVG. Drop `.puml`, `.mmd` and `.md` files onto the window or the Dock icon to open them. *Done when* dragging into Keynote, Pages and Finder works.

   The rule. Drag the diagram in a diagram file's preview, or a rendered diagram in a Markdown document, to another app. The drag carries the same light PNG (twice the diagram's size), PDF and TIFF as Copy Image, then a promised PNG file, then the SVG. The SVG is left out when it has HTML labels, as most Mermaid diagrams do, because many apps draw those labels without text. Finder and Mail get the file. A diagram file's image is named after the document; a Markdown diagram after its title, or "Notes Diagram 2". The data renders when you press the diagram, from the render cache when it can. Dropped `.puml`, `.mmd`, `.md` and the other document files open in their own windows, on the editors and the preview too. The editors keep their own drops for text and images, but do not take the app's own diagram drags. The Dock icon opens the same files through the document types in `Info.plist`.

   The debug server's `drag` command builds a diagram's drag items on a named pasteboard and writes the promised file, and `swift test` checks the items, the file and its name. Check by hand with the app in front: drag the preview and a Markdown diagram to Finder, Keynote, Pages, Mail and TextEdit; drop a `.mmd` file on a window, on the Markdown editor and on the Dock icon; drop text and an image on the Markdown editor.

   Known limits. The file is always a PNG. A drag that starts before the render has finished offers only the file until the render is done.
9. **Add Share.** Put a Share button in the toolbar and Share items in the File menu for the document and the selected diagram. *Done when* the standard share sheet offers both.

   The rule. The Share button at the right of the toolbar and File > Share have these items: Document, Document as PDF, Document as Word, Diagram as PNG and Diagram as PDF. Each opens the standard share picker, below the Share button when it shows and otherwise below the trailing end of the toolbar. Document shares the document's file and first saves any changes. An untitled document has no file, so the item is disabled until it is saved. Document as PDF and Document as Word are for Markdown documents. An empty document reports that there is nothing to share. They export the current text as File > Export does, with `HTMLDocumentExporter` and `DocumentExporter`, to a new folder in the temporary folder, named after the document, such as fmt.pdf and fmt.docx. Document as Word needs pandoc, so the App Store build leaves it out. The diagram items share the diagram that Copy Diagram copies: the diagram file, or the selected diagram of a Markdown document. They render it light from the render cache, as Copy Image does, write it to a new folder in the temporary folder, and name it as a drag does. They are disabled when there is no diagram.

   The debug server's `share` command returns what each item would share and writes the PDF, Word and diagram files, and `swift test` checks the files, their names and when the items are available. Check by hand with the app in front: the picker from the toolbar and from File > Share, sharing to Mail, Messages and AirDrop, and the Share button in the toolbar's overflow menu of a narrow Markdown window.

   Known limits. The toolbar's Share button is a menu, so it takes two clicks. In a Markdown window the formatting buttons could push it into the overflow menu; since task 15 the default toolbar is shorter. Share Document shares the saved file, not unsaved text of an untitled document.
10. **Add App Intents for Shortcuts.** Provide intents to render a diagram file to an image, export a document to PDF or HTML, and create a new diagram from text. *Done when* the actions appear in Shortcuts and work without opening a window.

   The rule. Shortcuts offers three actions. Render Diagram takes a diagram file or diagram text, a renderer and a format (PNG, PDF or SVG), and returns a light image file, as File > Export makes it. Without a renderer, a `.mmd` or `.mermaid` file uses Mermaid and anything else PlantUML. Export Document takes a Markdown file and returns a PDF, HTML, Word or OpenDocument file; Word and OpenDocument use the bundled pandoc; the App Store build has no pandoc and does not offer them. Both run in the background without a window, and use the same renderers, sanitiser and image rules as export. When a render or export fails, the actions and the Services items give a short, general message. The detailed message can name files and quote the source, so it stays in the app. New Diagram creates an untitled PlantUML, Mermaid or Markdown document with the text and opens it; it is the only action that brings the app to the front. `DiagramStudioShortcuts` gives each action phrases for Siri and Spotlight.

   SwiftPM does not run `appintentsmetadataprocessor`, which writes the `Metadata.appintents` that Shortcuts reads. Swift Build, SwiftPM's default build engine, already makes the compiler write the intents' constant values to `.swiftconstvalues` files. `build-app.sh` passes them to the processor, which needs Xcode.

   The debug server's `intent` command runs an action with the parameters that Shortcuts would pass, and `swift test` checks the actions with stub renderers and the metadata in the built app. Check by hand: the actions in the Shortcuts app, a shortcut that renders a Finder selection, Siri and Spotlight phrases, and whether a background launch from Shortcuts opens an untitled window.

   Known limits. Export Document embeds images next to the document only when Shortcuts passes the file's location. The phrases are not localised.
11. **Add a Services provider.** Add "Render Diagram as Image" for selected PlantUML or Mermaid text, and "New Diagram from Selection". *Done when* both items show in the Services menu of other apps.

   The rule. The Services menu has three items for selected text. Render Diagram as Image replaces the selection with the image, where the app takes images. Copy Diagram as Image puts the image on the clipboard, also where the app takes only text. New Diagram from Selection opens an untitled document with the text and brings the app to the front. `DetectedDocument` finds the kind: `@start` lines make PlantUML, a Mermaid keyword on the first line makes Mermaid, a single fence is its diagram, and other fenced text or a heading makes Markdown, whose first diagram the image items render. The image is the light PNG, PDF and TIFF of Copy Image, from `ShortcutActions`. A service method must return its result, so it runs the main run loop until the render ends, for up to 55 seconds; `NSTimeout` gives the other app 60. Each item has an empty `NSRequiredContext`, so it is on by default.

   The debug server's `service` command calls an item from the run loop with text on a named pasteboard, and `swift test` checks the kinds, the items in `Info.plist` and the provider with stub renderers. Check by hand: the items in the Services menu and the context menu of TextEdit (rich and plain text), Notes, Mail and a code editor; that Render Diagram as Image replaces the selection; that Copy Diagram as Image pastes as an image; that New Diagram from Selection opens a window in front; and whether a service that launches the app opens an untitled window.

   Known limits. A failed render shows no message in most apps. Only the first diagram of a Markdown selection is rendered.
12. **Add Spotlight indexing.** Add an importer or a Core Spotlight indexer that indexes diagram titles, participants and labels. *Done when* Spotlight finds a `.puml` file by text inside its diagram.

   The rule. A Core Spotlight import extension, `DiagramStudioSpotlight.appex`, claims `com.plantuml.source`, `org.mermaid-js.mermaid` and `net.daringfireball.markdown`. For each file it sets the title, the text content and the keywords from `SpotlightMetadata` in `DiagramStudioCore`. The title is the diagram's title, or for Markdown the front matter's title or the first heading. The text content is the diagram text without arrows, brackets, colours, styles, directives and comments; Markdown keeps its text, and each fence becomes its diagram's text. The keywords are the titles, the declared and connected names, such as participants, actors, classes and nodes, and the Markdown headings. The extension reads the text line by line, renders nothing, reads only the file that Spotlight passes and only its first 4 MB, and runs in the App Sandbox without other entitlements. The kind comes from the type declarations in `Info.plist`.

   Why an extension. `CSImportExtension` replaces the deprecated `.mdimporter` plug-ins. SwiftPM builds it like the Quick Look extension, as an executable with `NSExtensionMain` as the entry point, and `build-app.sh` packages, signs and checks it. A `.mdimporter` is a CFPlugIn bundle, which SwiftPM cannot build. The types conform to `public.plain-text`, so the system's `RichText.mdimporter` already indexes their raw text, syntax included, without a title or keywords. No system importer knows PlantUML, Mermaid or Markdown headings, so the extension claims all three types; its attributes update the file's item.

   `swift test` checks the extraction and the built extension's keys and entitlements. `mdimport -m -y com.plantuml.source -u file:///…/diagram.puml` runs the extension and prints its attributes; `mdimport -t` tests only classic importers. Check by hand, after opening an installed build once: `mdimport -e` lists the extension, and Spotlight and `mdfind` find a new `.puml` file by a participant's name or a message.

   Known limits. The reading is heuristic, so unusual syntax can give odd keywords or miss a name. Comments are not indexed. `mdimport -m` does not give the sandboxed extension access to the file, so it prints attributes only for a test build with a file exception. Spotlight imports existing files again only when they change.
13. **Add AppleScript support (optional).** Add a scripting dictionary with the standard suite and an export command. *Done when* `tell application "Diagram Studio" to export document 1 as PDF` works.

### Phase 4: Accessibility and appearance

14. **Run an accessibility pass.** Label every toolbar item, outline row and preview card. Check VoiceOver reading order and keyboard focus. Give rendered diagrams a description from their title or source. Respect Reduce Motion and Increase Contrast. *Done when* the app can be used with VoiceOver and the keyboard alone, and Accessibility Inspector finds no problems.

   The rule. Every control has a label: the toolbar, the outline, the pane headers, the zoom controls, the find bar, Settings and Acknowledgements. Each outline row is one element that reads its title and its kind, such as "Heading level 2" or "Diagram, Mermaid flowchart". Each pane is a group with its header first. A rendered diagram is an image described by `DiagramDescription` in `DiagramStudioCore`: its title, its kind and its first six names, read with Spotlight's `DiagramText`. In a Markdown document a diagram card is a button with that description, and a failed card reads "could not be rendered" with its error message. Render errors and Copy Diagram are announced with `NSAccessibility.post(element:notification:.announcementRequested)`, once for each new error. The editors have roles and names: the Markdown editor is a multi-line text box, the source editor names its text "Diagram source", and the find bar is a search region. Tab indents in the editors, so ⌃Tab leaves them, as in an `NSTextView`. The web pages follow Increase Contrast and Reduce Motion through CSS media queries, and the diagrams switch to the Increased Contrast theme (see Diagram themes below); the native views follow Increase Contrast and Differentiate Without Color with borders and symbols. Settings > Editor text size scales the web editors with `WKWebView.pageZoom`, because they do not follow Dynamic Type.

   The debug server's `accessibility-audit` command walks a window's accessibility tree in the app and runs a check script in each web page. `Scripts/check-accessibility.sh` runs it on a diagram window, a Markdown window with its outline and inspector, Settings and Acknowledgements, and fails on any problem. `swift test` checks the descriptions, and `npm test` the card labels. The first audit found the outline rows without a role, the panes read out of order, the Acknowledgements details as loose labels and values, its disclosure triangles without a name, and the Markdown cards without their description after WebKit reused a cached image; these are fixed. Check by hand with VoiceOver: the reading order of each window, that VoiceOver reads and edits text in both editors, the announcements, the Rotor's headings in the Markdown editor, and Full Keyboard Access through the toolbar, outline, editors, inspector and find bar.

   Known limits. SwiftUI builds its accessibility elements only after an assistive app has asked for them, so the audit sets AppKit's private flag for that; this works on Apple silicon only. The inspector of a window in the background is not in the window's tree, so the audit checks only its web page. The audit cannot judge whether a label is good, only whether there is one.
15. **Make the toolbar customisable.** Let users rearrange the toolbar and pick from a set of items. Keep the custom chrome quiet. *Done when* View > Customize Toolbar works and the choice persists.

   The rule. The toolbar uses SwiftUI's `.toolbar(id:)` with an identifier for each item, so AppKit runs the customisation palette and saves the choice. View > Show or Hide Toolbar and Customize Toolbar come from `ToolbarCommands`; right-clicking the toolbar offers the same. Diagram files and Markdown documents have their own toolbar, saved under `DiagramStudio.diagram` and `DiagramStudio.markdown`. A diagram file shows Renderer, Export and Share; Zoom, Copy Diagram and Print wait in the palette. A Markdown document shows Text Style, Bold, Italic, Link, Bulleted List, Table, Insert Diagram, Inspector and Share; the rarer formats, separate PlantUML and Mermaid buttons, Copy Diagram, Export and Print wait in the palette. Share therefore stays in sight. The outline keeps the split view's own sidebar button. Each item is a `Label`, so it has a name in Icon and Text mode, in the palette and for VoiceOver; the pickers also get an accessibility label. The chrome is stock: the formats are standard toggle buttons, without the tinted backgrounds and borders of before. While the inspector edits a diagram, the formatting items are disabled instead of removed, so the toolbar does not jump. `DocumentToolbarItem` holds the names, symbols and default sets.

   The debug server's `toolbar` command reads a window's toolbar and changes it as the palette does. `Scripts/check-toolbar.sh` checks the defaults, the labels, Hide and Show Toolbar, that Customize Toolbar opens the palette, and that a change stays after a relaunch. `swift test` checks the item lists and labels, and `Scripts/check-accessibility.sh` audits the toolbars. Check by hand with the app in front: dragging items in the palette, the toolbar's context menu, Icon and Text in a narrow window, and the toolbar in full screen.

   Known limits. The palette has no Space or Flexible Space items. Saving a document as the other kind switches the window to the other toolbar. The palette lists the shown items before the others.
16. **Polish the icon and visuals.** Check the icon at every size, use SF Symbols throughout, follow the accent colour, and test with Liquid Glass on the current macOS. *Done when* screenshots look right in light, dark and tinted modes.

   The icon is done. Its source is `Resources/AppIcon.svg`, redrawn from the old 1254 px PNG on a 16 px grid. The bottom circle now sits exactly under the top circle, the shapes share their columns and rows, and every connector is 32 px wide. The body follows Apple's 1024 px template: an 824 px rounded square with the corner shape and shadow of the icons of macOS 26. `Resources/AppIcon-small.svg` is a simplified variant for 16 and 32 px with pixel-aligned shapes. `build-app.sh` renders every size with `Scripts/render-icon.swift`, which draws the SVG with WebKit offscreen.

   SF Symbols. Every image in the native UI is an SF Symbol: the toolbar, the outline, the status bar, the preview's zoom buttons, the empty states and, as on macOS 26, the custom menu items, which use the toolbar's symbols. Each has a name from its label or title, or is hidden from VoiceOver when the text next to it says the same. Settings and the alerts have no images; the alerts show the app icon. The app icon is the only custom image.

   The accent colour. The native UI uses the system colours. The web pages get them as CSS variables from `SystemColors.swift`, for the selection, links, checked task boxes, a selected diagram, the focus ring and the source editor's current line, and again when the colours, the appearance, the key window or the focus change. Before, Milkdown's theme drew the selection in beige, links and checked boxes in brown, and the current line in a fixed blue.

   Diagram themes. Settings > Diagram theme sits above Diagram appearance and offers Soft Pastel, Graphite, Notes, Glass, Code, Increased Contrast, Playground and Classic. The picker has a VoiceOver label and hint, and its caption says where the theme applies. The themes use only `system-ui`, `ui-monospace` and `ui-rounded`, so the diagrams use the system fonts, and they set the dark background to transparent so a dark diagram sits on the window. A diagram's own theme and styles still win. Quick Look reads the setting from the app's preferences and uses Soft Pastel when it cannot. Exports use the light version. When the system's Increase Contrast is on, every render uses Increased Contrast, also exports and Quick Look, so what you export matches what you see. The chosen theme stays stored and comes back when the system setting is off. A checkbox below the picker, on by default, turns this off. The picker shows the chosen theme, and a caption below it says when Increased Contrast replaces it. `DiagramTheme.effective` decides, with the system flag passed in, so tests do not read the real setting. The debug server's `increase-contrast` command simulates the setting for one process. Known limits: PlantUML's browser build draws no gradients or shadows, so Glass is flat there; C4 colours are the same in light and dark; Salt, Creole, Ditaa, Graphviz and math diagrams keep the Classic look; an exported SVG names the system fonts, which other systems may not have. `SVGFontFallback` reduces that last limit: every SVG that leaves the app (export, copy, drag, Shortcuts, HTML export) names "SF Pro Text", "Helvetica Neue", Helvetica and Arial, or "SF Mono", Menlo, Consolas and "DejaVu Sans Mono", after the system name, and a generic family last. The preview keeps the system name alone, and a diagram's own font is kept.

   The tinted modes. `Resources/AppIcon.icon` is an Icon Composer icon whose two layers come from `AppIcon.svg`. `build-app.sh` compiles it with `actool` into `Assets.car` for macOS 26, and keeps `AppIcon.icns` for macOS 14 and 15. In the tinted and clear appearances the connectors are at 60% so the shapes stand out.

   The debug server's `appearance` command switches the app between light and dark while windows are open, and `menus` reports each item's symbol. `swift test` checks the colour values and that the symbols exist. `Scripts/render-icon-variants.sh` renders the icon in each appearance. Check by hand: change the accent and highlight colours in System Settings > Appearance with windows open, and check the selection, links, checked task boxes and a selected diagram in the key window; set Icon & widget style to Dark, Clear and Tinted and look at the icon in the Dock, Finder and Launchpad; check the icon of a build made without Xcode.

### Phase 5: Performance and distribution

17. **Set performance budgets.** Measure cold launch, the time to the first rendered diagram, typing latency in a large document, and memory with ten windows open. Record targets and add a repeatable measurement script. *Done when* the script reports each figure and the targets are documented.

   `Scripts/measure-performance.sh` measures each figure in the debug build through the debug control server and prints it next to its target. The debug server's `performance` command gives the times, counted from the start of the process. The targets are for the debug build on a quiet machine; a release build is faster. The figures below come from one run with five launches, on a machine with a load average of about 55 on 10 cores, so they are high. Launch and first diagram show the best of five launches, with the median in brackets.

   | Figure | Target | Measured |
   |---|---|---|
   | Launch: process start to the first window | 1.0 s | 0.88 s (1.07 s) |
   | Launch with a PlantUML file to its rendered diagram | 2.0 s | 2.09 s (2.30 s) |
   | First PlantUML diagram after its window appeared | 1.0 s | 1.19 s (1.21 s) |
   | First Mermaid diagram after its window appeared | 1.0 s | 1.14 s (1.29 s) |
   | Open a 250 KB Markdown document with 20 diagrams | 3.0 s | 1.9 s |
   | Typing in that document, median / 95th percentile | 16 ms / 50 ms | 16 ms / 56 ms (worst 224 ms) |
   | Typing in a 400-line PlantUML file, median / 95th percentile | 16 ms / 50 ms | 3 ms / 4 ms |
   | Memory with one empty window | 400 MB | 264 MB |
   | Memory with ten windows | 1.5 GB | 1.54 GB |

   What the figures mean:
   - "Cold" launch here is a new process with the system's file cache warm. Emptying the cache needs root, so the script does not do it.
   - A diagram counts as rendered when the preview's model has its SVG. The first diagram of each engine also loads the engine's page and script, which is most of its time.
   - Typing sends 40 keys, one every 150 ms. Each figure runs from the time stamp of the key event, which WebKit takes from the native event, to the layout after the editor handled the key. A page in a background window draws no frames, so the figure ends with a forced layout instead of a frame. Work on the app's main thread after the key, such as reading the changed Markdown, is not in it.
   - Memory is the footprint that Activity Monitor shows, summed over the app and the helper processes that macOS counts as its own. With ten windows the app had 27 helpers, and web content took 1.2 GB of the 1.54 GB. Each window has its own web content processes for its editor and preview, so memory grows by about 140 MB a window. Sharing processes between windows is the obvious way to cut this.
   - The ten windows are the two large documents, three PlantUML and three Mermaid diagrams, and two Markdown documents with two diagrams each.

   The native PlantUML engine. `--engine native` or `--engine builtIn` sets the PlantUML engine for the launches of one run. In October 2026 both ran one after the other, with three launches each, at a load average of 9 to 15:

   | Figure | Built-in | Native |
   |---|---|---|
   | Launch with a PlantUML file to its rendered diagram | 1.84 s (1.85 s) | 1.45 s (1.51 s) |
   | First PlantUML diagram after its window appeared | 1.01 s (1.01 s) | 0.63 s (0.68 s) |
   | Typing in a 400-line PlantUML file, median / 95th percentile | 45 ms / 163 ms | 41 ms / 134 ms |
   | Memory with ten windows | 1.35 GB | 1.19 GB |

   The native figure for the first diagram includes the start of the sandboxed process, about 0.2 s. The memory figure counts the native process among the other helpers, because macOS holds the app responsible for it; the spike measured about 126 MB for it, and the app keeps one for light and one for dark diagrams. With the native engine, the hidden PlantUML web page does not load, which saves its web content process. In an earlier native run, the engine parsed each reply on the main actor, and typing in the 400-line file took 54 ms at the median; the reply is now parsed off the main actor.

   The timing tests in `CraftedTextTests` no longer use fixed limits for the readers that read the whole text. They time each crafted input at one size and at four times that size, and expect the larger one to take at most ten times as long: linear growth gives four, backtracking 16 or more. Both sizes run at the same moment, so a busy machine slows both. A pair that does not fit runs again, up to three times, and the best times count. A reader that finishes the larger text within 50 ms passes without the comparison.
18. **Sign, notarise and update.** Sign with a Developer ID and notarise in `build-app.sh`. Add Sparkle for updates. *Done when* a downloaded build opens without Gatekeeper warnings and finds updates.
   - The direct build includes pandoc under the GPL. Before the first public release, publish the folder that `Scripts/make-source-bundle.sh` writes, and set `sourceURL` in `WebEditor/notices/components.json` to its address.
   - `./build-app.sh --app-store` leaves pandoc out, with Word and OpenDocument export. An App Store build also needs the App Sandbox for the app, which it does not have yet.
19. **Write a Help book.** Cover the editors, the renderers, export, Quick Look and keyboard shortcuts. Make it searchable from the Help menu. *Done when* Help > Diagram Studio Help opens it and Help search finds its topics.

   The book is `Resources/DiagramStudio.help`, an Apple Help bundle with twelve pages: an overview, documents, the Markdown editor, the source editor, find, PlantUML and Mermaid, export and printing, copying and dragging, Quick Look and Spotlight, keyboard shortcuts, settings and accessibility, and Shortcuts and Services. The facts come from the source: the menus and their shortcuts in `DiagramStudioApp.swift`, the export and share items, the settings, the toolbar items, Milkdown's key bindings in the built `milkdown.js`, and the Quick Look notes. The Markdown keys and the menu shortcuts were checked in the debug build through the debug server. The app's `Info.plist` names the book with `CFBundleHelpBookFolder` and `CFBundleHelpBookName`. `build-app.sh` copies it into both the direct and the App Store build, builds the Spotlight search index with `hiutil -I corespotlight`, and runs `Scripts/check-help-book.sh`. That script checks the keys, the pages, the links and anchors, and that `hiutil -F` and `hiutil -A` list every topic. `AHRegisterHelpBookWithURL` registers the debug build's book without errors.

   Check by hand with the app in front: Help > Diagram Studio Help opens the overview in Help Viewer, a search in the Help menu such as "export" or "Quick Look" lists the topics, and the pages look right in light and dark mode.

   Known limits. In a Markdown document, ⌥⌘C is both Copy Diagram and Milkdown's code block key. In text the editor takes it and makes a code block; the help says so. The book is in English only.
20. **Prepare for localisation.** Move user-facing strings into a String Catalog. *Done when* the app runs with a pseudo-localisation without clipped or hard-coded text.

   The app's text is in `Resources/Localizable.xcstrings`: about 350 strings from the app, the Quick Look extension and the Shortcuts actions, with plural forms for counts such as "5 lines". `Resources/InfoPlist.xcstrings` has the document kinds and the copyright line, and `Resources/ServicesMenu.xcstrings` the Services items. Both `Info.plist` files set `CFBundleDevelopmentRegion` to `en`. Code that builds text in a `String` uses `String(localized:)`. Messages are whole sentences with placeholders, so a translation can change the word order; lists use a localised separator and "and". The source editor finds the line of a render error through the localised "Line N: " prefix. `build-app.sh` compiles the catalogs with `xcrun xcstringstool compile` into the app and the extension.

   `Scripts/check-localization.sh` builds the app with the compiler's string extraction (`-emit-localized-strings`). It fails on Swift literals that look like text for people and are not localised, on a catalog that is out of date with the code, and on document kinds or Services items without a string. Debug builds get the pseudo-language `en-XA` from `Scripts/pseudo-localize.swift`: accented, a third longer and in brackets. `Scripts/check-pseudo-localization.sh` runs the debug app in it in the background and reads the menu bar and the accessibility tree of a diagram window, a Markdown window, Settings and Acknowledgements through the debug server. It fails when any of them shows the English text of a catalog string. The new debug command `menus` lists the menu bar. Screenshots of these windows in `en-XA` showed no cut-off text and no English text of the app's own; the toolbar's menus now have their own VoiceOver names, which before came from the symbol.

   Check by hand with the app in front, launched with `-AppleLanguages '(en-XA)'`: the Export, Share, Table and Insert Diagram menus, the inspector, Page Setup and the print panel's Diagram Studio options, the alerts (Add Link, a file deleted outside the app, a file that is not UTF-8), and the Shortcuts actions in the Shortcuts app. Services in another app, Finder's Kind column and Quick Look also need a look; they take the system's language rather than `-AppleLanguages`.

   Known limits. The text inside the web editors (Milkdown, CodeMirror and their find bar) and the error messages of PlantUML, Mermaid and pandoc stay English. So do the Siri phrases, the component descriptions in Acknowledgements and the Help book. The literal check misses single lowercase words. Text that macOS supplies, such as the Edit menu and the document title "Untitled", is English in `en-XA` and is translated by macOS in real languages.
21. **Make an App Store build.** Run the app in the App Sandbox, with minimal entitlements. Use security-scoped bookmarks so that `!include` can read the document's folder once the user grants access. *Done when* `./build-app.sh --app-store` produces a sandboxed app that passes App Store validation.

## Future

These ideas come after the plan. They are not scheduled yet.

### Publishing to other services

- Define an internal `Publisher` protocol with these steps: configure, authenticate, publish and update. Build two or three publishers on it before making it public.
- Start with one-way publishing to Google Docs. Render diagrams as images, and update the same document in place on each publish. Confluence and Notion fit the same model.
- Do not sync with Google Docs in both directions. The two formats lose detail when converted, the Docs API has no shared history to merge against, and paragraphs have no stable identity. Two-way sync would bring constant fidelity and conflict bugs.
- Use Google Docs as a review surface instead. Pull back only what maps cleanly, such as comments anchored to quoted text. Show these in the app as suggestions to accept, and never merge them silently.
- Link each diagram image in Docs to a stable diagram ID, for example `diagramstudio://diagram/<id>`. Keep the ID-to-source mapping on our side. Image metadata such as PNG text chunks probably does not survive Google's re-encoding. Test this before relying on it.
- Git (GitHub or GitLab) is the most natural two-way target, because it keeps plain files.

### Live collaboration

- Both editors have mature Yjs bindings: `y-prosemirror` for Milkdown and `y-codemirror.next` for CodeMirror.
- The file stays the source of truth. Yjs is a session layer that loads from the file and saves back to it as plain text. CRDT history stays out of the user's folders.
- Prefer a local-first design: sync through a shared folder, or peer to peer. A hosted relay should be optional, and users should be able to host it themselves. A required backend would mean accounts, privacy duties and uptime.

### Plugins

- Open a plugin API only once the built-in publishers show what it needs.
- Two options:
  - JavaScript plugins in a Web Worker, isolated like the renderers. The app keeps OAuth tokens in the Keychain and makes network calls on the plugin's behalf.
  - ExtensionKit app extensions. These are more native and sandboxed by default, but plugin authors must write Swift and sign their code.

### Writing help with a language model

Backlog, in priority order. The model suggests and the writer decides: results show next to the original, nothing is overwritten unasked, and each accepted change is one named undo step, such as "Undo Generate Text".

0. **Foundation.**
   - [x] A small provider layer: Apple's on-device Foundation Models, a local server, OpenAI-compatible services and Anthropic, with the user's own key in the Keychain. Done as phase 1 of `docs/assistant-design.md`, which now holds the design of the assistant.
   - [x] Show what is sent where, and send nothing by default: the assistant is off at first, cloud providers ask before their first request, and Activity lists the requests.
   - [x] Check first whether macOS Writing Tools already work in both editors. Done in Phase 2 task 4: the Markdown editor offers Writing Tools in full (`.complete`) and the source editors do not (`.none`). Apple Intelligence was not available on the build Mac, so the checks by hand listed there are still to do.
1. **Fix a diagram.** [x] A diagram that fails to render shows a Fix button next to the error. The model gets the source, the error and the engine, and its fix shows as a diff to accept. The fix is rendered before it is offered. Done as Suggest Fix, phase 2 of `docs/assistant-design.md`. Phases 3 to 7 add help with findings, words and sentences, Diagram from Description, the Plan panel, the Assistant checker and ghost text.
2. **Convert a diagram** between Mermaid and PlantUML. The result is rendered next to the original to compare.
3. **Text to diagram.** Partly done as Assistant > Diagram from Description and Diagram from Selection; the questions about kind and detail and replacing the text are still to do. Select text and choose Insert Diagram, or insert an empty diagram with a prompt. A few short questions set the diagram: kind (sequence, flow, class, C4, state), engine, and level of detail. The model may suggest the kind from the text. The diagram goes below the text, or replaces it.
4. **Generate text.** Write notes or an outline, select them, and replace them with generated prose. The context is the rest of the document, and optionally linked files and web pages that the model may fetch. The writer sees the list of sources and can remove any of them before sending.
5. **Review panel.** An on-demand side panel that reviews the document as comments anchored to text. A comment may hold a suggested change to accept or reject.
   - Review modes with their own instructions: clarity and plain language, structure, technical accuracy, consistency between text and diagrams, and a reader such as a new engineer or a decision maker. Users can add their own modes.
   - Comments stay outside the Markdown file until accepted. This prepares for the review surface under Publishing to other services.

Checks while typing need no model. Spelling, grammar, long sentences, passive voice, jargon, undefined abbreviations and house rules can be checked with rules, on the Mac and at once. They come as checker scripts: a third kind of script under [Scripts](#scripts), which prints findings as `line:column: message`; the app shows them as underlines. A prose linter such as Vale works this way without new code, and the built-in plain language checks use the same mechanism. The checks cover English and Dutch; plain Dutch usually means level B1. The macOS spelling and grammar check works in the Markdown editor, in Dutch and English, and stays off in the source editors; see Phase 2 task 4.

Not planned: agents that edit through the app. Agents can edit the Markdown file directly, and the app reloads it.

### Scripts

A script is a command in a Scripts menu that changes the document. Examples: number the headings, add a table of contents, sort a list, turn a CSV selection into a table. A script reads the document or the selection and returns new text. Each run is one named undo step, such as "Undo Number Headings". Writing help with a language model can later run on the same base.

There are two kinds. Text filters come first, because they need no API design.

#### Step 1: text filters (done)

A text filter works like a BBEdit text filter: any executable file that reads text on standard input and writes the result to standard output. It can be a shell, awk, Python or Swift script, or a compiled program.

- **Where they live.** In `~/Library/Application Scripts/<bundle id>/`. The app runs them with `NSUserUnixTask`. This is the macOS mechanism for user scripts, and it keeps working when the app runs in the App Sandbox. Scripts > Open Scripts Folder shows the folder in Finder.
- **The menu.** A Scripts menu right after the Format menu. It lists the files by name, without the extension. Subfolders become submenus. The menu updates when the folder changes. A number prefix such as `10 Number Headings.sh` sets the order and is not shown. Users can give a script a shortcut in System Settings > Keyboard > Keyboard Shortcuts > App Shortcuts, as with any menu item.
- **Input.** The selection, or the whole document when nothing is selected. In a Markdown document that is the Markdown text, with diagram fences as text. In a diagram file it is the diagram source.
- **Context.** Environment variables: the file path (empty for an untitled document), the document kind (`markdown`, `plantuml`, `mermaid`), whether the input is the selection or the whole document, and the selected range in lines.
- **Output.** Exit code 0: the output replaces the input. Any other exit code: nothing changes, and an alert shows the first lines of standard error. Output that is the same as the input changes nothing and adds no undo step.
- **Time.** A script that runs longer than 10 seconds shows a progress sheet with a Stop button. The document cannot be edited while a script runs.
- **Built-in scripts.** The app ships a few, in a separate section of the menu: Number Headings, Remove Heading Numbers, Table of Contents, Demote Headings and Promote Headings. They are written in zsh and awk, which macOS includes. Scripts > Copy Built-in Scripts to Folder copies them, so users can read and change them. Number Headings skips code and diagram fences and the document title, and renumbers existing numbers.
- **Safety.** Scripts are the user's own programs and run with the user's rights. The app never runs a script that it did not get from the user or ship itself. Nothing is downloaded.
- **Automation.** A Shortcuts action and the debug server can run a script by name, so a script can also be tested without the GUI.

Done. The Scripts menu, the built-in scripts, the Run Script action and the debug server's `run-script` and `stop-script` commands work as above, with these changes:

- The app runs scripts with `posix_spawn`, not `NSUserUnixTask`. `NSUserUnixTask` runs the script through a system service (`com.apple.foundation.UserScriptService`) that passes no environment variables, so the context would not reach the script. It also gives no process ID, so Stop could not end the script. Each script gets its own process group; Stop sends SIGTERM to the group and SIGKILL 2 seconds later. A sandboxed build would have to use `NSUserUnixTask` and pass the context another way, such as in a file.
- The app has no Format menu, so the Scripts menu comes after the Table menu.
- The environment variables are `DIAGRAM_STUDIO_FILE`, `DIAGRAM_STUDIO_KIND`, `DIAGRAM_STUDIO_INPUT` (`selection` or `document`), `DIAGRAM_STUDIO_FIRST_LINE` and `DIAGRAM_STUDIO_LAST_LINE`. A script runs in the document's folder.
- In a Markdown document, a selection inside one paragraph, heading or code block gives that text. A selection over several blocks gives the whole top-level blocks it touches, because part of a list or table is not valid Markdown on its own. The output is parsed as Markdown and replaces those blocks.
- When the input does not end with a line break, the line break at the end of the output is dropped, because most tools add one.
- The built-in scripts run with `/bin/zsh` from the app bundle and call `/usr/bin/awk`. They stop with a message in a diagram file.

`swift test --filter "TextScriptsTests|BuiltInScriptsTests"` tests the menu names and order, the folder scan, the environment, the exit codes and output, the process with Stop, and the built-in scripts on sample Markdown. `npm test` in `WebEditor` tests the input and the change in both editors. `Scripts/check-scripts.sh` checks the whole flow in the debug app through the debug server. Check by hand with the app in front: the menu with its section title, the progress sheet and Stop, the failure alert, Open Scripts Folder and Copy Built-in Scripts to Folder in Finder, and the Run Script action in Shortcuts.

Known limits. The line numbers in a Markdown document are those of the editor's Markdown, which can differ from the file on disk. The editor writes Markdown in its own style, so the output can come back slightly changed, such as `*` for bullets. The built-in scripts know ATX headings (`#`) only, not underlined headings, and treat a heading that starts with a number and a space, such as "2024 Review", as numbered. A script that never ends keeps the document locked until Stop. Scripts get the app's `PATH`, which is short when the app starts from Finder.

#### Step 1b: checker scripts (done)

Step 1c replaced the built-in awk checkers, the Vale example and the Checkers submenu with the bundled Vale, the `DiagramStudio` style and the Checks window. This section describes Step 1b as it was built; the input, output, timing and placing of findings still hold.

A checker is a third kind of script. It reads the text and prints findings; the app underlines them and changes nothing. Checkers cover the rule-based checks of [Writing help with a language model](#writing-help-with-a-language-model): long sentences, passive voice, difficult words and undefined abbreviations, in English and Dutch, and any prose linter such as Vale.

- **Which scripts are checkers.** The files in the `Checkers` folder of the scripts folder, `~/Library/Application Scripts/<bundle id>/Checkers/`. A folder name is clearer than a mark in each file, and a checker cannot show up as a text filter by mistake. The text-filter menu leaves the folder out. Scripts > Checkers lists the user's checkers, then a "Built-in Checkers" section, then Open Checkers Folder. Each item has a checkmark. All checkers, the built-in ones too, are off until the user turns them on, because a checker runs while the user types. The setting is a list in the user defaults (`enabledCheckers`): `built-in:<English title>` for a built-in checker and the menu path, such as `Style/Vale`, for the user's.
- **Input.** The whole document: in a Markdown document the Markdown as the editor writes it, with diagram fences as text; in a diagram file the source. A checker gets the environment of a text filter (with `DIAGRAM_STUDIO_INPUT=document`) and `DIAGRAM_STUDIO_LANGUAGE`: what `NLLanguageRecognizer` finds in the first 20,000 characters, without fences and inline code. That is `en`, `nl`, another ISO 639 code, or `und`.
- **Output.** One finding per line: `line:column: message`, `line:column: severity: message` with `error`, `warning` or `note` (and `info`, `suggestion` and `hint` as notes), a range `line:column-endColumn:` or `line:column-endLine:endColumn:` whose end belongs to the finding, an optional file name in front, and Vale's `--output=line` form `path:line:column:rule:message`, where the rule goes after the message in brackets. Columns count characters. Lines in other forms are ignored, and at most 2,000 findings count. The exit status does not matter, because linters exit with 1 when they find something. When nothing parses and standard error has text, the message goes to the system log (category `Checkers`) and nothing shows, so a broken checker cannot bring up an alert at each pause in typing.
- **When checkers run.** When a document opens (as soon as the editor has its text), 1 second after the last change, and after a save (`DiagramFile.snapshot`, which also runs for autosave). Each checker runs at most once at a time per document; a new run waits for the old one to stop. A change of the text cancels the runs, which stops their processes, and a run after the pause replaces them. A run that takes longer than 5 seconds is stopped and dropped without a message. Each editor counts the changes of its text (a revision). A checker's findings carry the revision of the text it read, and the editor drops findings for another revision, so findings for old text never show at the wrong places. Between a change and the next run, the old findings move with the edits.
- **Placing findings.** The source editor reads lines and columns in its own text, with a CodeMirror `StateField` of mark decorations; a Windows line ending counts as one character. Milkdown maps the Markdown back to its document: it finds the Markdown of each top-level block in the whole text, then each text node in that block, skipping the Markdown around it, such as `**`, escapes, link targets and images. A range keeps the document characters inside it, so a finding on a heading's `#` or in a link target does not show. Findings in diagram blocks do not show either, because the editor shows a diagram there. Milkdown uses ProseMirror inline decorations from a plugin; setting findings is not an undo step.
- **Looks.** A wavy underline in the system red, orange or blue for error, warning and note, as for spelling. Increase Contrast makes it 2 points thick and darker. The hover is the `title` attribute: the message and the checker's name in brackets. The lint underline of CodeMirror was not used for checkers, so the render error of a diagram file keeps its own look.
- **Seeing all findings.** Scripts > Next Finding (`⌘'`) and Previous Finding (`⇧⌘'`) select the next or previous finding, from the other end at the end, and announce "message From checker." to VoiceOver. With no findings the app beeps and announces "No findings". A list of all findings in a panel is future work.
- **Built-in checkers.** Long Sentences (over 25 words, a warning from word 26 to the end of the sentence), Passive Voice, Em Dashes, Abbreviations and Difficult Words, in zsh and awk. Each has the same block of awk that finds the prose: it skips front matter, fences, HTML blocks, reference definitions and table rule lines, and blanks out inline code, link targets, images, URLs and HTML tags. awk counts bytes, so the block converts byte positions to character columns. A test checks that the block is the same in each file. Their messages are in the language of the text; other languages get only Em Dashes. Copy Built-in Scripts to Folder copies them to the Checkers folder, with an example for Vale from `Checkers/Examples`.
- **Vale.** The example finds `vale` in `/opt/homebrew/bin` or `/usr/local/bin`, uses the nearest `.vale.ini` above the document or `~/.vale.ini`, or else a configuration with Vale's own rules for English text. It runs `vale --output=line --ext=.md`. It installs no styles.

`swift test --filter "CheckerOutputTests|CheckerSchedulerTests|CheckerProcessTests|BuiltInCheckersTests|CheckerLibraryTests"` tests the output formats and junk lines, the language, the settings, the pause, stale results, one run at a time, the time limit and cancelling, and the built-in checkers on English and Dutch samples with fences, inline code, links and front matter. `npm test` in `WebEditor` tests the columns, the mapping of Markdown to Milkdown's document, both editors' decorations and Next and Previous. `Scripts/check-checkers.sh` checks the menu, findings in both editors, the language and file, typing, the time limit, Next and Previous Finding with the announcement, turning a checker off, the built-in checkers and, with Vale installed, the Vale example with a small local style. The debug server has `checkers`, `set-checker`, `findings` and `reveal-finding`.

Known limits. The built-in checkers use rules and word lists, so they miss cases and mark a few that are fine; they favour fewer false findings. Passive Voice in English knows the regular `-ed` forms and a list of irregular ones, and leaves out adjectives such as "interested" and "based"; in Dutch it needs a form of "worden" or "zijn" near a past participle, and leaves out verbs that take "zijn" in the perfect, such as "gegaan" and "gebeurd". Abbreviations counts a term as written out only in the forms `Term (ABC)` and `ABC (Term)`. A sentence that runs over a list item or a table cell is cut there. A checker cannot underline a diagram's code in a Markdown document. Findings show with the first text after a pause, not while the user types. Checkers do not run in a sandboxed build, for the same reason as text filters. There is no findings panel yet, and Writing Tools and the system spelling checker were not checked as part of this step.

#### Step 1c: the Checks window

Changed on 2026-10-29: the Checks window became the Checks tab of Settings, and its commands moved from the Scripts menu to Edit > Writing Checks, after Spelling and Grammar and the other text items, as macOS groups text checking: Check Document, Show Findings (`⌥⌘'`), Next Finding (`⌘'`), Previous Finding (`⇧⌘'`) and Checks Settings…. Settings has tabs with SF Symbols, as in Safari, Mail and Xcode: General, Diagrams and Checks. It remembers the last tab. The Scripts menu has only scripts: the text filters, Open Scripts Folder and Copy Built-in Scripts to Folder. The findings panel's Checks Settings… button and the debug server's `settings` command open the Checks tab, and the command can select a style, a script or a rule. The toolbar of the window became a bar at the top of the tab. The text below describes the steps as they were built.

Changed on 2026-10-30: a click in the findings panel scrolls the editor to its finding, as Xcode's issue navigator does. ProseMirror scrolls only to a selection that has the focus, and the panel keeps the focus, so the Markdown editor did not scroll and showed no selection. Both editors now scroll themselves, to the middle when the finding was off screen, and mark the finding in the active selection colour with a short flash that Reduce Motion turns off. The panel's selection lives in `CheckerSession`; the arrow keys reveal each finding, Return and a double-click move the focus to the editor, and VoiceOver reads the message. `select-finding` in the debug server selects a row through the panel's table, and `Scripts/check-checkers.sh` uses it.

Changed on 2026-10-30: a click on the finding that the panel already selects reveals it again, as in Xcode, for example after the user scrolled the editor away. The list's selection does not change then, so SwiftUI does not tell the session. An event monitor of the panel (`FindingsPanel.clicked`) sees each mouse down first; on the selected row of a findings table it asks the session to reveal the finding again. SwiftUI does not pass the list's identifier on to its table, so each row has an empty view that marks the table it is in, which keeps the outline sidebar apart. The arrow keys do not go through the monitor, so an arrow key that cannot move the selection still leaves the editor alone. `click-finding` in the debug server sends a mouse down through the app's event queue, so the panel's monitor sees it as it sees a mouse click, and then takes it before it reaches the window. `Scripts/check-checkers.sh` clicks a finding, scrolls the editor away and clicks it again, in the Markdown and the source editor.

Changed on 2026-10-30: opening the findings panel keeps the window's height. The inspector passed the panel's minimum height on to the window, which grew to over 2000 points; the panel now has no minimum height and its list shrinks instead. `Scripts/check-checkers.sh` checks the height before and after.

Decided on 2026-10-29: the app bundles Vale, and the built-in checks become a Vale style. Checker scripts stay as the way to add other tools, such as LanguageTool.

Done on 2026-10-29, the first part:

- **Vale in the app (done).** Vale 3.25.1, the official release binary for arm64 or x86_64 (about 55 MB), checked by SHA-256 in `Scripts/build-vale.sh` and signed by `build-app.sh` as `Contents/Helpers/vale`. The release binary was chosen over a Go build: it is the published artefact, and a build would need Go and a C compiler for Vale's tree-sitter parsers. Vale runs under `sandbox-exec` with no network, no file writes and no other programs, so `vale sync` and `NLPEndpoint` cannot work. It is in the Acknowledgements with the licences of its Go modules (MIT, BSD and Apache 2.0). The App Store build does not contain it.
- **Built-in style (done).** `DiagramStudio` has ten rules: `LongSentences`, `PassiveVoice`, `EmDashes`, `Abbreviations` and `DifficultWords`, and the Dutch `LangeZinnen`, `LijdendeVorm`, `LangStreepje`, `Afkortingen` and `MoeilijkeWoorden`. They port the awk checkers and their word lists; the long sentences and abbreviations use `script` rules, and the difficult words `substitution` rules. The app turns off the rules of the other language with `DIAGRAM_STUDIO_LANGUAGE`, so one style serves both. The tests run the awk samples and more, in both languages, with the pinned Vale.
- **Configuration (done).** A project's Vale configuration wins. Otherwise the app writes `vale-<language>.ini` in Application Support, with the app's and the user's styles paths, and runs Vale with `--no-global`. Style and rule names that would go into the file must be ASCII letters, digits, `-` and `_`.
- **The Checks window (done).** A sidebar with the built-in style, the user's styles and the checker scripts, each with a switch; a table of rules with a switch, severity, languages, example and link; New Script, Import (a folder or zip, validated, nothing runs), Export (a zip), Remove, and Help, which opens the new Checks page. Scripts > Check Document, Checks…, Next Finding and Previous Finding replace the Checkers submenu. The old `enabledCheckers` setting moves to the new settings once.
- **Done in the third part.** Package downloads, the readability summary and reports.

Done on 2026-10-29, the second part (details in the README under Checks):

- **Vale's JSON output (done).** The app runs Vale with `--output=JSON` instead of a template. The JSON gives the found text and the rule's `Action` with its suggestions, which become fixes, and the end of each finding. Vale writes a refused rule or configuration as JSON on standard error. Checker scripts keep the line format.
- **New Style and New Rule (done).** A form per rule type: `existence`, `substitution`, `occurrence`, `consistency`, `capitalization` and `metric`. The metric type fits: Vale computes the formula on the whole document. The form writes the YAML, quoted and escaped so typed text cannot add keys, and shows it read-only, with Edit in Text Editor. A sample field runs the bundled Vale with only the rule, 0.4 seconds after the last change. Users edit and delete their rules; built-in rules can be duplicated into a user style. Words get `\b` only next to letters and digits, with `nonword: true`, because Vale's own word boundaries never match "e.g.".
- **Findings panel (done).** A Findings tab of the inspector, toggled with Scripts > Show Findings (`⌥⌘'`) and a toolbar item in the palette. Grouping by rule or severity, a filter, the count and the configuration line. Fix and Fix All are one named undo step each and check the text before they change it. Ignore Once is kept per window; Ignore in This Document is an extended attribute on the file, so the Markdown never changes. Vale's comment syntax is not offered. Turn Off Rule changes the document's profile. Accepted and rejected words go to the app's vocabulary, or to a project's `Vocab` after the user confirms.
- **Profiles (done).** Plain Language and Everything Off ship read-only; the old settings became My Checks. Users create, duplicate, rename and delete profiles and pick a default. Order: a project's `.vale.ini`, then `checks:` in front matter, then the default. Export and import carry the profiles and the vocabulary.

Known limits of the second part:

- Ignore in This Document is lost when another app, Git or a sync service copies the file without its extended attributes. It matches the rule, the found text and the text of the line, so an edit to that line shows the finding again.
- Fix needs the found text from Vale's JSON, so checker scripts get no Fix. Fix All fixes only findings with one suggestion.
- Rejected words need Vale's own `Vale` style for `Vale.Avoid`; its spelling, terms and repetition rules stay off.
- A readability limit for Dutch is an estimate, because Vale counts syllables with English rules.
- Edit > Writing Checks > Show Findings needs a key window, so the end-to-end check opens the panel with the toolbar button.
- The rule form reads only the YAML it can write; other rules open in a text editor.

Done on 2026-10-29, the third part, which completes Step 1c (details in the README under Checks):

- **Get Styles (done).** A sheet in the Checks window with a catalogue in the app: Microsoft, Google, Red Hat, proselint, write-good, alex, Readability and Joblint, all MIT except proselint (BSD 3-Clause). Install takes the latest release from GitHub's API, not a pinned tag, and compares the file's SHA-256 with the digest that the API publishes; without a digest a catalogue install is refused. The download goes through Import's checks. The sheet shows the licence and its text before Install. `Packages.json` records the version, source, SHA-256 and whether it was verified. Check for Updates runs on request, or weekly when the user turns that on (off at first), and installs nothing. Move to Trash removes a package. Add from URL takes a GitHub repository, a release file or any HTTPS zip, and warns when no digest checks it. Requests use an ephemeral `URLSession` without cookies, with timeouts and HTTPS only. Packages are downloaded, not bundled, so the Acknowledgements do not change.
- **Readability summary (done).** A section above the findings with the reading level (Flesch-Kincaid grade with the reading-ease label for English; Flesch-Douma as an estimated language level for Dutch), the words, the average and longest sentence, a sentence-length distribution and the passive share from the built-in rules' patterns. Computed in Swift on the text that the checks read, because Vale's `metric` rules give only a pass or fail.
- **Findings report (done).** File > Export > Findings Report… and a button in the panel save Markdown or CSV with the document, date, configuration, readability summary and the findings grouped by rule.

Known limits of the third part:

- GitHub publishes digests only for release files uploaded since June 2025. On 2026-10-29 proselint, write-good, alex and Joblint had none, so the catalogue cannot install them; Add from URL installs them unverified after a warning. They install from the catalogue once a new release has a digest.
- Without a GitHub account the API allows 60 requests an hour per address; the sheet shows the limit when it is reached.
- An update follows the latest release, also when the user first added a specific tag through Add from URL.
- The weekly check shows updates only in the sheet; there is no notification.
- The catalogue's descriptions are in English.
- Syllables are counted by rules of thumb, so the levels are approximate; the language levels for Dutch are a rule of thumb on the Flesch-Douma score, not a CEFR assessment.
- The end-to-end check cannot always read the inspector in the accessibility tree of a background window, so it reads the readability summary through the debug server.

Known limits. The Checks tab of Settings cannot be captured in a screenshot by the debug server while the app is in the background: SwiftUI's lists and tables draw nothing through `cacheDisplay` or `CALayer.render`, and a window server capture needs screen recording permission. `Scripts/check-checkers.sh` reads the window's accessibility tree instead.

- **Vale in the app.** Vale is MIT licensed and is one program. `build-app.sh` adds a pinned version, checked by SHA-256, like the bundled `dot`. The app runs it like a checker script: the text on standard input, findings in Vale's line format.
- **Built-in style.** The awk checks become a Vale style, `DiagramStudio`, with English and Dutch rules: long sentences, passive voice, em dashes, undefined abbreviations and difficult words with simpler alternatives. The rules are YAML that users can read and copy.
- **Configuration.** A `.vale.ini` in the document's folder or above it wins. Without one, the app uses its own configuration from the Checks window.
- **The Checks window** (Scripts > Checks…, its own window; now the Checks tab of Settings):
  - A sidebar with the sources: the built-in style, installed Vale styles and packages, the user's own styles, and checker scripts. Each has a switch, its languages, its version, and links to its help and source.
  - A rule list for the selected style: a switch and severity (error, warning, suggestion) per rule, an example, and a link to the rule's explanation.
  - New Style and New Rule, for Vale's rule types: words to flag, words to replace, a phrase that occurs too often, consistent spelling, capitalisation, and a readability limit. A form writes the YAML; a sample text shows the result as you type. New Script starts a checker script from a template.
  - Import a style folder or zip; export the user's styles and configuration as a zip.
  - A Help button that opens the Checks page of the Help book.
- **Findings panel.** Findings grouped by rule or severity, with a filter. Click to jump to one. Fix a finding that has a suggestion, or fix all findings of one rule as one undo step. Ignore a finding once, in this document, or the whole rule. Add a word to the accepted or rejected vocabulary.
- **Profiles.** Named sets of styles and rules, such as Technical writing, Plain English, Eenvoudig Nederlands (B1) and Editorial. A profile applies to the app, a folder (through `.vale.ini`) or a document (through front matter).
- **Downloads, readability and reports (done).** Browse and download Vale packages with checksums, and offer updates without installing them silently. A readability summary with the reading level, an estimated language level for Dutch, sentence lengths and the share of passive sentences. Export the findings as Markdown or CSV.
- **Later.** A rule type that asks a language model, opt-in, through the provider layer.

Order: first Vale in the app, the built-in style, and the Checks window with sources, rules, New Script, import, export and Help (done). Then New Rule with the live sample, the findings panel and profiles (done). Then downloads, the readability summary and reports (done). Step 1c is done.

#### Dutch rules: sources

Desk research on 2026-10-29. The app does not bundle any of these; the aim is that a user can add one. For each source: its licence, and how a user adds it.

- **Vale styles.** No openly licensed Dutch Vale style exists. [geensnor-stijl-vale](https://github.com/geensnor/geensnor-stijl-vale) has no licence file. Its release zip, `Geensnor.zip`, imports as it is. It has a substitution rule with about 920 words, which match the KANKAN list below. [foliantica](https://github.com/DonMischo/foliantica) has a Dutch style in `api/vale_styles/nl` under the GPL 3.0; copy the folder and import it.
- **LanguageTool.** [LanguageTool](https://github.com/languagetool-org/languagetool) (LGPL 2.1 or later) has Dutch grammar and style rules. Install it with `brew install languagetool` (it needs Java 17) and run its server on localhost. A checker script then posts the text to `/v2/check` with `language=nl` and turns the character offsets (UTF-16) into lines and columns. Its `replace.txt` and `preferredwords.csv` can become Vale `substitution` rules, which stay under the LGPL. Its `grammar.xml` rules do not convert.
- **OpenTaal.** The [OpenTaal word list](https://github.com/OpenTaal/opentaal-wordlist) and [Hunspell dictionary](https://github.com/OpenTaal/opentaal-hunspell) (BSD 3-Clause or CC BY 3.0) work in a Vale `spelling` rule with `dicpath` and `dictionaries: [nl]`. Vale's Hunspell support for Dutch compounds and long flags is recent; test it before relying on it.
- **Plain-language word lists (B1).** The Rijksoverheid's Communicatierijk list is CC0 but has only 6 pairs. The IPLO Vakwoordenboek has about 45 pairs with an unclear licence. KANKAN's "Helder Nederlands" list has about 625 words under a licence of its own: non-commercial, with attribution. Wablieft and zoekeenvoudigewoorden.nl are all rights reserved. NT2Lex (CC BY-NC-SA 4.0) gives CEFR levels without alternatives. BasiLex needs a signed licence and is non-commercial. The Referentiebestand Nederlands and the Groene Boekje are not open. A user who may use one of these lists converts it to a `substitution` rule (`swap:` with word pairs) in a style folder and imports it.
- **Readability.** LiNT-II (EUPL 1.2) needs spaCy's `nl_core_news_lg` model (CC BY-SA); a checker script can run it. alletaal-lint (EUPL 1.2) has a command line and an API. T-Scan (AGPL) is heavy. The Flesch-Douma formula can be a Vale `metric` rule.

#### Step 2: JavaScript scripts

These run in an isolated JavaScriptCore context, with no file or network access. They get an API instead of plain text, which makes some scripts easier and safer to write. This needs a design of its own before any code. Open questions:

- The document model: plain text with helpers, or a parsed Markdown tree (headings, lists, tables, diagram blocks) with stable ranges.
- Changes: return new text, or a list of edits to ranges. Edits keep the cursor and the rest of the undo history intact.
- Questions to the user: a small set of native dialogs (choose from a list, enter text), so scripts need no own UI.
- Diagrams: read and change a diagram's source, and render it to check that it works.
- Language models: `llm.complete()` through the provider layer under [Writing help with a language model](#writing-help-with-a-language-model). The app shows what is sent where and asks before the first send. Writing help items such as Fix a Diagram and Text to Diagram could then be built-in JavaScript scripts.
- Where these scripts live, and whether text filters and JavaScript scripts share one folder and one menu.
- How a script declares its name, its shortcut and whether it needs a selection.

### Click a diagram to find its source

Done. Clicking an element in a rendered diagram selects its line in the source.

- The preview and the Markdown cards still show the diagram as an image, so dragging, zoom and VoiceOver work as before. On a plain click the page reports the point. The app then lays out an invisible copy of the sanitised SVG in a closed shadow root, asks WebKit which elements are under the point, and removes the copy in the same script. The script runs in its own content world. The copy has no scripts, event handlers, images or external links. `SVGSanitizer` already kept `id` and `data-*` attributes, so it did not change.
- `DiagramSourceMap` turns the elements into a line. It checks each line it finds against the element's name, so an included file or an old render cannot select a wrong line. Without a usable line it searches for the first definition, so C4's `Person(...)` maps to its call.
- A plain click in the preview of a diagram file selects the line and scrolls to it; the preview keeps the focus. A plain click on a Markdown card opens the inspector as before, with the line selected and the focus in the inspector. A click with a modifier key or Space, and a drag, change nothing. An expanded diagram file has no source to show, so a click does nothing there.
- What maps, with both PlantUML engines: classes, packages, participants, states, start and end, and links and messages. The browser engine gives the line of a link; for the native engine the app finds the line with both ends. Activity actions, notes and labels map by their text.
- What maps in Mermaid: flowchart nodes and edge labels, class, state and ER nodes and edges, sequence participants, lifelines, messages and notes. Thin edges are hit within 4 pixels.
- What does not map: elements without a name or text, such as activity arrows and decorations, and diagram kinds such as pie and Gantt charts.
- `Scripts/check-diagram-click.sh` checks it through the debug server.

### Suggested order

1. A `Publisher` protocol, with Google Docs as the first one-way publisher.
2. Git sync, or a document model that works well in git and iCloud folders.
3. Local-first Yjs collaboration.
4. A public plugin API.

## Sources

- [Gruber: Sketch and Mac-assed Mac apps (2020)](https://daringfireball.net/2020/11/sketch_mac_app_mac_apps)
- [Gruber: Mac-assed Mac apps (2020)](https://daringfireball.net/linked/2020/03/20/mac-assed-mac-apps)
- [Simmons: Proxyman, the origin of the term](https://inessential.com/2020/03/19/proxyman)
- [Gruber: Electron and the decline of native apps (2026)](https://daringfireball.net/linked/2026/07/04/from-the-archive-electron-decline-of-native-apps)
- [Gruber on Simmons's stock Mac UI essay (2026)](https://daringfireball.net/linked/2026/09/25/brent-simmons-stock-mac-ui)
- [Simmons: stock Mac UI essay (2026)](https://inessential.com/2026/09/22/that-about-wraps-it-up-for.html)
- [Coyote Tracks: What makes an app feel right on the Mac](https://coyotetracks.org/blog/app-feel-on-mac/)
- [Six Colors on Simmons and performance](https://sixcolors.com/?p=10969)
- [Kodeco: Why write a macOS app (WWDC21 principles)](https://www.kodeco.com/books/macos-by-tutorials/v1.0/chapters/6-why-write-a-macos-app)
- [AppStories 238: Defining great modern Mac apps](https://www.macstories.net/podcasts/appstories/posts/the-complexity-of-defining-great-modern-mac-apps)
- [Apple: Restoring your app's state with AppKit](https://developer.apple.com/documentation/appkit/restoring-your-app-s-state-with-appkit)
