# Agent drafts, front matter settings and external changes: design and threat model

## Scope

This change covers three requests. Two of them were mostly in place.

1. External change on save. `ExternalFileMonitor` already reloads a document without unsaved edits when its file changes on disk. When there are unsaved edits, it starts NSDocument's own conflict alert, which offers Save Anyway and Revert. NSDocument also refuses to save over a changed file without asking. This change adds nothing here.
2. Front matter. Markdown front matter is already parsed, kept byte for byte, and its `title` and `checks` keys are used. Mermaid draws its own `---` front matter (`title`, `config`). The missing part was a document setting for the copy destination. This change adds a `copy` key, for example `copy: slack`, in Markdown and Mermaid files.
3. Agent drafts. This change adds File > Agent Drafts. It lists the files that `diagramstudio open` opened, newest first, and Archive hides a finished one.

## Design

- `MarkdownFrontMatter.value(forKey:)` reads one top-level `key: value` line. It does not run a YAML parser, so tags, anchors and aliases have no effect: the value is plain text. It reads at most the first 64 KB of the front matter and returns at most 200 characters.
- When a window appears, a `copy` value that names a destination (`github`, `slack`, `confluence`, `png`, `svg`) wins over the remembered one. Other values are ignored.
- `AgentDrafts` stores paths and an archived flag in user defaults under `agentDrafts`. It keeps the newest 30. Opening a file again through the hand-off moves it to the top and unarchives it. Archive only hides the entry; it does not touch the file.

## Threat model

| Threat | Mitigation |
| --- | --- |
| A crafted front matter uses YAML tags or anchors to run code or expand to a huge value. | No YAML parser; values are text, cut to 200 characters, and only the first 64 KB is read. |
| A front matter value picks an unexpected destination. | Only the five known names are accepted. The user still chooses Copy; nothing is sent anywhere. |
| A local process fills the drafts list through the hand-off socket. | The socket is already limited to the user (see `agent-handoff-design.md`). The list is capped at 30 entries, and paths are checked by `Handoff.checkedFile` before they are stored. |
| A draft path no longer exists or now points elsewhere. | Opening goes through NSDocumentController, which shows its usual error. Paths are stored, not bookmarks, so the app gains no extra file access. |
| Paths in user defaults reveal file names. | Same exposure as Open Recent; Archive All clears the list. |

## Review

- Reuses existing NSDocument behaviour for external changes instead of a second alert.
- No new network access, entitlement or file format.
- Known limits: nested YAML keys are not read; the drafts list does not follow moved files.
