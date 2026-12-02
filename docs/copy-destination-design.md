# Copy for a destination: design review and threat model

## Goal

People paste diagrams into GitHub, Slack and Confluence. Each place takes
something different. A Markdown file that works on GitHub shows raw PlantUML
there, and Slack drops Markdown fences. This feature lets you pick a
destination for each document and copy in the form that the destination
takes. It is inspired by draftmux, which previews a draft as it will look on
a target and copies it for that target.

## What we build

- A destination per document: GitHub, Slack, Confluence, PNG image or SVG.
  The status bar has a menu to pick it, and so does Edit > Copy Destination.
- The app remembers the destination of each saved file in the user
  defaults, keyed by the file's path. It keeps at most 200 files. An
  untitled document uses the destination that was picked last.
- Edit > Copy for <destination> (⇧⌘C). ⇧⌘C is free: the app has no Format >
  Show Colors item, and the other copy command is ⌥⌘C.
- In GitHub mode, the Markdown editor marks each PlantUML diagram with a
  small badge, "Not rendered on GitHub".

## What each destination gets

| Destination | Diagram file | Markdown document (selection, or else the whole document) |
| --- | --- | --- |
| GitHub | Markdown text: a Mermaid fence, or the PlantUML note below | Markdown text, Mermaid fences unchanged, PlantUML fences replaced by the note |
| Slack | PNG | HTML with each diagram as an inline PNG, and the Markdown as plain text |
| Confluence | HTML with the diagram as an inline PNG, and the source as text | HTML with each diagram as an inline PNG, and the Markdown as plain text |
| PNG image | PNG | PNG of the selected diagram |
| SVG | SVG, also as text | SVG of the selected diagram |

### PlantUML on GitHub

GitHub renders Mermaid fences but not PlantUML. We considered three options:

1. Embed the PNG as a `data:` URL image. GitHub removes `data:` image
   sources, so the reader sees a broken image. Rejected.
2. Upload the image and link it. That needs a network service and an
   account, and the task rules out network uploads. Rejected.
3. Replace the fence with a short note and keep the source in a collapsed
   `<details>` block. GitHub shows `<details>` and fenced code. Chosen.

The note says that GitHub does not render PlantUML, and that you can paste
the image with Copy for PNG Image: GitHub's comment box uploads pasted
images itself. The source stays in the text, so nothing is lost.

### Slack

Slack's message box keeps bold, italic, links and lists from pasted HTML,
but it may drop inline images. We put the HTML and the plain Markdown on the
pasteboard. For a single diagram, Copy for Slack puts only a PNG on the
pasteboard, which Slack attaches as an image. This is the "where feasible"
limit: Slack does not take text and several images in one paste.

### Confluence

Confluence's editor turns pasted HTML into its own format and uploads
inline images as attachments. We use PNG rather than SVG, because Confluence
draws SVG images poorly.

## Threat model

Assets: the document's text, files next to it, and the user's pasteboard.

| Threat | Mitigation |
| --- | --- |
| A crafted Markdown document puts script or event handlers into the HTML that Confluence or Slack reads | The HTML comes from `DocumentHTML`, the same renderer as HTML export. It escapes text and allows images only through `ExportImagePolicy`. Diagrams are PNG, not SVG, so no SVG markup reaches the HTML. |
| An image reference reads a file outside the document's folder, such as `~/.ssh/id_rsa` | `ExportImagePolicy` allows only image files in the document's folder, as export does. Other images become links or their description. |
| A PlantUML `!include` reads other files | The renderers are the same as Copy Diagram, with the same include rules. |
| The pasteboard leaks text to other apps | The user asks for each copy. We write only what the destination needs. The debug command writes to a named private pasteboard, never the general one. |
| The GitHub note breaks out of `<details>` with crafted source | The source goes in a fence that is longer than any run of backticks in it, so it cannot close the fence early. |
| Network access | None. No uploads, no remote images fetched. |
| The defaults grow without limit or record paths | We keep at most 200 paths. They are file paths the user opened; the app's recent documents list holds the same. |
| A huge document makes the copy slow | Renders use the existing cache and time limits. A new copy cancels one that still runs. |

## Review notes

- The feature reuses `DiagramClipboard`, `DiagramCopier`, `DocumentHTML` and
  `ExportImagePolicy`. It adds no new renderer, no new HTML sanitiser and no
  new file access.
- The GitHub conversion is pure and has unit tests.
- Known limits: Slack may drop inline images in a Markdown paste. GitHub
  cannot show PlantUML from a paste alone. PNG and SVG of a Markdown
  document need a selected diagram.
