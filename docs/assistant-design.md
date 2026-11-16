# Assistant: design

Status: all seven phases built, 2026-11-04. The sections below describe what the app does; where the build differs from the first design, they say so.

## Goal

Diagram Studio gets an assistant that uses a language model (an LLM). The assistant helps people write. It does not write for them. It fixes diagrams that do not render, helps with findings of the writing checks, makes diagrams from a description, and coaches prose in English and Dutch.

Three rules hold for every feature:

1. **Nothing changes without the user.** The assistant proposes; the user accepts, edits or ignores. An accepted change is one undo step.
2. **Prose stays the user's.** For prose the default is a hint, a question or a list of points, not finished text. Finished alternatives appear only where the user asks for them, such as for one word or one sentence.
3. **Text leaves the Mac only when the user chose that.** The on-device and local providers are the default. A cloud provider needs a consent per provider, and the app sends only the part of the document that a request needs.

## Providers

One protocol in the app target, `AssistantProvider`, with one call that returns the whole answer. Streaming (for ghost text) and structured output (a JSON schema) come with the phases that need them. Four implementations:

| Provider | Where it runs | Notes |
|---|---|---|
| Apple on-device | On the Mac | Foundation Models framework, macOS 26 with Apple Intelligence on. `#available` check; the app keeps macOS 14 as its minimum. Small model, so best for word choice and hints, weak for PlantUML |
| Local server | On the Mac | Ollama, LM Studio, llama.cpp and others, through the OpenAI-compatible API on `localhost` |
| OpenAI-compatible cloud | Cloud | OpenAI, Mistral, OpenRouter and others. Same code as the local server, with a base URL and a key |
| Anthropic | Cloud | Messages API with the user's own key |
| Claude Code | Cloud | The user's `claude` command and its sign-in, without tools |

- Keys are stored in the Keychain, never in preferences or logs.
- Settings gets an **Assistant** tab: the provider, its address, key and model, Load Models and a Test button. When features arrive, each can get a provider of its own; for example, ghost text can use a local model while diagram fixes use a cloud model.
- The first request to a cloud provider shows a consent alert that names the provider and the host that gets the text. The consent is stored per provider and host, and can be withdrawn.
- A local server must be on this Mac (`localhost`, `127.0.0.1` or `::1`). A server elsewhere is an OpenAI-compatible service, which needs https and consent.
- **Activity** in the Assistant tab lists the recent requests: the time, the provider, the feature and the size of the text sent. The content is not kept.
- Requests have a timeout and can be stopped. Typing over the text that a request is about cancels it, as with the checks.
- The direct build is not sandboxed, so it needs no entitlement for the network. It needs `NSAllowsLocalNetworking` for `http://localhost`. An App Store build would need the network client entitlement; it could ship with the on-device provider only.

## Safety

- Model output is untrusted text. The assistant has no tools that act: it cannot run scripts, read files or change settings. A document that tries prompt injection can only cause a bad suggestion, which the user sees before anything changes.
- Diagram output goes through the normal renderer, with its sandbox, its `!include` rules and `SVGSanitizer`.
- The app never sends included files, front matter that the user marks private, or files outside the document.

## Features

### 1. Fix a diagram that does not render

When a diagram fails, the error view gets a **Suggest Fix** button: below the preview's error in a diagram file, and beside the error in the inspector for a Markdown diagram. Assistant > Suggest Fix does the same.

1. The app sends the diagram source, the error message and the engine (PlantUML or Mermaid).
2. The app renders the answer. When it still fails, the app sends the new error back, up to three times in all.
3. The app shows the change as a diff next to the rendered result. The user accepts or discards it.

The app renders answers without the document's folder (`renderCandidate`), so an answer cannot include local files and a render error cannot carry their text back to the model. A diagram that needs its includes to render cannot be fixed this way.

A failed fix says so and changes nothing. An answer that is the same code as the failing diagram is no fix. Accept replaces the code in the editor as one undo step, "Suggest Fix", and only when the code is still what the assistant read. In a Markdown document this works for the diagram that the inspector shows.

### 2. Help with check findings

A finding of the writing checks, such as a long sentence or a passive form, gets two items in the findings panel's context menu and VoiceOver actions:

- **Explain with Assistant**: what the problem is and what to try, in one or two short sentences. For example: "Split after 'install'; the second half is a new step."
- **Suggest Rewrites**: three rewrites of the sentence. The app runs Vale on each, with the document's configuration, and leaves out those that still have the finding's rule. When each still has it, the sheet shows them all and says so. Use replaces the sentence in the finding's paragraph as one undo step.

The sentence comes from the finding's paragraph in the editor (`findingContext`), split with `NLTokenizer`. The underline itself has no menu yet.

### 3. Make a diagram from a description

Assistant > Diagram from Description opens a sheet. The user describes the diagram and picks Mermaid or PlantUML. The app renders each answer, and retries on errors as in feature 1. The user sees the rendered diagram before it is inserted as a fence, or opened as a new document.

With a selection in a Markdown document, **Diagram from Selection** uses the selected text as the description, for example a list of steps that becomes a flowchart.

### 4. Prose coaching

These features help the user write in their own words.

**Plan panel.** The Plan tab of a Markdown document's inspector, next to Diagram and Findings; Assistant > Show Plan opens it. The first design called it the outline panel, but the sidebar already has an outline of the headings. The user writes a goal ("explain how exports stay private"), and the assistant answers with bullet points: what to cover, in what order, and open questions. It never answers with sentences to copy. **Check Coverage** marks which points the text now covers and which it misses. The user can add, delete and reorder points. The plan stays with the window, not with the file.

**Ghost text.** At the cursor, light grey text suggests where to go next: a few keywords or a short half sentence, not a finished paragraph. A setting chooses how it works:

- Off
- Hint only (default): the hint disappears when the user types, and cannot be accepted with one key
- Accept with Tab

Ghost text appears only after the user asks for it (Assistant > Suggest Next Words, `⌥⎋`) or, when the user turns it on, after a pause of two seconds at the end of a paragraph. Frequent requests suit a local model best. A request after a pause never asks for consent: a cloud provider without consent gets no such requests. The hint is a ProseMirror widget, so the document does not change; any edit or cursor move removes it, and Escape hides it. VoiceOver reads it through an announcement. Ghost text works in the Markdown editor only.

**Word and sentence help.** With a word or short phrase selected, **Suggest Words** (`⌃⌘W`) shows alternatives that fit the context, each with a short note on how it differs, like a thesaurus that reads the sentence. With a sentence selected, or the cursor in a sentence the user is struggling with, **Help with Sentence** (`⌃⌘H`) first asks what the user means when the sentence is unclear, then gives two or three options and says what each changes.

**Assistant checker.** A checker next to Vale and checker scripts. Its setting, Check on save, is in the Assistant tab rather than the Checks tab, because it needs a provider; Assistant > Check Document with Assistant runs it on demand. It reports what rules cannot find: unclear references, jargon for the reader, terms used in two ways, and a claim without support. It reports through `CheckerFinding`, so underlines, the findings panel, Ignore and the report work as for Vale. It differs from Vale in three ways:

- It runs on save or on demand, not after each pause in typing, because a request takes seconds and can cost money.
- It sends only paragraphs that changed since its last run, and keeps findings per paragraph by a hash of its text.
- Its prompt names what the built-in checks find, such as long sentences and passive voice, so the two do not report the same problem.

Its findings are notes, at the quote that the model gives; a quote that the paragraph does not have is dropped. The cache keeps the findings of the paragraphs that still exist.

### Language

The assistant answers in the language of the text, from `DocumentLanguage.detect`: the `lang` of the front matter when there is one, or else the language of the document. Dutch prompts ask for plain language at level B1, as the built-in Dutch rules do. The prompts are Markdown files in `DiagramStudioCore/Resources/Assistant`, one per feature, with sections such as `## system`, `## user` and `## retry` and placeholders such as `{{source}}`. `language.md` holds the rules for answering in the text's language, with an extra section for Dutch. The prompts are in English for each language, so there is one file per feature rather than per feature and language.

## Code layout

- `DiagramStudio/AssistantProvider.swift`: the request, the reply, errors, the protocol and `AssistantHTTP`.
- `DiagramStudio/AssistantProviders.swift`: the HTTP and on-device providers. `DiagramStudio/AssistantClaudeCode.swift`: the Claude Code provider.
- `DiagramStudio/AssistantService.swift`: settings, Keychain, consent and Activity. Every request goes through `AssistantService.send`.
- `DiagramStudio/AssistantSettings.swift`: the Settings tab and the consent alert.
- `DiagramStudioCore/AssistantPromptFiles.swift` and `Resources/Assistant`: the prompt files and how they are read and filled.
- `DiagramStudio/AssistantPrompts.swift`: the requests from the prompts, how answers are read (`AssistantReplies`), the sentence of a range and the line diff of a fix.
- `DiagramStudio/AssistantDiagrams.swift`: the render-and-retry loop of Suggest Fix and Diagram from Description.
- `DiagramStudio/AssistantChecker.swift`: the paragraphs, batches, cache and findings of the Assistant checker.
- `DiagramStudio/AssistantSession.swift`: one per window; it runs each feature and holds what the sheets and the Plan panel show.
- `DiagramStudio/AssistantSheets.swift`: the sheets and the Plan panel.
- The Assistant menu is in `DiagramStudioApp.swift`, with `AssistantActions` in `DocumentActions.swift`. The code stays in the app target: Quick Look and Spotlight do not use the assistant.
- `WebEditor/src/assistant.js`: the paragraph around the selection or a finding, replacements in it as one undo step, and ghost text as a widget decoration at the cursor that leaves the document unchanged.
- Tests use a fake provider with recorded answers, or fake closures for the loop. No test uses the network.

## Phases

Phase 1 was one merge.

1. Provider protocol, the four providers, the Assistant tab, the Keychain, consent and Activity (done)
2. Fix a diagram that does not render (done)
3. Help with check findings (Explain and Suggest Rewrites) and word and sentence help (done)
4. Diagram from description and from selection (done)
5. Plan panel and Check Coverage (done)
6. Assistant checker (done)
7. Ghost text (done)

Phases 2 to 7 were built and merged together.

Ghost text is last because it is the hardest in Milkdown and the most likely to feel intrusive.

## Open questions

1. Does the on-device model handle Dutch well enough for hints? Apple Intelligence must support Dutch on the Mac; test before relying on it.
2. Should the app show the cost of cloud requests? The APIs report tokens, so Activity could show an estimate.
3. Should the Shortcuts actions get assistant features, such as Fix Diagram?
4. Should prompts be editable by the user, as checker scripts are?
5. Is there a maximum on what the app sends in one request, such as 20,000 characters, after which it asks first?
