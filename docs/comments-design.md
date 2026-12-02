# Comments: design

Status: proposal, 2026-11-27. Reviewed once; this version includes the review's points.

## Goal

The writer selects text in a Markdown document and adds a comment to it, as in Word. A comment is a personal note. The text of the document does not change. The writer can export the document with its comments to HTML, PDF and Word.

Comments differ from review comments (`review-design.md`). A reviewer is a language model that leaves comments in rounds. A comment is written by the writer, at any time, with no provider. Comments apply to Markdown documents only, not to diagram files.

## What the writer does

- **Edit > Add Comment…** (`⇧⌘K`, as in Pages) with text selected opens a sheet. The sheet shows the selected text and a field for the comment. Add saves it. The command is always available. Without a selection of text it shows the alert "Select some text to comment on." A selection of more than 1,000 characters gets an alert that asks for less text.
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
- Every selected character must have a Markdown offset in the map: the number of mapped characters must equal the number of selected characters (`markdownRange` in `comments.js`). The words themselves are not compared. When a character has no offset, the editor sends the selected text and the Markdown range of the selection's blocks. The app then looks for the selected text only in the paragraph of the Markdown around that range, up to blank lines (`CommentAnchoring.anchor(quote:near:text:)`), so the same words elsewhere do not get the comment. When that fails too, the command says it cannot add the comment.

The source editor's selection is already in Markdown.

Add Comment makes the anchor off the main thread. After an edit, and when a document opens, the app resolves every anchor again, off the main thread, after a short pause in typing; a newer edit cancels that work. It also works out the lines and columns of the highlights there, in one pass over the text.

Resolving is bounded (`CommentAnchoring.locate`):

1. One pass over the text finds the stored context of every comment: the quote with the text around it (`ContextSearch`). A context that is in the text once gives the comment's place.
2. Other comments go to textanchor, with one `AnchorDocument`, which also finds edited passages. textanchor scores every place of a quote, so a quote whose longest word occurs more than 100 times does not go to it. textanchor gets 2 seconds in all each time the comments are resolved; after that, the remaining comments are not looked for.
3. A comment that step 2 skips takes the first place of its context, if there is one. Otherwise it is outdated. Comments are not kept in their section: a renamed heading does not make them outdated. A comment stores its section's heading for display only.

## Storage

Comments go in the app's Application Support folder, in `Comments`, as one JSON file per document. The file name is a hash of the document's path, as for reviews outside a project. A move of the document loses its comments; the Comments tab says where they are stored.

Comments do not go in the project folder. They are personal notes, and a project folder is often in Git.

The file holds the document's path, and each comment's id, dates, text, status, the heading of its section and its anchor in textanchor's JSON. The anchor holds the quote, about 50 bytes of text on each side and the heading before it. textanchor would also keep the sentence around a short quote; the app leaves it out, because resolving does not use it and it can be a whole paragraph.

Reading a file enforces the limits: a file over 32 MB, one that is not a regular file (such as a symbolic link), or one that does not decode, is broken. The Comments tab says so, and says how many comments were left out. A comment whose text, quote, context or heading is over its limit is left out, and so are comments after the 500th. Before the next write the app keeps the file as it was, with the extension `.broken`.

### Retention

At launch, off the main thread, the app removes comment files (`CommentStore.removeOrphans`):

- A file whose document is gone: the document's folder is there, but the document is not. A renamed or moved document counts as gone, as its comments were lost already.
- A file that was not used for 180 days, when the app cannot tell whether its document is there: its folder is not there either, as for a disk that is not connected, or the file does not name its document, as files of the first version do not. Opening the document with its comments counts as use.
- A `.broken` copy that is older than 180 days.

A file whose document is there is kept. Deleting the last comment of a document, or Delete All, removes its file at once.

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

Every mark holds text only, so a range can cross emphasis, links and paragraphs. A comment covers its first and last text node in part and the nodes between them whole; the renderer finds them by binary search, so many comments on a long text stay fast. A mark does not list its comments, so its size does not grow with their number. The first mark of a comment has the id `comment-ref-N`. After the last mark comes the number, `<sup><a href="#comment-N">N</a></sup>`. When the last mark is inside a link, the number comes after the link.

The page ends with a **Comments** section: a numbered list with each comment's quote, text and a link back. A comment with no place is listed with the note "Text not found".

PDF export prints this HTML.

### Word

Word gets real Word comments, which Word shows in the margin. pandoc writes a Word comment for a span with the class `comment-start` and the matching `comment-end`; they may be in different paragraphs.

Every Word and OpenDocument export reads the Markdown with pandoc's `commonmark_x`, which is CommonMark with GFM: the syntax of the editor and of the HTML export. This replaces pandoc's own Markdown reader. Heading ids and some edge cases change a little.

An export with comments adds `+sourcepos`. pandoc then wraps each piece of text in a span with its position. Positions are `line:column-line:column`, and may have several ranges separated by `;`, or a file name before `@`. Columns count code points, and a tab moves to the next multiple of 4. The app converts them to UTF-16 offsets in the text that pandoc read: after diagrams are replaced, without a byte order mark, with CRLF as LF.

The app then:

1. Finds, for each comment, the first and the last piece of text that it covers, by binary search over the pieces in the order of their offsets. A piece is a word, so a comment snaps to whole words. pandoc's columns become UTF-16 offsets through a table per line, made once, so long lines stay fast.
2. Puts the `comment-start` span before the first piece and the `comment-end` span after the last. A comment that covers no piece, as one on a space or in a code block, becomes a comment of no length before the next piece in the same block, or after the last piece before it. The block of a piece is the innermost block that pandoc gives a position: a wrapper div, a heading, a code block, a table or a figure.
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
| Notes reach the recipient of an export by mistake. | Include comments is off until the writer ticks it; the app then remembers the choice for later exports. The check box shows only when there are open comments. Resolved comments are never exported. Share, Quick Look, Copy as HTML, printing and Shortcuts never include comments. |
| A Word export identifies the writer. | Word comments carry an author and a date. The writer sets the author in the save panel. |
| A comment's text injects HTML or script in the HTML export. | The comment text and the quote are escaped. The page's Content Security Policy blocks scripts and every resource that is not embedded, as before. |
| A comment's text or the document injects structure in Word. | Comment text becomes pandoc `Str`, `Space` and `LineBreak` nodes, never Markdown or raw OpenXML. Comment spans in the document are removed, so they cannot collide with the app's ids. |
| A hostile document makes anchoring or export slow. | A document has at most 500 comments. A comment's text has at most 10,000 characters, and its quote at most 1,000. Anchoring, the highlights' lines and columns, and export run off the main thread. Finding the stored contexts is one pass over the text. textanchor gets 2 seconds in all each time the comments are resolved, and no quote whose longest word occurs more than 100 times. The Word export converts pandoc's positions with a table per line and places each comment by binary search; the HTML export marks comments in one pass with a binary search per comment. The test `largestInputExportsInBoundedTime` exports 500 comments of the longest text and quote on a 1 MB line. |
| A stored comments file is malformed or too large. | A file over 32 MB, or one that is not a regular file, is not read. The Comments tab tells the writer. One that does not decode counts as broken and gives no comments. Comments over the limits are left out. Before the app writes over such a file, it keeps a copy next to it with the extension `.broken`. |
| Two windows lose each other's comments. | Each write reads the file again and merges by id. |
| Notes outlive a deleted document. | Deleting the last comment, or Delete All, removes the file. At launch the app removes files of documents that are gone, and files that it cannot check and that were not used for 180 days; see Retention. |
| A symbolic link redirects the comments file. | The file is in the app's own Application Support folder, which the app creates. It is written atomically. The cleanup removes only regular files in that folder, and only files named `.json` or `.broken`. |

**Inputs and outputs.** Comments enter and leave the app by these paths only:

- In: the editor's selection and its Markdown (`commentSelection`), the sheet's text, the comments file in Application Support, and the document's Markdown that anchors resolve in.
- Out: the comments file and its `.broken` copy, the editor's highlights and their tooltips (`setFindings`), the Comments tab, and the HTML, PDF and Word exports when Include comments is on. The HTML export also passes the comments' ranges to `document-html.js` in JavaScriptCore, and the Word export passes the comment spans to pandoc.

The export of comments sends nothing over the network. pandoc runs in its WebAssembly sandbox with no file or network access, as before. Comments never go to a language model.

**Residual risks.**

- One textanchor resolve can take longer than the 2-second budget on a very large document, as the budget is checked between comments. It runs off the main thread, and a newer edit cancels the rest.
- A comment that the budget or the limit of 100 places skips is shown as outdated, or at the first place of its context, until a later resolve finds it.
- The comments file is read and written on the main thread when a document opens or a comment changes. The 32 MB limit bounds that work.
- JavaScriptCore renders a very long text slowly with or without comments: about 1 second per 100 KB in a debug test run. Comments add little to that.
- The cleanup cannot tell a document on a disk that is not connected from a deleted one when the disk's folder is gone; such files expire after 180 days without use.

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
- A move of the document loses its comments, and the cleanup at the next launch removes them.

## Code layout

- `DiagramStudioCore/DocumentComments.swift`: the comment type and its limits, locating (`CommentAnchoring`, `ContextSearch`), the store and its cleanup, and the offset map past diagrams.
- `DiagramStudioCore/WordComments.swift`: the comment spans in pandoc's JSON.
- `DiagramStudio/CommentSession.swift`: one per window; adds, edits and locates comments, and highlights them. `AppDelegate` starts the cleanup at launch.
- `DiagramStudio/CommentViews.swift`: the Comments tab and the sheet.
- `WebEditor/src/comments.js`: the Markdown range of the selection.
- `WebEditor/src/document-html.js`: the marks in the HTML export.

## Open questions

1. Should comments travel with the document, in a TextBundle, in the project folder by choice, or by an extended attribute?
2. Should a comment have replies?
3. Should OpenDocument export have comments too?
4. Should the retention period of 180 days be a setting?
