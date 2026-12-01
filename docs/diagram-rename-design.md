# Click to edit the source: design review and threat model

## What it does

A click on an element of a rendered diagram already selects the line that defines it. This change adds rename. A double-click on a node, participant, class or state in the preview of a diagram file shows a small field next to the element. The field holds the element's label. Return renames it, and Escape or a click elsewhere cancels.

- When the element has a label of its own, such as Mermaid's `A[Start]` or PlantUML's `class "Long Duck" as Duck`, the rename changes that label on its definition line.
- When the label is the identifier, as in `participant Alice` or `class Animal`, the rename changes every occurrence of the identifier in the diagram as a whole word. Comments and quoted text stay as they are. The new name must be a plain identifier (letters, digits and `_`) that the diagram does not use yet.
- The change goes through the source editor as one undo step, named Rename.

Elements that do not map to a name do nothing: arrows, messages, notes, labels on edges, and elements whose name comes from an included file.

## Design choices

- The mapping is in `DiagramStudioCore` (`DiagramRename`), next to `DiagramSourceMap`, so unit tests cover it without the app. It reuses the hit test and the element names that the click already finds.
- The edit uses the source editor's `replaceText`, which applies only when the text is still the text that the rename read. A render or edit in between makes it fail safely.
- The field is an `NSPopover` at the double-click point. It does not move the keyboard focus out of the window and needs no extra page.
- Markdown documents: a click on a diagram card already opens the inspector at the element. Rename in a card is left out for now, because the card is an image inside the Markdown editor and a double-click there already has a meaning. An expanded diagram file hides the source editor, so a double-click there does nothing.

## Threat model

Assets: the user's document text and the app's web views.

| Threat | Mitigation |
| --- | --- |
| A crafted diagram names an element with text that breaks the replacement, for example regular-expression characters | Names are matched as literal text with a whole-word check. An identifier rename only accepts identifiers. |
| A rename runs script in a web view | The new name goes to `replaceText` as an argument of `callAsyncJavaScript`, never into script text. The preview still shows the SVG as an image, so the SVG cannot run scripts. |
| A rename edits text the user did not see, such as a change made by a script during the rename | `replaceText` compares the whole text first and refuses when it changed. The source editor is read-only while a script runs. |
| A label rename injects syntax, such as `]` or a line break, that changes the diagram's structure | The label field rejects line breaks and the characters that close the label in its syntax. |
| Denial of service by a large diagram | The rename scans the source once per line; the hit test is the existing one. |

No new network access, files, entitlements or data leave the app.
