# Diagram actions: design and threat model

Status: built, 2026-12-01.

## Goal

Assistant > Diagram Actions offers changes to a diagram as pictures to choose from. The actions are:

- **Simplify**: fewer nodes and less detail, with the same meaning.
- **Change Layout**: another direction or grouping.
- **Alternatives**: the same idea as other diagram types, such as a sequence diagram as a state diagram.
- **Custom actions**: a name and an instruction that the user writes in Settings > Assistant.

## Design

1. The action reads the diagram's source: the diagram file's source editor, or the inspector's editor of a Markdown diagram. A selection in that editor limits the action to the selected lines; without a selection it takes the whole diagram. Alternatives always takes the whole diagram, because a new diagram type cannot replace a part.
2. The app sends one request to the configured provider (feature `diagramActions`, prompt `diagram-action.md`). It asks for three candidates, each in its own fenced code block under a short title.
3. The app puts each candidate in place of the selection and renders the result with `renderCandidate`. A candidate that fails gets the Suggest Fix loop (`fix-diagram.md`) for up to two more tries. Candidates that still fail, and candidates that equal the original, are left out. When none is left, an alert says so and nothing changes.
4. A sheet shows the candidates as thumbnails with their titles. Choosing one replaces the whole editor text with `replaceText`, as one undo step named after the action, and only when the text is still what the assistant read. Cancel and Esc close the sheet and change nothing.

The code is in `AssistantDiagramActions.swift` (parsing, splicing, settings), `AssistantSession` (the run and the choice) and `AssistantSheets.swift` (the picker).

## Threat model

| Asset or entry point | Threat | Control |
|---|---|---|
| Model answers | Untrusted text that tries to read local files through `!include`, `!import` or URLs, or that carries script in its SVG | Candidates render with `renderCandidate`, without the document's folder, so includes of local files fail. PlantUML runs in its sandbox and the SVG goes through `SVGSanitizer`, as for Suggest Fix. Thumbnails use the same `SVGPreview` |
| Model answers | Very large or many answers that slow the app | The service limits answers to 4 MB. The app takes at most 3 candidates, each at most 20,000 characters, and renders them one at a time |
| The document | A change without the user's consent | Only the user's click on a candidate changes the text, as one undo step, and only when the editor still holds the text that was sent |
| Text sent to the provider | More text than needed leaves the Mac | The request holds the diagram source, the selection, the action's instruction and render errors of candidates. Errors come from renders without the folder, so they carry no text of included files. Cloud providers ask for consent first, as for every feature |
| Custom actions | An instruction that the user did not write | Custom actions come only from Settings. They are stored in the preferences (`assistantDiagramActions`), with at most 20 actions, names of 60 characters and instructions of 2,000 characters |
| Prompt injection in the diagram | Labels that tell the model to do something else | The model has no tools. The worst result is a bad candidate, which the user sees before anything changes |
| Cost | Retries multiply requests | One request for the candidates, plus at most two fix requests for each failing candidate: at most 7 requests per action |

## Design review

- **Reuse.** The action reuses `AssistantDiagramLoop` for retries, `renderCandidate` for safe rendering and `replaceText` for the guarded undo step. The web editor needs no change: the selection comes from the editor's `viewState`.
- **Selections.** CodeMirror counts offsets in UTF-16 units, as `NSString` does, so the splice uses `NSString`. A selection that the user changes while the request runs does not matter, because the choice replaces the whole text that was read.
- **Markdown.** The action works on the diagram that the inspector shows. Replacing that code updates the fence, as Suggest Fix does. A diagram fence must be in the inspector first.
- **Limits.** Mermaid can only become Mermaid and PlantUML only PlantUML, so a fence keeps its language. Thumbnails are 260 by 220 points and fit the diagram, so a large diagram shows small.
- **Testing.** Unit tests cover parsing, splicing and the settings. The debug command `diagram-action` runs an action and returns the candidates, and `choose-diagram-candidate` chooses one, so a script can check the flow against a local fake server.
