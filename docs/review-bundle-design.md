# Review bundles: design

Status: proposal, 2026-11-27. Reviewed once; this version includes the review's points.

## Goal

The writer can share a Markdown document with its comments, and get it back with other people's comments. Diagram Studio reads and writes textanchor's review bundle format, version 1 (`docs/bundle-format.md` in vloothuis/textanchor). A bundle is a zip file with the extension `.mdreview` that holds `manifest.json`, `document.md` and `comments.json`.

The format also solves two limits of the comments in `comments-design.md`: comments are lost when a document moves, and a comment cannot have replies.

## What the writer does

- **Open a bundle.** File > Open, a double-click in the Finder or a drop on the Dock icon opens a `.mdreview` file as a Markdown document. The editor shows `document.md`. The Comments tab shows the bundle's comments, with their authors and replies.
- **Edit.** The writer edits the text and adds, edits, resolves and deletes comments, as in a `.md` file. Comment changes are changes of the document: the title bar shows the edited state and autosave writes them. Edit > Undo undoes them; see Undo below.
- **Reply.** Each comment that starts a thread has **Reply…**. Replies are listed under their comment, indented, with author and date. Edit and Delete work on a reply; Resolve works on the thread.
- **Share a `.md` file with its comments.** File > Export > **Review Bundle…** writes a bundle of the document and all its comments, resolved ones included. The sheet says how many comments the bundle will hold. The `.md` file and its comments on this Mac stay as they are.
- **Get the Markdown out of a bundle.** For a bundle, File > Export > **Markdown Document…** writes `document.md` to a new file. Its comments stay in the bundle.
- **Merge.** File > **Merge Review…** chooses one or more copies of the open bundle that came back from reviewers. Their comments are added by the format's merge rule. A copy with a different document is refused in this version.

Save As keeps the file type: a bundle saves as a bundle, and a `.md` document as Markdown. Converting with Save As would have to copy comments between two stores while autosave keeps the original, and a bundle saved as `.md` would drop tombstones, unknown fields and other entries. The two exports above cover the same needs.

An orphaned comment shows its quote and "Text not found", as an outdated comment does today. The app never removes an orphaned comment by itself.

## Author

Each new comment and reply records an author. The author comes from a new setting, **Comment author**, in Settings > General, whose default is the macOS full name. The author must not be empty.

The app asks before the name first leaves the Mac. A sheet says that the name is stored in the file and travels with it, and lets the writer change it. It shows:

- before the first comment or reply in a bundle, because autosave writes the bundle without asking;
- before the first Review Bundle export;
- before the first Word export with comments.

The Word save panel keeps its Author field for comments without an author, with the setting as its value. Comments that have their own author, such as a reviewer's in a bundle, keep it.

## Where bundle comments live

A bundle's comments are part of the document: the document model (`DiagramDocument`) holds them next to the text, so the document's snapshot writes them, and the window's comment session reads and changes them there. The comments of a `.md` document stay in the store on this Mac, as today. The comment session works on either through one small interface: load, change, and save.

### Edited state

The web editors keep their own undo history, and an undo back to the saved text clears the edited state today (`ContentView.swift`, `model.onEdit`). In a bundle, that would hide unsaved comment changes, and closing the window would lose them. The document therefore counts text and comment changes apart, and clears the edited state only when both match the saved file.

### Undo

Comment actions use the window's undo manager, not the editor's, with names such as Undo Add Comment and Undo Delete Comment. Edit > Undo goes to the editor when it has the focus and has a step, and otherwise to the window's undo manager.

Every undo is a new change, so it wins against the stored copy under the merge rule:

- An undo of an edit or a status change writes the old value with `updated` set to now.
- An undo of a delete creates the comments again under new ids, because the tombstones of the old ids win every merge.

This holds for both stores, because the store on this Mac is written on every change.

## One comment model

The app has one comment model for both stores, the format's:

| Format field | Today | Change |
| --- | --- | --- |
| `id` | UUID | a string of 1 to 64 characters from `A-Z a-z 0-9 - _`. New ids are 16 hexadecimal digits from 64 random bits. Existing UUIDs are valid ids and stay. |
| `parent` | none | new; replies only |
| `author` | none | new; never empty in a write |
| `created`, `updated` | `created`, `modified` | `updated` is set by changes to the body, the status or a deletion only |
| `body` | `text` | renamed; plain text |
| `resolved` | `isResolved` | renamed |
| `deleted` | the window's set of deleted ids | a tombstone; see below |
| `anchor` | swift-textanchor's JSON | the format's wire form; see below |

### Anchors on the wire

swift-textanchor's own JSON reads a missing `paragraph_index` as 0 and leaves 0 out when it writes. In the format, a missing field means unknown, and 0 is the first paragraph. `TextAnchorBundle` therefore has its own wire form, as the Go package has: it writes `paragraph_index` only when it is known, 0 included, and reads a missing field as unknown (-1).

The store on this Mac moves to the same JSON as `comments.json`, with a `version` of 2. A file of version 1 is read with the old rule, a missing `paragraph_index` as 0, and written as version 2 on the next save. The heading that the app stores today for display comes from the anchor's `heading_context`, so it is dropped.

### Unknown data

The app keeps fields it does not know, in each comment and in the manifest, as their raw JSON text, and writes them back unchanged; re-encoding them could change their numbers. A bundle's other entries are copied back as they were, compressed, with their external attributes cleared, so a copied entry is never a symbolic link.

### Timestamps

- The reader accepts full RFC 3339, with or without fractional seconds and with any offset. Tools in JavaScript write milliseconds.
- The app writes whole seconds in UTC, as Go does.
- The merge compares at the precision it read. On a tie, it keeps its own copy, as Go's strict comparison does.
- A local change is stamped with the later of now and the comment's last change plus one second. A copy with a time in the future then cannot win every later merge against the writer's own changes.

### Deleting and merging

Deleting a comment writes a tombstone: `deleted` is true, the body is empty and the anchor is removed. Deleting a thread's first comment deletes its replies. The app shows no tombstones, and keeps them in both stores. They are small, and a window that stayed open for weeks could otherwise bring a deleted comment back.

All merges follow the format's rule: the union by id, where a tombstone wins and otherwise the later `updated` (or `created`) wins. This covers the merge of two windows' writes to the store, File > Merge Review, and the reload of a bundle that another app changed, such as the textanchor command line tool. It replaces today's rule that the window's own changes win.

### Anchors after an edit

One change searches at most 64 MiB of document text to re-anchor threads: each thread searches the whole document, so 10,000 threads in a large document would otherwise take hours. Threads past the limit keep their anchor. This applies to edits and to merges.

Today an anchor is never rewritten, so its context ages as the text changes. For bundles, the app refreshes anchors in its existing pass that locates comments off the main thread after a pause in typing. The pass is tied to a text revision. It writes a fresh anchor when the quote is unchanged, compared as UTF-8 bytes, or when textanchor matches the changed quote with a confidence of 0.9 or more. Otherwise it keeps the old anchor. A save writes the anchors of the last finished pass, and does no anchoring itself.

The store on this Mac gets the same refresh in a later phase.

## Limits

All limits count UTF-8 bytes, as the format does. The app applies the format's reference limits when it reads a bundle: 1,000 entries; `document.md` and `comments.json` 16 MiB each, uncompressed; `manifest.json` 64 KiB; 64 MiB of other entries, compressed; 10,000 comments and replies; a body of 64 KiB, an author of 1 KiB, an id of 64 characters; a quote of 16 KiB and other anchor fields of 4 KiB each. The same limits replace the store's limits of 500 comments and 10,000 characters.

The Go reader rejects a whole bundle when one comment breaks a limit, so the app must never write one that does:

- Add Comment refuses a selection over 16 KiB.
- A new anchor leaves out a context field over 4 KiB. A long paragraph without a full stop easily gives a sentence over 4 KiB. A heading over 4 KiB is left out with its paragraph index. A cut field would not match the document, so it would score worse than no field.
- The comment sheet stops at 64 KiB and says so; it does not cut the text silently.
- Before every write, the app checks the whole bundle with the same rules as its reader.

## Where the code goes

- **swift-textanchor** gets a new library product, `TextAnchorBundle`: a port of the Go `bundle` package. It reads, validates, merges and writes bundles, holds the limits and the wire form of anchors, and keeps unknown JSON as raw text. The Go and Swift versions are tested against the same fixture bundles.
- Zip reading and writing is part of that product, without a new dependency. See Zip below.
- **Diagram Studio** gets the bundle document kind, the comment interface over two stores, threads and replies in the Comments tab, the author setting and notice, and the merge command.

## Zip

Foundation has no zip API. The format needs only the store and deflate methods, so `TextAnchorBundle` reads and writes zip itself:

- It reads the central directory, and takes every entry's CRC and sizes from it. Go's writer sets the data descriptor flag on every entry, so the local headers hold zeros.
- It checks every offset and length against the file's size before it reads, and checks each local header's name and method against the central directory.
- It accepts ZIP64 fields, which Info-ZIP writes in streaming mode and Go reads, but only with values within the limits.
- It inflates with its own decoder in Swift, which stops at the entry's limit. It requires the end of the stream and that every compressed byte was used. The Compression framework is not used for reading: `compression_decode_buffer` cuts the output at the buffer's size without saying so, and the framework is missing on Linux, where the package's tests also run.
- It checks each known entry's CRC-32 and its real size against the central directory, as Go's reader does.
- It writes entries with the deflate method, with sizes and CRC in the local headers. It uses the Compression framework to deflate, and stores an entry when deflate does not make it smaller. On Linux it stores every entry.
- It writes no extra fields and no file attributes.

## Document type

The app declares the type as an imported type, because textanchor owns the format: extension `mdreview`, media type `application/vnd.textanchor.review+zip`, conforming to `public.data` and `public.composite-content`. It does not conform to `public.zip-archive`, so Archive Utility does not claim it. The app's document type for it has `LSHandlerRank` Default, not Owner. The format names no identifier; this design proposes `io.github.vloothuis.textanchor.review` and asks for it to be added to the format.

Before it reads a bundle's contents, the app checks the file's size against the sum of the limits. The document system otherwise loads the whole file into memory first.

The app opens a bundle as a Markdown document in the editor of Markdown documents. Diagrams, front matter, find, checkers and export work as for a `.md` file.

## Base folder

A `.md` document reads images and PlantUML includes from its own folder. A bundle is a file that came from someone else, often in Downloads, and it holds no images in version 1. So a bundle has no base folder: relative images show as links, and includes fail with a note. Export of a bundle embeds no local files. A writer who works in their own bundle loses images this way; a later choice, "Use images from folder…", could allow one folder.

## Untrusted text

Authors, bodies, quotes and headings in a bundle come from other people. One sanitiser shows control characters, format characters (Unicode category Cf) and line separators in them as visible escapes, except the zero-width joiner, which emoji need. The Comments tab, the comment sheet's quote, error messages and the HTML, PDF and Word exports all use it. The writer edits the raw text, so a body keeps its characters. Bodies show as plain text, so they hold no links.

## Export of a bundle

HTML, PDF and Word export of a bundle work as for a `.md` document, with Include comments. The comment list of HTML and PDF shows each comment's author, and its replies under it. Word gets each comment's author; its replies follow in the comment's text, one paragraph each, as "Author: text", because pandoc writes no Word replies.

## Threat model

**Assets.** The writer's files and notes. The writer's name. The writer's trust in what the app shows.

**Trust boundary.** A bundle comes from other people, by mail or chat. Everything in it is untrusted: the zip structure, entry names and sizes, the JSON, the document, the comments and their authors.

| # | Threat | Mitigation |
|---|---|---|
| B1 | **Zip bomb.** A small file expands to gigabytes. | The file's size is checked before it is read. Each known entry is inflated through a counter that stops at its limit; header sizes are not trusted. Other entries are kept compressed, with a cap on their total size. |
| B2 | **Malformed zip.** Overlapping entries, offsets past the end, a central directory that disagrees with the local headers, a truncated deflate stream, a wrong CRC. | Offsets and lengths are checked against the file's size before any read. Local headers must match the central directory. A stream must end and use all its bytes. CRC-32 and sizes are checked. ZIP64 values must be within the limits. Fuzz tests run the reader on mutated bundles. |
| B3 | **Path traversal and links.** An entry named `../../.zshrc`, or an entry marked as a symbolic link. | Entries are never written to disk by name. The app reads three fixed names and copies other entries back into the bundle only, with their external attributes cleared. |
| B4 | **Ambiguous bundle.** Two entries named `document.md`, or `Document.md` and `./document.md`, so two tools show different documents. | Names that repeat after ASCII case folding and path cleaning are rejected, as in the Go reader. Encrypted entries and methods other than store and deflate are rejected. |
| B5 | **Malformed JSON.** Duplicate keys, lone surrogate escapes, numbers such as `1.0`, deep nesting. | The reader follows Go's behaviour on each case, checked by shared fixtures. It builds values only for the fields it knows; it checks the syntax of other values without recursion and keeps their bytes once. So nesting can reach Go's limit of 10,000 levels, and memory stays in proportion to the file. It rejects a key that matches a known field only without regard to case, such as `Body`: Go reads it as the field, but writes it back as an unknown field, so one file would say different things to each reader. A tombstone drops unknown fields, which may hold content. A file may hold at most 300,000 JSON fields, so the worst `comments.json` takes about 50 MB to read. It rejects times outside the years 0 to 9999, which Go reads but cannot write. |
| B6 | **Hostile Markdown.** The document tries to run script, load remote content or read local files. | The document goes through the same editor, renderers, SVG sanitiser and content security policies as any `.md` file. A bundle has no base folder, so it cannot reach images or includes next to it. |
| B7 | **Spoofed or hidden text.** Bidirectional overrides or invisible characters in an author, a quote, a heading or a body; an author who claims to be someone else. | One sanitiser for display and export. Bodies show as plain text. An author is a claim; the format has no signatures. |
| B8 | **A timestamp in the future** makes a hostile copy win every merge. | A local change is stamped after the comment's last change. |
| B9 | **Slow bundle.** 10,000 comments with long quotes make anchoring slow. | Anchoring runs off the main thread, as today, and stops when the window closes. Saving does no anchoring. |
| B10 | **The writer's name leaves the Mac.** | The author setting, and a notice before the name is first written to a bundle or a Word export. |
| B11 | **Lost comments.** A merge, an undo or a window close drops comments. | Tombstones win merges and are kept. Undo is a new change. The edited state counts comment changes. Orphaned comments stay and show. Anchors are rewritten only at a confidence of 0.9 or more. Writes are atomic, through the document system. |
| B12 | **Bundles that other tools reject.** The app writes a field over a limit, an empty author, or an anchor that Go reads differently. | Limits in UTF-8 bytes, long context left out, a check before every write, the format's wire form for anchors, and shared fixtures. |
| B13 | **Data from other tools lost.** | Unknown fields are kept as raw JSON, and unknown entries as they were. |
| B14 | **Private notes shared by mistake.** | Export > Review Bundle says how many comments the bundle will hold. Share, Quick Look and other exports of a `.md` file never make bundles. |

Out of scope, as in the format: confidentiality and integrity of bundles (no encryption, no signatures).

## Design review

The first version was reviewed before any code was written. The review changed these points:

- swift-textanchor's JSON gives `paragraph_index` the opposite meaning of the format; `TextAnchorBundle` has its own wire form, and the store's migration reads the old rule.
- Limits count UTF-8 bytes, long context is left out, the author is never empty, and each write is checked, so Go never rejects a bundle from the app.
- The edited state counts comment changes, so an undo in the editor cannot hide them.
- Undo is a new change under the merge rule; an undo of a delete uses new ids.
- Timestamps: fractional seconds, whole seconds on write, ties, and times in the future.
- Zip: sizes from the central directory, CRC checks, streaming inflate with an end check, ZIP64 within limits, and cleared attributes on copied entries.
- The file size is checked before the document system reads the file.
- Save As no longer converts between `.md` and `.mdreview`; Export > Review Bundle and Export > Markdown Document do.
- The author notice comes before the name is first written, not before the first save.
- Fresh anchors come from the pass off the main thread, compared as bytes.
- Tombstones are kept; the 30-day expiry is gone.
- One sanitiser covers quotes, headings, authors and exports.
- The type's handler rank is Default.

## Alternatives considered

- *ZIPFoundation for the zip code.* A well-known library, but it adds a dependency, and limit checks and name rules would sit partly in its code. The format needs only store and deflate.
- *Only Export and Import, no bundle document.* Simpler, but then a reviewer's comments need an import step, and edits made in the bundle would go nowhere.
- *Comments of a bundle in the store on this Mac.* They would be lost when the bundle is sent, which is the point of the format.
- *The bundle code in Diagram Studio.* Faster to build, but no other Swift tool could use it, and the Swift and Go readers could drift apart.
- *Save As between `.md` and `.mdreview`.* See What the writer does.

## Phases

1. `TextAnchorBundle` in swift-textanchor, with fixtures shared with the Go tests.
2. One comment model: ids, authors, tombstones, timestamps, the merge rule, store version 2, undo as a new change.
3. The bundle document type: opening, saving, the edited state, Export > Review Bundle and Export > Markdown Document, the author setting and notice, fresh anchors. The app saves bundle data through the document system, not with `ReviewBundle.write(to:)`: that writes a temporary file next to the target, which the App Sandbox may refuse.
4. Replies, in the Comments tab and in exports.
5. File > Merge Review, and reload with the merge rule.

Later: fresh anchors for the store on this Mac, merging copies with a different document, and images from a folder.

## Open questions

1. Which type identifier should the format name?
2. Should Quick Look and Spotlight handle bundles? Quick Look could show the document with its comments.
3. Should a later version of the format hold images, so that a document with images can travel?
4. Should a body be rendered as Markdown? Version 1 shows plain text.
