# Agent hand-off: design review and threat model

## Goal

A coding agent, such as Claude Code, drafts a diagram or Markdown file and hands it to Diagram Studio. The user edits it in the app. The agent then reads the result back. The `diagramstudio` command-line tool does this with three commands:

- `diagramstudio open <file>` opens the file in the running app. It creates an empty file first when the file does not exist. The app starts in the background when it does not run.
- `diagramstudio show <file>` prints the editor text of the open document, with unsaved edits.
- `diagramstudio wait <file>` waits until the user chooses File > Done, Hand Back to Agent for that document, and then prints the text.

There is no chat pane, and the agent cannot change the text in the app.

## Design

The tool and the app talk over a Unix domain socket. A Unix domain socket is a local connection that is a file in the file system, so file permissions control who can use it. There is no TCP port, in release or debug builds.

- **Socket location.** The socket is `<user temporary folder>/DiagramStudioAgent/<name>.sock`, where the name is the last part of the bundle identifier: `diagramstudio.sock`, or `debug.sock` for the debug build. A socket path may be 103 bytes at most, so the name is short. The user temporary folder is the folder that `confstr(_CS_DARWIN_USER_TEMP_DIR)` returns, such as `/var/folders/…/T/`. macOS makes it for each user with mode 0700. The app makes its own folder in it with mode 0700 and checks that the folder belongs to the user and that no other user can open it.
- **Which app.** The tool lives in the app at `Contents/Helpers/diagramstudio`. It finds the app from its own path, after symbolic links, so a link on the `PATH` talks to the app that it is in. `DIAGRAMSTUDIO_APP` can name another app, for tests.
- **Protocol.** The tool sends one line of JSON and reads one line of JSON. A request has `command` (`open`, `show` or `wait`), `path` and, for `open`, `activate`. A reply has `text` or `error`. A request line may be 64 KB at most.
- **Launch.** When nothing listens on the socket, the tool runs `/usr/bin/open -g -j -a <app>`, so the app starts hidden and in the background. It then waits up to 30 seconds for the socket. `open --activate` brings the window to the front.
- **Done, Hand Back to Agent.** The File menu item is enabled while a `wait` waits for the key window's document. It saves an edited document and then replies to all waits for that document. Closing the document makes a `wait` fail.
- **App Store build.** It runs in the App Sandbox, so it has no socket and no tool.

## Threat model

### Assets

- The user's files, which the app can read and write.
- The text of open documents, which may hold private notes.
- The user's attention: windows that pop up or take focus.

### Who can connect

| Actor | Can connect? | Why |
|---|---|---|
| A remote computer | No | There is no network listener. |
| A web page in a browser | No | Browsers cannot open Unix domain sockets. |
| Another user on the Mac | No | The folder has mode 0700 and the app checks the peer's user ID with `getpeereid`; it closes other connections. |
| A process of the same user | Yes | This is the intended client. |

A process of the same user can already read and write all the user's files, run the app and send it Apple events. The socket gives it nothing new beyond the three operations below, so it is not a privilege boundary. A sandboxed app of the same user cannot reach the user temporary folder of other apps, so it cannot connect either.

### Operations and limits

- **open** opens a file as a document, as the Finder does. The path must be absolute and the file must have an extension that the app opens: `puml`, `plantuml`, `pu`, `iuml`, `wsd`, `mmd`, `mermaid`, `md` or `markdown`. The app resolves symbolic links and requires a regular file. The app never creates or writes a file for a request; the tool creates a missing file itself, with the rights of the user who runs it. The app opens at most one window for each request, and opening a file that is open already shows the existing window.
- **show** and **wait** return only the text of a document that is open in the app, found by its resolved path. They never read a file from disk. So a client cannot use them to read files that the user has not opened.
- There is no command to edit, save, close, export, run scripts or change settings.

### Other threats

- **Swapping the socket.** Another user cannot make the folder, because the user temporary folder is private. The app still refuses a folder that it does not own or that others can write, and it removes an old socket file before it binds.
- **A client that floods the app.** Each connection runs off the main thread, a request over 64 KB closes the connection, and a client that sends nothing for 10 seconds is dropped. `wait` connections stay open on purpose; the app holds at most 32 waits.
- **Path tricks.** Relative paths, `..` and symbolic links are resolved before checks, so the extension and file type checks apply to the real file.
- **Focus theft.** `open` keeps the app in the background unless the user passes `--activate`.
- **Output to the terminal.** When standard output is a terminal, the tool shows control characters, U+0085, U+2028 and U+2029 as `\u{…}`, so a document cannot send escape sequences to the terminal. Error messages always get this treatment. A pipe, as an agent uses, gets the text as it is. An agent must read it as data.

### Residual risks

- A `wait` whose client quits keeps its slot until the user hands the document back or closes it. After 32 such waits, new waits fail until then.

- A same-user process can open many permitted files and so many windows. The user can see and close them; such a process could do the same with `open`.
- `show` gives a same-user process the unsaved text of an open document. Unsaved text is not on disk, so this is new access, but only for the same user and only for documents that are open.

## Review

- Release builds gain no network listener. The debug control server stays debug-only; it gains `hand-back`, which does what the menu item does, for tests in the background.
- The command set is fixed in code; unknown commands get an error.
- Tests cover the path checks, the protocol coding and the socket folder checks.
