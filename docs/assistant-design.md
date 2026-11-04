# Assistant: design

Status: phase 1 built, 2026-11-04. The other phases are not started.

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

When a diagram fails, the error view gets a **Suggest Fix** button.

1. The app sends the diagram source, the error message, the failing line, the engine (PlantUML or Mermaid) and its version.
2. The app renders the answer. When it still fails, the app sends the new error back, up to three times in all.
3. The app shows the change as a diff next to the rendered result. The user accepts or discards it.

A failed fix says so and changes nothing. In a Markdown document this works for each diagram fence.

### 2. Help with check findings

A finding of the writing checks, such as a long sentence or a passive form, gets **Help** in the findings panel and in the underline's menu. Help offers two levels:

- **Hint** (default): what the problem is and what to try, in one or two short sentences. For example: "Split after 'install'; the second half is a new step."
- **Alternatives**: two or three rewrites of the sentence. The app runs Vale on each and leaves out those that still have the finding. Accepting one uses the same path as the panel's Fix.

### 3. Make a diagram from a description

Insert > Diagram from Description opens a sheet. The user describes the diagram and picks Mermaid or PlantUML. The app renders each answer, and retries on errors as in feature 1. The user sees the rendered diagram before it is inserted as a fence, or opened as a new document.

With a selection in a Markdown document, **Diagram from Selection** uses the selected text as the description, for example a list of steps that becomes a flowchart.

### 4. Prose coaching

These features help the user write in their own words.

**Outline panel.** A side panel next to the findings panel. The user writes a goal ("explain how exports stay private"), and the assistant answers with bullet points: what to cover, in what order, and open questions. It never answers with sentences to copy. **Check Coverage** marks which points the text now covers and which it misses.

**Ghost text.** At the cursor, light grey text suggests where to go next: a few keywords or a short half sentence, not a finished paragraph. A setting chooses how it works:

- Off
- Hint only (default): the hint disappears when the user types, and cannot be accepted with one key
- Accept with Tab

Ghost text appears only after the user asks for it (`⌥⎋`) or, when the user turns it on, after a pause at the end of a paragraph. Frequent requests suit a local model best.

**Word and sentence help.** With a word or short phrase selected, **Suggest Words** shows alternatives that fit the context, each with a short note on how it differs, like a thesaurus that reads the sentence. With a sentence selected, or the cursor in a sentence the user is struggling with, **Help with Sentence** first asks what the user means when the sentence is unclear, then gives two or three options and says what each changes.

**Assistant checker.** A new checker in the Checks tab, next to Vale and checker scripts. It reports what rules cannot find: unclear references, jargon for the reader, terms used in two ways, and a claim without support. It reports through `CheckerFinding`, so underlines, the findings panel, Ignore and the report work as for Vale. It differs from Vale in three ways:

- It runs on save or on demand, not after each pause in typing, because a request takes seconds and can cost money.
- It sends only paragraphs that changed since its last run, and keeps findings per paragraph by a hash of its text.
- It is told what the Vale style already checks, so the two do not report the same problem.

### Language

The assistant answers in the language of the text: the `lang` of the front matter when there is one, or else `NLLanguageRecognizer` per paragraph. Dutch prompts ask for plain language at level B1, as the built-in Dutch rules do. The prompts are files in `Resources/Assistant`, one per feature and language, so they can be read, tested and changed without code.

## Code layout

- `DiagramStudio/AssistantProvider.swift`: the request, the reply, errors, the protocol and `AssistantHTTP`.
- `DiagramStudio/AssistantProviders.swift`: the four providers.
- `DiagramStudio/AssistantService.swift`: settings, Keychain, consent and Activity. Every request goes through `AssistantService.send`.
- `DiagramStudio/AssistantSettings.swift`: the Settings tab and the consent alert.
- Later phases add the prompts in `Resources/Assistant`, the render-and-retry loop, the outline panel and the menu commands. The code stays in the app target: Quick Look and Spotlight do not use the assistant.
- `WebEditor/src/assistant.js`: ghost text and the word popover. CodeMirror shows ghost text as a widget decoration; Milkdown (ProseMirror) as a widget decoration at the cursor that leaves the document unchanged.
- Tests use a fake provider with recorded answers. No test uses the network.

## Phases

Each phase is one merge.

1. Provider protocol, the four providers, the Assistant tab, the Keychain, consent and Activity (done)
2. Fix a diagram that does not render
3. Help with check findings (Hint and Alternatives) and word and sentence help
4. Diagram from description and from selection
5. Outline panel and Check Coverage
6. Assistant checker
7. Ghost text

Ghost text is last because it is the hardest in Milkdown and the most likely to feel intrusive.

## Open questions

1. Does the on-device model handle Dutch well enough for hints? Apple Intelligence must support Dutch on the Mac; test before relying on it.
2. Should the app show the cost of cloud requests? The APIs report tokens, so Activity could show an estimate.
3. Should the Shortcuts actions get assistant features, such as Fix Diagram?
4. Should prompts be editable by the user, as checker scripts are?
5. Is there a maximum on what the app sends in one request, such as 20,000 characters, after which it asks first?
