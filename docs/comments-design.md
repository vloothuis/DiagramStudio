# Comments: design

Status: proposal, 2026-11-27. Reviewed once; this version includes the review's points.

## Goal

The writer selects text in a Markdown document and adds a comment to it, as in Word. A comment is a personal note. The text of the document does not change. The writer can export the document with its comments to HTML, PDF and Word.

Comments differ from review comments (`review-design.md`). A reviewer is a language model that leaves comments in rounds. A comment is written by the writer, at any time, with no provider. Comments apply to Markdown documents only, not to diagram files.

## What the writer does

- **Edit > Add Comment…** (`⇧⌘K`, as in Pages) with text selected opens a sheet. The sheet shows the selected text and a field for the comment. Add saves it. Without a selection of text the command is not available.
- The editor highlights the text of each open comment. The pointer over a highlight shows the comment.
- The **Comments** tab of the inspector lists the comments in document order. Each row shows the quoted text, the comment and the date. A click selects the quoted text in the editor. Each row has Edit, Resolve (or Reopen) and Delete, also as VoiceOver actions. **Delete All** removes every comment of the document.
- A resolved comment stays in the list, dimmed, and has no highlight. It is not exported.
- When the quoted text is deleted, the comment shows as **outdated**, with its quote. Outdated is not stored: after Undo the comment finds its text again.

## Offsets

JavaScript string indices, the offsets of the Markdown syntax tree, `NSRange` and textanchor all count UTF-16 code units. Only pandoc does not: it reports lines and columns, see Word below.

## Anchoring

Comments use swift-textanchor, as review comments do. The app builds and resolves every anchor in the same text: the editor's Markdown, as the checkers read it (`checkText`).

The editor's selection is in the document that Milkdown shows. `findings.js` maps Markdown offsets to document positions (`markdownPositions`). That map can skip characters, so the inverse is checked:

- The start is the Markdown offset of the first selected character. The end is the offset of the last selected character plus 1, so a selection that ends a link does not take in `](url)`.
- A selection of a node (an image, a diagram, a rule) or of table cells is refused.
- The words of the selected text must equal the words of the Markdown range without markup. When they do not, the app looks for the selected text in its paragraph instead (`ReviewAnchoring.anchor(quote:in:of:)`). When that fails too, the command says it cannot add the comment.

The source editor's selection is already in Markdown.

After an edit, and when a document opens, the app resolves every anchor again, off the main thread, after a short pause in typing, with one `AnchorDocument`. Comments are not kept in their section: a renamed heading does not make them outdated. A comment stores its section's heading for display only.

## Storage

Comments go in the app's Application Support folder, in `Comments`, as one JSON file per document. The file name is a hash of the document's path, as for reviews outside a project. A move of the document loses its comments; the Comments tab says where they are stored.

Comments do not go in the project folder. They are personal notes, and a project folder is often in Git.

The file holds each comment's id, dates, text, status, the heading of its section and its anchor in textanchor's JSON. The anchor holds the quote and about 50 characters of text around it.

Two windows can show one document. Before each write the app reads the file again and merges by id: the window's own changes win, comments that another window added stay, and comments that this window deleted stay deleted.

## Export

The save panel of **HTML Document…**, **PDF Document…** and **Word Document…** gets a check box **Include comments** when the document has open comments. It is off by default, and the app remembers the choice. For Word, the panel also has an **Author** field. Its default is the macOS full name; the app remembers what the writer types.

Share, Quick Look, Copy as HTML, printing and the Shortcuts export action never include comments.

Before export, the app resolves the open comments in the Markdown that it exports and numbers them in document order. Each comment is a UTF-16 range in that Markdown. A comment that does not resolve is listed but has no place.

### Diagrams

The exports replace each diagram's code block with an image first. The app records each replacement and moves the comments' offsets past it. A comment that starts or ends in a diagram's code moves to the start or end of its image. Both exports use this map.

### HTML and PDF

`document-html.js` takes the comments as ranges. For each text node of the syntax tree, it compares the node's value with its slice of the Markdown:

- When they are equal, the renderer splits the node at the comment's edges and wraps the covered part in `<mark class="comment">`.
- When they differ, as for escapes, entities, inline code, continuation lines of quotes and lists, and code blocks, the node is atomic: a comment that touches it marks the whole node.

Every mark holds text only, so a range can cross emphasis, links and paragraphs. The first mark of a comment has the id `comment-ref-N`. After the last mark comes the number, `<sup><a href="#comment-N">N</a></sup>`. When the last mark is inside a link, the number comes after the link.

The page ends with a **Comments** section: a numbered list with each comment's quote, text and a link back. A comment with no place is listed with the note "Text not found".

PDF export prints this HTML.

### Word

Word gets real Word comments, which Word shows in the margin. pandoc writes a Word comment for a span with the class `comment-start` and the matching `comment-end`; they may be in different paragraphs.

Every Word and OpenDocument export reads the Markdown with pandoc's `commonmark_x`, which is CommonMark with GFM: the syntax of the editor and of the HTML export. This replaces pandoc's own Markdown reader. Heading ids and some edge cases change a little.

An export with comments adds `+sourcepos`. pandoc then wraps each piece of text in a span with its position. Positions are `line:column-line:column`, and may have several ranges separated by `;`, or a file name before `@`. Columns count code points, and a tab moves to the next multiple of 4. The app converts them to UTF-16 offsets in the text that pandoc read: after diagrams are replaced, without a byte order mark, with CRLF as LF.

The app then:

1. Finds, for each comment, the first and the last piece of text that it covers. A piece is a word, so a comment snaps to whole words.
2. Puts the `comment-start` span before the first piece and the `comment-end` span after the last. A comment that covers no piece, as one in a code block, becomes a comment of no length before the next piece in the same block, or after the last piece before it.
3. Leaves footnotes out: a range is clamped to the body text, because Word cannot cross from a footnote to the body.
4. Removes every `wrapper` span and div and every `data-pos` attribute, and removes comment spans that the document itself contains.

The comment spans have the comment's number as id, because Word takes only numbers; the comment spans of the document itself are removed first. They carry the author and the date. The comment's text becomes `Str` and `Space` nodes, with a `LineBreak` for each new line.

OpenDocument export does not include comments in this version.

## Threat model

**Assets.** The writer's notes, which may be private. The document.

**Actors.** The writer. People who receive an exported file. People with access to the project's Git repository. A document from someone else, which may hold hostile Markdown.

| Threat | Mitigation |
|---|---|
| Notes reach a Git repository. | Comments are stored in Application Support, not in the project folder. |
| Notes reach the recipient of an export by mistake. | Include comments is off by default and shows only when there are open comments. Resolved comments are never exported. Share, Quick Look, Copy as HTML, printing and Shortcuts never include comments. |
| A Word export identifies the writer. | Word comments carry an author and a date. The writer sets the author in the save panel. |
| A comment's text injects HTML or script in the HTML export. | The comment text and the quote are escaped. The page's Content Security Policy blocks scripts and every resource that is not embedded, as before. |
| A comment's text or the document injects structure in Word. | Comment text becomes pandoc `Str`, `Space` and `LineBreak` nodes, never Markdown or raw OpenXML. Comment spans in the document are removed, so they cannot collide with the app's ids. |
| A hostile document makes anchoring or export slow. | Anchoring runs off the main thread. A document has at most 500 comments, of at most 10,000 characters each. |
| A stored comments file is malformed. | It decodes as no comments. Before the app writes over it, it keeps a copy next to it with the extension `.broken`. |
| Two windows lose each other's comments. | Each write reads the file again and merges by id. |
| Notes outlive a deleted document. | Delete All removes a document's notes and their file. Cleaning up files of documents that are gone is an open question. |
| A symbolic link redirects the comments file. | The file is in the app's own Application Support folder, which the app creates. It is written atomically. |

The export of comments sends nothing over the network. pandoc runs in its WebAssembly sandbox with no file or network access, as before.

## Design review

The first version was reviewed before any code was written. The review changed these points:

- pandoc's positions are lines and columns with tab stops, not offsets. The Word export now converts them, and uses the diagram offset map too.
- A check box that changes the reader would change two things at once. Word export now always reads CommonMark.
- Text nodes whose value differs from their source are now atomic in the HTML export.
- The inverse of the editor's position map is now checked, and node and cell selections are refused.
- Anchors are built and resolved in the same text. Comments no longer stay in their section, so renaming a heading keeps them.
- Code blocks follow one rule in each export. Footnotes, existing comment spans, links around the number, two windows, broken files, orphan files and the author name are now handled or named.

Alternatives considered:

- *Comments in the Markdown, such as CriticMarkup.* Other Markdown apps would show the markup, and every export would have to remove it.
- *The review comment type.* It has rounds, reviewers, severities and suggestions, and Review Again sends comments to a provider. A separate type keeps personal notes out of every request to a language model.
- *Markers in the Markdown before rendering.* A marker character can change how emphasis is parsed, and it can land in a link target or a diagram. The syntax tree's offsets avoid both.
- *An extended attribute on the file with an id for its comments.* It survives a move in the Finder, but not a Git checkout or a save by another app. It is an open question.

## Known limits

- The native Buttermilk editor, which is behind a flag, shows no highlights and has no Add Comment yet.
- A move of the document loses its comments.

## Code layout

- `DiagramStudioCore/DocumentComments.swift`: the comment type, locating, the store, and the offset map past diagrams.
- `DiagramStudioCore/WordComments.swift`: the comment spans in pandoc's JSON.
- `DiagramStudio/CommentSession.swift`: one per window; adds, edits and locates comments, and highlights them.
- `DiagramStudio/CommentViews.swift`: the Comments tab and the sheet.
- `WebEditor/src/comments.js`: the Markdown range of the selection.
- `WebEditor/src/document-html.js`: the marks in the HTML export.

## Open questions

1. Should comments travel with the document, in a TextBundle, in the project folder by choice, or by an extended attribute?
2. Should a comment have replies?
3. Should OpenDocument export have comments too?
4. Should the app remove comment files of documents that are gone?
