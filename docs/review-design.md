# Review mode: design

Status: proposal, 2026-11-10. Nothing is built yet.

## Goal

Review mode gives a document that is (mostly) done the treatment that an editor gives it before publishing. The user picks one or more reviewers. Each reviewer reads the whole document for its own audience and goal, gives a verdict, and leaves comments that point to the passages and sections they are about. The user works through the comments and asks for a new round, until the reviewers agree that the document is ready.

Review mode differs from the writing checks and the Assistant checker:

| | Writing checks (Vale) | Assistant checker | Review mode |
|---|---|---|---|
| Reads | Each sentence | Each changed paragraph | The whole document |
| When | While typing | On save or on demand | On demand, near the end |
| Finds | Rule violations | Unclear references, jargon, terms, claims | Structure, gaps, consistency across sections, diagrams against text, fit for the audience |
| Who decides what matters | The rules | One fixed prompt | Reviewers that the user defines |

The three rules of the assistant (`assistant-design.md`) apply:

1. **Nothing changes without the user.** Reviewers comment; they do not edit. A follow-up that changes text is one undo step.
2. **Prose stays the user's.** A comment names a problem, asks a question or gives a hint. For a small edit it may suggest text that replaces its quote, such as a better term or a clearer sentence. The editor shows a suggestion as a tracked change: the quote is struck through and the suggested text follows it, with Accept and Reject. The text does not change until the writer accepts. Accept is one undo step and marks the comment as addressed. Reject drops the suggestion and keeps the comment open. **Suggest edits** in the review sheet asks the reviewers to write an edit wherever a change of the quoted text fixes the comment. Without it, most comments have no suggestion. Accept All applies every suggestion as one undo step; of two suggestions for the same text it applies the first. **Suggest Fix** in a comment's menu asks its reviewer for the edits that fix a comment without a suggestion, such as a comment about the whole document. It sends the comment and the document. Each edit comes back as a comment with a suggestion at its quote. When no edit of the text can fix the comment, the comment shows the reviewer's note.
3. **Text leaves the Mac only when the user chose that.** A review sends the whole document, so the review sheet says how much text goes to which provider before it starts.

## Reviewers

A reviewer is a Markdown file with front matter. The user can read, copy, edit and share it, and keep it in Git.

```markdown
---
name: Security Reviewer
audience: The CISO of a customer, who decides whether to approve the design
goal: Decide whether the design is safe to approve
strictness: strict
model: strong
---
## focus
- Which data leaves the system, and where it goes
- Who can reach each part, and how they sign in
- What happens when a part fails or is attacked
- Claims about security that have no source or test

## reference
Our policy says that personal data stays in the EU, ...
```

- **name**: shown in the sheet, the Review tab and the report.
- **audience** and **goal**: who reads the document and what they must be able to do after reading it.
- **strictness**: `gentle`, `normal` or `strict`. It sets how small a problem must be before the reviewer leaves it out.
- **model**: optional, `any` (the default) or `strong`. A reviewer does not name a provider or a model. `strong` only makes the sheet warn when the review provider is a small model, such as the on-device one.
- **focus**: what this reviewer looks for, as a list.
- **reference**: optional text that the reviewer may use, such as a glossary, a style guide or a policy excerpt. At most 20,000 characters.

The app fills the rest of the prompt: the answer format, the rules for quotes, and `language.md`.

### Where reviewers live

- **The user's reviewers**: in the app's Application Support folder, in `Reviewers`. Settings manages them.
- **Project reviewers**: in `.diagramstudio/reviewers/` of the project folder. The app finds the project folder the way it finds `.vale.ini`: from the document's folder upward. A team shares reviewers through Git this way. A project reviewer with the same name as one of the user's wins for documents in that project, and the sheet shows where each reviewer comes from.

### Starters

The app ships five reviewers to copy: First-time Reader, Domain Expert, Editor (plain language, English and Dutch), Security Reviewer and Decision Maker. The starters cannot change; Duplicate makes an editable copy. Users are expected to make their own.

### The reviewer editor

The Reviews tab of Settings lists the reviewers with their source. The editor has a field per front-matter key and a text area for focus and reference. **Try** runs the reviewer on a short sample document and shows its comments, so the user can tune the focus without a real document.

## Provider

Settings gets one **review provider**, separate from the default assistant provider. A strong cloud model can then do reviews while a local model does ghost text. "Same as assistant" is the default. Changing the provider changes one setting; no reviewer needs to change.

Consent works as for every assistant request: per provider and host, asked before the first request, shown in Activity.

## Running a review

Assistant > **Review Document…** (`⌥⌘R`) opens a sheet with:

- The reviewers, as a list with check boxes, grouped by source. The last selection is remembered per document.
- What will be sent: the number of characters, the provider and the host, and the number of requests (one per reviewer).
- A note when the document has open findings of the writing checks: "12 findings remain. Reviewers do not repeat what the checks find." Review can start anyway.
- A warning when a reviewer has `model: strong` and the review provider is small.

Start sends one request per reviewer. One reviewer per request keeps each reviewer in its role and lets requests run side by side; a local server gets them one at a time. The Review tab shows the progress per reviewer, and each request can be stopped.

### What a request holds

- The reviewer's prompt.
- The document's outline (the headings, numbered).
- The document, with diagram fences as their source and a label such as `[diagram 3: PlantUML sequence, under "Sign-in"]`. The model can then compare a diagram with the text.
- The readability figures and the rules of the writing checks that are on, so reviewers do not report long sentences or passive voice.
- In a later round: the reviewer's earlier comments and their status.

Front matter that the user marks private, included files and files outside the document are never sent.

### Long documents

A document that does not fit the provider's context, or is longer than 100,000 characters, is reviewed in two passes. The first pass asks for a short summary of each top-level section. The second pass sends the outline, all summaries, and the full text of the sections, a few at a time. The sheet says when this happens, because it takes more requests.

### The answer

Each reviewer answers with JSON:

```json
{
  "verdict": "ready" | "changes" | "not-ready",
  "summary": "Two or three sentences.",
  "points": ["The three most important points, in order"],
  "comments": [
    {
      "heading": 4,
      "quote": "the exact words, at most twelve",
      "kind": "structure" | "gap" | "consistency" | "diagram" | "audience" | "claim" | "link",
      "severity": "major" | "minor" | "note",
      "message": "One or two sentences for the writer.",
      "question": "Optional question for the writer.",
      "suggestion": "Optional text that replaces the quote.",
      "related": [2, 7]
    }
  ]
}
```

`heading` and `related` are numbers from the outline that the request sent. `quote` may be absent for a comment about a whole section. `suggestion` is kept only for a comment whose quote was found; most comments have none.

With high effort, Claude's thinking counts toward the answer's token limit. A review therefore asks for up to 32,000 tokens from Anthropic and Claude Code, and up to 16,000 (12,000 for Review Again) from other providers, whose models often stop at 16,384.

### Anchoring

The app uses [swift-textanchor](https://github.com/vloothuis/swift-textanchor) to tie comments to text. It is a Swift port of the Go library textanchor. An **anchor** describes a span of text by its quote, the text just before and after it, its heading and its paragraph. An anchor still finds its span after the document is edited. When it cannot find the span with enough confidence, it says so; it does not guess.

The app checks every comment against the document before it shows it:

- A `heading` that is not in the outline drops the comment.
- The app looks for a `quote` with `Anchor(quote:headingContext:)`, resolved in the document. This allows for small differences, such as other line breaks or a mistyped word. The match must lie in the comment's section.
- When there is no match in that section, the comment is attached to the section's heading, marked "quote not found". It is not dropped, because a comment on structure is still useful.
- A `related` number that is not in the outline is dropped from the list.

For each quote that it finds, the app creates a full anchor from the matched range with `Anchor(document:utf16Range:)`. That anchor is the comment's location. A comment without a quote is located by its heading's text only.

After an edit, and when a document opens, the app resolves every location again. It prepares the document once, as an `AnchorDocument`, and resolves all anchors against it, after a short pause in typing. This runs off the main thread, because `AnchorDocument` is `Sendable`. An anchor whose text is unchanged resolves in under a millisecond. One that needs a close match can take up to about 0.2 s in a document of 100,000 characters.

- A resolved anchor moves the comment and its highlight to the new range.
- An orphaned anchor makes the comment **outdated**. The comment stays at its section, as GitHub keeps an outdated review comment, and shows its quote so the user sees what it was about.

An edit of the quoted text addresses the comment. When the words at the anchor are not the words that the reviewer read, or the anchor is outdated, an open comment becomes **addressed** by itself. Other white space is not a change. When the text is as it was again, as after Undo, the comment opens again. A comment that the user reopens, or that the reviewer keeps open in Review Again, stays open while its text stays edited. Comments without a quote do not follow edits, because no passage tells whether an edit was about them.

The Review tab lists only open comments by default, and the editor highlights only their quotes. The tab says how many comments are hidden; All shows them dimmed, with their status.

The editor's ranges are UTF-16 offsets, so the app uses the UTF-16 forms of the API. The library is a package dependency of `DiagramStudioCore`. Only its `TextAnchor` library is used, which has no dependencies of its own. Its MIT notice goes in `Resources/Notices`.

## The Review tab

A tab of the inspector, next to Diagram, Findings and Plan. From top to bottom:

1. **Verdicts**: a line per reviewer with its verdict and summary, and the overall state, such as "2 of 3 reviewers: ready after changes". Clicking a reviewer shows its three points.
2. **Comments**, grouped by section (default), by reviewer or by kind, with a filter field and a filter per reviewer and status. Each comment shows its reviewer, kind, severity, message, question and suggestion, with Accept and Reject for the suggestion. The related sections are links.
3. **Rounds**: the history, with the date, the reviewers, the provider and model, and the counts per status.

Clicking a comment selects its quote in the editor, or scrolls to its heading, as the findings panel does. A related-section link scrolls to that heading through the outline's targets. The quotes get a highlight in the editor while the tab is open: a decoration, as for ghost text, so the document does not change.

### Comments from more than one reviewer

When two reviewers comment on the same text (their resolved ranges overlap), or on the same section without a quote, the comments become one thread with each reviewer's message. A thread with more than one reviewer shows the count, because agreement is a sign that the point matters.

When reviewers disagree about the same passage, for example "too shallow" against "too dense", the thread is marked **conflict**. The app does not resolve it: the conflict tells the writer that the document serves two audiences and must choose, or split.

The app decides "same" by location only. It does not ask the model to merge comments.

### What the user does with a comment

- **Addressed**: the user changed the text.
- **Dismiss**, with an optional reason that the next round sends to the reviewer, such as "out of scope for this document".
- **Copy**.
- Follow-ups that already exist, where they apply: Help with Sentence for a quote, Suggest Fix for a diagram that does not render, and **Insert Link** for a `link` comment, which adds a Markdown link to the related heading as one undo step.

Every action is also a VoiceOver action of the row.

## Rounds

**Review Again** in the Review tab starts the next round with the same reviewers. For each reviewer it sends:

- The open, addressed and dismissed comments, with the dismiss reasons.
- The current text of the sections that those comments are about, with the outline.

The reviewer answers per comment: `resolved`, `still-open` with a short reason, or `withdrawn`. It may add new comments only for those sections. A round like this costs much less than a full review and works like a second round with an editor.

**Full Review** starts a new round on the whole document; earlier comments go along as context, so a reviewer does not repeat what was dismissed. A reviewer raises its other comments again when they still apply, often in other words. Such a repeat does not become a second comment: the earlier comment takes its text, location and status. A comment repeats an earlier one of the same reviewer and section when their quotes share a passage, or when neither has a quote and their messages share enough words. A repeat of a dismissed comment is dropped.

A round is done when every reviewer has the verdict `ready` and no comment is open. The tab then says so; the app does not block anything.

## Storage

A review runs over days, so it must outlive the window.

### Plain Markdown (default)

Reviews go in the project folder, in `.diagramstudio/reviews/`, as one JSON file per document, named after the document's path relative to the project folder, such as `docs/design.md.json`. The user chooses whether Git tracks it or ignores it. The first time, the app asks before it creates the folder.

A document outside a project, or in a folder that cannot be written, keeps its reviews in the app's Application Support folder, keyed by a bookmark of the file. Copies of the file lose them there; the Review tab says where the review is stored.

### TextBundle (optional)

The app opens and saves [TextBundle](https://textbundle.org) (`.textbundle`), an open format that Bear, Ulysses, iA Writer and others support. A TextBundle is a folder that macOS shows as one file:

- `text.md`: the document, in plain Markdown
- `assets/`: images
- `info.json`: metadata; the app's own settings go under the key `com.adaptiveconstant.diagramstudio`
- `reviews/`: the review rounds, in the same JSON as above

File > **Save as TextBundle…** turns a Markdown document into a bundle. It suits a document that goes through a publishing flow: the text, its images and its review history stay together, and other Markdown apps can still open it. Plain `.md` stays the main format.

### What a stored review holds

The reviewers' names and a hash of each reviewer file (so the tab can say that a reviewer changed since the round), the rounds, the comments with their statuses, and the provider and model per round.

A comment's location is its section's heading text and, when it has a quote, its anchor, in the JSON of textanchor: `quote`, `prefix`, `suffix`, `containing_sentence`, `heading_context` and `paragraph_index`. Other tools that use textanchor, in Go or Swift, can read these locations. The file does not hold the document's text, apart from the quotes and about 50 bytes of text around each.

## Report

**Review Report…** in File > Export saves the last round as Markdown: the document's name, the date, the reviewers and their verdicts, the comments by section with their status and dismiss reasons, and the rounds. It can go with the publication as a record of the review.

## Safety

- A reviewer file from a project is untrusted. It can only change the prompt; it cannot pick the provider, skip consent, or make the app read files. The sheet shows each reviewer's source.
- The document is untrusted too. A document that tries prompt injection can only cause bad comments, which the user reads before anything changes.
- Comments are plain text. The only links in the tab are links to headings of the document.
- The size of a reviewer's reference text and of each answer has a maximum.

## Code layout

- `DiagramStudioCore/Reviewer.swift`: the reviewer file, its front matter and sections, how it is read, and where reviewers are found.
- `DiagramStudioCore/ReviewAnchoring.swift`: matching headings to the outline, finding quotes and resolving locations with swift-textanchor, threads, and outdated locations. Pure functions, tested without a provider.
- `DiagramStudioCore/ReviewStore.swift`: the JSON of a review, the project folder, the Application Support fallback and TextBundle.
- `DiagramStudioCore/Resources/Assistant/review.md`, `review-again.md` and `review-summary.md`: the prompts.
- `DiagramStudioCore/Resources/Reviewers/`: the starters.
- `DiagramStudio/ReviewSession.swift`: one per window; runs the requests, holds the rounds.
- `DiagramStudio/ReviewPanel.swift` and `ReviewSheet.swift`: the tab and the sheet.
- `DiagramStudio/ReviewerSettings.swift`: the Reviews tab of Settings and Try.
- `WebEditor/src/review.js`: the highlights and Insert Link.

## Phases

1. Reviewer files, the starters, the Reviews tab of Settings with Try, and the review provider setting
2. The review sheet, one round, anchoring, the Review tab and jumping to comments
3. Storage in `.diagramstudio/reviews/`, statuses and outdated comments
4. Review Again and the rounds history
5. Threads, agreement and conflicts
6. Long documents in two passes
7. Follow-ups (Insert Link and the others) and the report
8. TextBundle

Phases 1 to 3 make a review that is useful on its own. TextBundle is last, because it touches opening and saving documents, which the rest does not.

## Open questions

1. Should the user be able to reply to a comment, as in a conversation, before the next round? That makes a request per reply.
2. Should a project be able to require reviewers, such as a check before a release that every document has a round with `ready` from the Security Reviewer?
3. Should rounds show their cost, from the tokens that the APIs report?
4. Can the on-device model do a useful review of a short document, or should the sheet refuse it?
5. Should Live View viewers see the review comments, so a human reviewer can join a round?
6. A highlight that spans paragraphs or list items must be split per block. The `QuoteFind` library of swift-textanchor does this, but it depends on swift-markdown. Is that dependency worth it, or should `review.js` split the highlight in the editor?
