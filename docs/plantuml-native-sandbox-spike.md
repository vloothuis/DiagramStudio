# Spike: PlantUML's native image in a sandbox

Question: can PlantUML's official macOS native image run as one long-lived process under a deny-by-default `sandbox-exec` profile, with no access to user files? And how fast is it compared with the current engine, the `@plantuml/core` worker in a hidden web view?

Short answer: yes. The native image runs as one process that reads diagrams on standard input and writes SVG to standard output. It needs no network, not even loopback. The profile denies everything except the binary, system fonts, a few devices and two sysctls. Sandboxed, it starts in about 0.16 to 0.21 s. A warm render takes 1 to 3 ms for most diagrams and 55 ms for C4. Memory stays near 126 MB after 100 renders. The worker took 0.55 to 0.9 s to start, 5 to 36 ms per warm render (220 ms for C4), and 300 to 500 MB. The sandbox blocks every file, network and program-start probe. Standard library includes, C4, AWS and `!theme` render.

One important finding: the native image has no Graphviz of its own. Without the sandbox it runs Graphviz `dot` from Homebrew if one is installed. In the sandbox it cannot, so PlantUML falls back to Smetana, its built-in Java port of Graphviz. Layouts are close but not identical (see "Graphviz and Smetana").

Recommendation: switch the default PlantUML engine to the sandboxed native process, and keep the browser engine for diagrams that include local files. Details are at the end.

## Outcome

The app now does this on Apple Silicon (October 2026). README.md describes the design; this is a summary.

- Smetana was rejected. The app ships its own Graphviz `dot` 16.1.0 in `Contents/Helpers`, built by `Scripts/build-graphviz.sh` from the pinned source release. It is 0.9 MB and links only system libraries (`libexpat`, `libz`, `libc++`, `libSystem`).
- The profile moved to `Sources/DiagramStudioCore/Resources/PlantUMLNative/plantuml-native.sb` and takes a third parameter, `DOT`. It allows `process-fork` and `process-exec` of exactly that file; `dot` inherits the sandbox. The host sets `GRAPHVIZ_DOT`. PlantUML runs only `dot -V` and `dot -Tsvg`. New probes (`native_spike.py profile`, and more `security` cases) show that the sandbox starts the bundled `dot` but blocks `/bin/echo`, `curl`, and a copy of `dot` in the temporary folder. File reads and writes outside the allowed paths and network connections, also to loopback, stay blocked, for PlantUML and for `dot`.
- The app downloads the native image 1.2026.9 on first use, checks the SHA-256 digests of the zip file and the program, and renders with the browser engine until it is ready. Settings has the choice "Native (faster)" or "Built-in".
- `-pipe` mode splits lines at `\n`, `\r\n` and a lone `\r`, and ends a block only at `@end` plus the kind of its `@start`, in column 1 and in lower case. The engine sends each request as exactly one such block, and stops a process whose replies are out of step.
- Dark mode works only with the `-darkmode` option, so the app keeps one process for light and one for dark diagrams.
- The "tiny sequence diagram first" workaround of the browser engine (e4cd5da) is not needed: after class, state, use case and mind map diagrams, a themed sequence diagram renders the same as in a new process.
- Layout: with the bundled `dot`, all 16 cases of the Smetana comparison have the same layout as the browser engine. Sizes are 1 to 7 percent larger, and labels move by a median of 0.7 to 15 px, because Java measures text a little wider. Sequence and new-style activity diagrams do not use Graphviz and differ only in that way. Smetana moved labels by 7 to 180 px.

## Setup

- Native image: `native-plantuml-macos-arm64-1.2026.9.zip` from the GitHub release `v1.2026.9` (17 October 2026). `Scripts/plantuml-native-spike/fetch.sh` gets it as the old `PlantUMLInstaller` did (removed in 8c5ac20). It asks the GitHub API for the release and takes the Apple Silicon asset. It checks the SHA-256 against the digest that GitHub publishes, then unpacks the asset into a new folder. The zip is 55 MB; the binary is 142 MB. The binary is ad hoc signed, has no team ID, and says "GPL source distribution".
- Current engine: the app's own `PlantUMLEngine.swift` with its defaults: 20 s timeout, a new worker after 50 renders, and the page closes after 90 s idle. `worker-bench.sh` compiles it into a small harness with the bundled resources. The harness never shows a window. The app itself was not used.
- Cases: the two PlantUML fences in `Examples/Getting Started.md` and the 19 diagram cases of the earlier spike (`cases.txt`, copied from 8bc7b5e), 21 diagrams in all, plus one syntax error.
- Machine: Apple Silicon, macOS 26 (Darwin 25.6). The load average was high throughout; each figure gives it.

Run it all with:

```sh
Scripts/plantuml-native-spike/run.sh <new scratch folder>
```

| Script | Purpose |
|---|---|
| `fetch.sh` | Download and verify the native image |
| `plantuml-native.sb` | The sandbox profile, now in `Sources/DiagramStudioCore/Resources/PlantUMLNative` |
| `native_spike.py` | Pipe driver: `bench`, `cold` and `security` modes |
| `pipe_probe.py` | Shows that `-pipe` flushes output per diagram |
| `ablate.py` | Removes one allowance at a time and checks the renders |
| `sandbox-log.sh` | Summarises sandbox reports from the unified log |
| `worker_bench.swift`, `worker-bench.sh` | The same cases with the app's worker engine |
| `compare.swift` | Side-by-side PNGs of two or more engines' SVGs |
| `layout-compare.sh` | Renders a cases file with the worker and the sandboxed native image with the bundled `dot` (and Smetana with `--smetana`, plantuml.rs with `--plantuml-rs`), then runs `compare.swift` |
| `build-plantuml-rs.sh`, `plantuml_rs_render.rs` | Builds a one-diagram renderer on a pinned commit of plantuml.rs, for `--plantuml-rs` |
| `run.sh` | Everything above in order |

## Transport: standard input and output

PlantUML serves a stream of diagrams in one process:

```sh
plantuml -Djava.io.tmpdir=$TMP -tsvg -pipe -pipedelimitor '<<<DS-END>>>' -pipenostderr
```

- `-pipe` reads diagrams from standard input until it closes. It writes each SVG as soon as that diagram is done. `-pipedelimitor` writes a line after each one. The host writes one diagram, reads up to the delimiter, and sends the next. `pipe_probe.py` shows the output arrives per diagram and is not held until the input ends.
- The delimiter starts with `<`, which PlantUML escapes in SVG text, so a diagram cannot print it.
- With `-pipenostderr`, a syntax error comes back on standard output as text instead of an SVG: `ERROR`, the line number counted from the line after `@start`, and the message. For example `ERROR\n2\nSyntax Error? (Assumed diagram type: sequence)` for an error on line 3. This is easier to detect than the browser build's error image. The process carries on after an error.
- `-pipemap` writes an image map instead of the image, and `-pipeimageindex` picks a page. Neither is needed.
- No socket, no port and no loopback. The profile needs no network rule at all.

The host must frame each request, because PlantUML reads diagrams, not requests:

| Source sent | What happens |
|---|---|
| No `@start` line | PlantUML waits for one. The host must wrap the source in `@startuml` and `@enduml`, as the old HTTP server did. |
| Two `@start` to `@end` blocks | Two replies, so every later reply belongs to the request before it. The host must send exactly one block. |
| `@start` without `@end` | No reply until the next `@start`; then the stream is in step again. The host should add the missing `@end`, and restart the process after a timeout. |
| Text after `@enduml` | Ignored. |
| `newpage` | One reply. |

PlantUML renders diagrams one at a time in a pipe. That matches the current engine, which also renders one at a time.

## The profile

`Sources/DiagramStudioCore/Resources/PlantUMLNative/plantuml-native.sb` (in the spike: `Scripts/plantuml-native-spike/plantuml-native.sb`) starts with `(deny default)`. In the spike it took two parameters, `BINARY` and `TMP`, both real paths without symbolic links; the app adds `DOT` (see "Outcome"). The host starts it like this:

```sh
sandbox-exec -f plantuml-native.sb -D BINARY=<plantuml> -D TMP=<own empty folder> \
  <plantuml> -Djava.io.tmpdir=<TMP> -tsvg -pipe -pipedelimitor '<<<DS-END>>>' -pipenostderr
```

It sets the working directory to `TMP` and gives a small environment: `PATH=/usr/bin:/bin`, `TMPDIR=TMP`, `HOME=TMP`, `LANG` and `TZ`.

What the profile allows, and why:

| Allowance | Why |
|---|---|
| `process-exec` and `file-read*` of `BINARY` only | `sandbox-exec` executes the binary after it applies the profile. |
| `file-read-metadata` of the folders above `BINARY` and `TMP`; `file-read-data` of `/` | dyld walks the path and opens `/`. Without it, the process dies at start. |
| `file-read*` of `/System/Library/Fonts` and `/Library/Fonts` | Text measuring. Without the system fonts every SVG changes. `/Library/Fonts` holds fonts installed for all users, which a diagram can name. |
| `file-read*` and `file-write*` of `TMP` | Working directory and Java's temporary files. No files were left after a benchmark run of about 200 renders. |
| `file-read*` of `/dev/random` and `/dev/urandom`; `file-read-metadata` of `/dev` | Java's temporary files use `NativePRNG`. Without these, the first stdlib include kills the process. |
| `sysctl-read` of `hw.memsize` and `hw.pagesize_compat` | The Substrate VM reads them at start. Without either, the process dies. |

Everything else is denied. The process cannot read the user's files or `~/Library/Fonts`, and cannot start programs. It also gets no network, no preferences, no directory services and no mach services. Some denials are marked `no-report`, so the log stays readable. They cover logging, the font server, user and preference lookups, the user's fonts and `/dev/dtracehelper`.

How the minimum was found:

1. A profile of `(allow (with report) default)` and `log stream --predicate 'sender == "Sandbox"'` listed what the process does. It reads the binary, fonts (including all of `~/Library/Fonts`) and time zone files. It also reads the working directory, and looks up `com.apple.fonts`, `cfprefsd`, `opendirectoryd`, `logd` and `diagnosticd`. It reads 20 sysctls. (`log show` did not return sandbox reports afterwards; only `log stream` did.)
2. A first deny-by-default profile allowed those operations, then grew from denials. One example: Java needs `/dev` metadata for `NativePRNG`.
3. `ablate.py` removed each allowance in turn and compared the SVGs of 8 test diagrams with the full profile. The diagrams were sequence, class, C4, Gantt, emoji, `%date`, a named font and a syntax error. Several allowances made no difference, so they were removed: `/System/Library/Frameworks`, the private frameworks, the cryptexes, `/usr/lib`, ICU data, the system version file, the downloadable font assets, the time zone files, `/dev/null`, `com.apple.fonts`, `signal`, and 18 of the 20 sysctls. The frameworks come from the dyld shared cache, which needs no file rule. The slim profile gives byte-identical SVGs to the wide one. That includes CJK, Arabic, Hebrew, Greek and Cyrillic text.

Two consequences of the slim profile:

- **Start time.** Denying the font server (`com.apple.fonts`) makes the process start 10 times faster. Without it, Java measures text with the font files it reads itself, and the SVGs are the same. Median process start to first SVG, 5 to 7 starts each, interleaved, load 44:

  | Setup | Median | Range |
  |---|---|---|
  | No sandbox | 746 ms | 675 to 1259 ms |
  | `allow default` under `sandbox-exec` | 827 ms | 746 to 1151 ms |
  | First, wide profile | 1647 ms | 1391 to 1956 ms |
  | Slim profile with `com.apple.fonts` allowed | 1568 ms | 1496 to 1672 ms |
  | **Slim profile (`plantuml-native.sb`)** | **161 ms** | 157 to 197 ms |

- **Time zone.** The sandbox cannot follow `/etc/localtime`, so `%date` shows GMT. With `TZ` set by the host, `%date` shows local time. Java has its own time zone data, so no file rule is needed.

## What the sandbox blocks

`native_spike.py security` runs 18 probes in one process. It runs them once for each value of `PLANTUML_SECURITY_PROFILE`, with and without the sandbox. The home folder files are canaries in `.build/puml-canary` in this worktree: a `.puml`, a `.json`, a `.png` and a theme. "Leaked" means the canary's content or image ended up in the SVG. The `~/.ssh` probe ran only in the sandbox; its output was not saved.

| Probe | No sandbox, profile unset | No sandbox, `SANDBOX` | No sandbox, `INTERNET` | Sandbox, any profile value |
|---|---|---|---|---|
| `!include ~/.ssh/config` | not run | not run | not run | blocked |
| `!include` of a home folder file | leaked | blocked | blocked | blocked |
| `<img:>` of a home folder file | leaked | blocked | blocked | blocked |
| `%load_json` of a home folder file | leaked | blocked | blocked | blocked |
| `!theme x from <home folder>` | leaked | blocked | blocked | blocked |
| `!include /etc/hosts` | blocked | blocked | blocked | blocked |
| `%file_exists` of a home folder file | false | false | false | false |
| `<img:https://plantuml.com/logo3.png>` | fetched | blocked | fetched | blocked |
| `!include https://example.com/...` | fails (404) | blocked | fails | blocked |
| `!include`, `<img:>`, `%load_json` of `http://127.0.0.1` | blocked by PlantUML | blocked | blocked | blocked |
| Start a program (`GRAPHVIZ_DOT` names a marker script) | started | started | started | blocked |
| `%getenv("HOME")` | empty | empty | empty | empty (`UNSECURE`: the host's fake `HOME`) |
| `!include <C4/C4_Container>` | renders | renders | renders | renders |
| `!include <awslib/...>` | renders | renders | renders | renders |
| `!theme cerulean` | renders | renders | renders | renders |
| Class diagram | renders (Homebrew dot) | renders | renders | renders (Smetana) |

Notes:

- The sandbox blocks the network before any socket opens. Java's denied reads of the route table (`net.routetable`) and the host name already stop the request. The profile has no network rule, so a socket would be denied too. A local HTTP server in the test recorded no requests from any run. PlantUML refuses loopback URLs itself, even with `UNSECURE`.
- The program start probe sets `GRAPHVIZ_DOT` to a script that writes a marker file. Without the sandbox PlantUML runs it, with any profile value. In the sandbox, PlantUML cannot even see the file, so it falls back to Smetana. A variant profile that made the script readable showed that the start itself is denied: Java reports `fork failed, error: 1 (Operation not permitted)` and the log shows `deny process-fork`. A diagram cannot choose the program itself: `!pragma graphviz_dot` has been renamed to `!pragma layout`, which takes only engine names.
- **`PLANTUML_SECURITY_PROFILE`.** Its effect inside the sandbox is nil, because the sandbox already blocks everything it controls. Without the sandbox, `SANDBOX` and `ALLOWLIST` block local files and URLs, and `INTERNET` blocks files but fetches URLs. Unset behaves like `UNSECURE` for files, URLs and themes. Only `UNSECURE` lets `%getenv` read the environment. It never stops a program start. Recommendation: set `PLANTUML_SECURITY_PROFILE=SANDBOX` anyway. It is a second layer if the profile is ever too wide, and the host's environment is kept small for the same reason.

## Figures

Native: the sandboxed process with `plantuml-native.sb`. Worker: the app's `PlantUMLEngine`. Both ran one after the other in `run.sh`, at load 36 to 37. "First" is the first render of a source in a running engine; "second" is the next render of the same source.

| | Native, sandboxed | Worker (current engine) |
|---|---|---|
| Cold: start to first SVG, 3 starts | 200, 206, 211 ms | 925, 549, 573 ms |
| Cold, 7 more starts (load 44) | median 161 ms | not measured |
| All 22 cases, first renders | 192 ms in total | 956 ms in total |
| All 22 cases, second renders | 83 ms in total | 480 ms in total |
| 100 renders cycling through the cases | 3.5 ms average | 39.3 ms average, slowest 615 ms (render 62, a new worker) |
| 50 renders of a small sequence diagram | 0.6 ms average | 19.4 ms average |
| Memory at start | 22 MB | 172 to 180 MB (web content process) |
| Memory after the cases | 93 MB | 494 MB |
| Memory over 100 more renders | 93, 106, 108, 114, 114, 114, 119, 120, 123, 126 MB; peak 126 MB | 504, 324, 325, 365, 368, 371, 254, 251, 303, 303 MB |

Memory is the physical footprint, which Activity Monitor shows as Memory. The worker's figure is its web content process only; WebKit's GPU and networking processes come on top. Native memory grows slowly; a long-lived process may need a restart after some thousands of renders. This was not measured.

Per case, in milliseconds (first / second):

| Case | Native | Worker |
|---|---|---|
| Getting Started 1 (sequence) | 1 / 1 | 23 / 10 |
| Getting Started 2 (state) | 4 / 2 | 96 / 36 |
| sequence | 2 / 1 | 28 / 14 |
| class | 19 / 3 | 38 / 17 |
| activity | 3 / 1 | 43 / 11 |
| component | 3 / 2 | 22 / 16 |
| state | 2 / 2 | 22 / 16 |
| use case | 2 / 1 | 16 / 10 |
| deployment | 2 / 1 | 13 / 8 |
| object | 1 / 1 | 21 / 7 |
| timing | 6 / 1 | 19 / 5 |
| mindmap | 1 / 1 | 8 / 5 |
| gantt | 11 / 1 | 35 / 23 |
| wbs | 1 / 0 | 6 / 3 |
| json | 1 / 1 | 45 / 23 |
| yaml | 1 / 1 | 13 / 10 |
| salt | 1 / 0 | 10 / 5 |
| C4 (`!include <C4/C4_Container>`) | 63 / 55 | 412 / 220 |
| `!theme cerulean` | 10 / 4 | 33 / 24 |
| AWS (`!include <awslib/...>`) | 53 / 3 | fails: not bundled |
| emoji and Open Iconic | 1 / 1 | 30 / 10 |
| syntax error | 4 / 2 (error text) | 7 / 5 (error image) |

Other runs at different loads gave the same picture. Sandboxed native at load 20: warm renders averaged 3.8 ms, with a 158 MB peak (with the first profile). The worker at load 59 to 67: cold 1.1 to 1.7 s, average 60 ms, slowest 810 ms. Unsandboxed native, with Homebrew dot, at load 20: cold 0.6 to 1.1 s, average 16.7 ms. Each Graphviz diagram then costs 25 to 50 ms for the `dot` process.

Where the worker's lag comes from, according to these figures:

- A first render after the page was closed takes 0.55 to 0.9 s, and more under load. The page closes after 90 s idle, so this happens often.
- Each render costs about 5 to 20 ms more than the native process, even for small diagrams. The cost comes from the JavaScript call into the page, the message to the worker, and TeaVM code instead of compiled code.
- Every 50 renders the worker is replaced, which adds a render of about 0.6 to 0.8 s.
- C4 takes 220 to 480 ms per render, and memory grows to about 500 MB.

## Graphviz and Smetana

The native image runs Graphviz as an external `dot` program. It looks in `GRAPHVIZ_DOT`, `/opt/homebrew/bin/dot` and `/usr/local/bin/dot`. On this Mac it found Homebrew's Graphviz 15.1.1. The earlier spike's native results therefore used Homebrew's `dot`. A user without Homebrew Graphviz got Smetana, as the sandbox does now. `-testdot` in the sandbox says "Dot executable does not exist. Only sequence diagrams will be generated". That message is out of date: class, component, state, use case, deployment, object and C4 diagrams all render, through Smetana.

Side-by-side PNGs of Smetana and the worker's Graphviz wasm, for class and C4 diagrams, show the same structure. Smetana's layout is a little tighter, and it leaves out the small direction arrow in a relation label (`uses ▸`). Smetana is known to have gaps with complex diagrams. A wider visual check is needed before a switch.

Real Graphviz in the sandbox would need two things. The app would have to ship a `dot` binary (Graphviz is EPL 1.0). The profile would have to allow `process-fork` and `process-exec` of exactly that binary. The child inherits the sandbox, so it gets no more access than PlantUML. This costs a process start of about 25 ms per Graphviz diagram. It also gives up "no process starts", so it is not part of the profile now.

## plantuml.rs

plantuml.rs (https://github.com/vgerbot-libraries/plantuml.rs, MIT) is a young Rust rewrite of PlantUML. It has no release, no crate and no command line program. `build-plantuml-rs.sh` downloads the source archive of one pinned commit, checks its SHA-256, and builds `plantuml_rs_render.rs` against its `plantuml-engine` crate with `cargo install --locked --root` and the project's own `Cargo.lock`. The result goes to `.ignored/plantuml-rs-build` in the main checkout, or `PLANTUML_RS_BUILD_DIR`. Without Rust, `layout-compare.sh` leaves out the column with a message. `native_spike.py render-each` starts the program once per case, with `PLANTUML_NO_DOT=1`, so it uses its own layout. A failure, a panic or a timeout shows as text in the cell.

In October 2026 (commit `0c8effa21a5c`), on the 16 cases of the Smetana comparison, plantuml.rs was not usable. With the Soft Pastel theme it misreads the `<style>` block and no diagram renders correctly. Without a theme, 7 cases fail (class with packages, large class, all three state diagrams, both C4 diagrams), 8 render with links, containers or shapes missing, and only the sequence diagram is close. Most faults are in parsing, not in layout. It is not a candidate for the app now.

## Risks

- **`sandbox-exec` is deprecated.** Its man page has called it deprecated for years, and Apple documents no SBPL. It still works on macOS 26. Chrome, Firefox, Bazel and several AI coding tools use the same mechanism, through `sandbox-exec` or `sandbox_init`. Apple can change the SBPL operations, so a macOS update could break the profile. The app must test the engine at start and fall back to the browser engine if the process fails. There is a documented alternative: a helper executable signed with `com.apple.security.app-sandbox` and no file entitlements. It gets the App Sandbox without SBPL, but needs a signed helper in the app bundle, so it does not fit a downloaded binary. The App Store build was not part of this spike.
- **Apple Silicon only.** PlantUML publishes no macOS x86_64 native image. Intel Macs would keep the browser engine.
- **Size.** A 55 MB download and 142 MB on disk per version, against 7 MB for the bundled browser engine. The download path also brings back the old update and verification code. Bundling the binary would make the app about 150 MB larger.
- **GPL and the MIT edition.** The native image is built from the GPL edition ("GPL source distribution"). If the app downloads it from PlantUML's release, the app does not distribute it. If the app bundles it, it is distributed next to the app, not linked: the app talks to it over a pipe. The GPL then needs its licence text and an offer of the source, as for the bundled pandoc. This is not legal advice. The AWS library, which the app leaves out for its unclear icon licence, is part of the native image, so the same question applies.
- **Our own native image from the MIT edition** looks feasible, but was not built. The machine's load was too high for a GraalVM build, which takes several minutes and several GB of memory. `plantuml-mit-1.2026.9.jar` (17.9 MB, verified against GitHub's digest) contains the standard library (C4, AWS and the others), Smetana and the `META-INF/native-image` configuration files that `native-image` needs. Compared with the GPL jar (30 MB) it lacks the ELK layout engine, most of OpenPDF (PDF output) and jlatexmath (LaTeX formulas). The app does not use those today. A build needs GraalVM for JDK 21 with AWT support on macOS, signing with the app's Developer ID and the hardened runtime, and an arm64 build machine; x86_64 needs an Intel machine. Estimate: 1 to 2 days to a reproducible build script, plus testing. It would also remove the GPL question.
- **Output differences.** Smetana instead of Graphviz, and Java font metrics instead of WebKit's. Cache keys must include the engine, and a document's diagrams change slightly when the engine changes.
- **Pipe framing.** One `@start` block per request, an added `@end`, and a restart after a timeout, as described above. A hang or a crash ends all renders until the process restarts. The restart is cheap: 0.2 s.
- **Memory growth.** 93 to 126 MB over 100 renders. Restarting after some hundreds of renders, or when idle, costs 0.2 s.

## Recommendation

Use the sandboxed native process as the PlantUML engine on Apple Silicon, when the user has downloaded it. Keep the browser engine as the fallback, and as the engine for Intel Macs, Quick Look and diagrams that read local files.

- Speed: 0.16 to 0.21 s from process start, and 1 to 3 ms per render for most diagrams, against 0.55 to 0.9 s and 10 to 40 ms. C4 takes 55 to 63 ms against 220 to 412 ms. AWS renders.
- Memory: about 125 MB against 300 to 500 MB.
- Safety: the sandbox blocks the user's files, the network and program starts, and the tests show it. `PLANTUML_SECURITY_PROFILE=SANDBOX` adds a second layer.

Implementation outline:

1. Bring back the download with SHA-256 check (as in `fetch.sh`), plus the profile as an app resource.
2. Add a `PlantUMLNativeEngine` that starts `sandbox-exec` with its own temporary folder and the small environment. It keeps the process alive, sends one framed diagram at a time and reads up to the delimiter. It restarts the process after a timeout, a crash, or about 500 renders, and stops it when idle. It maps `ERROR` and the line number to the existing error banner.
3. At first use, render a known diagram as a self-test. On failure, use the browser engine and say so in Settings.
4. Add the engine to the cache key. Add tests for framing, errors and the security probes.

A diagram that includes a local file falls back to the browser engine. The app already has `PlantUMLEngine.readsFiles(_:)`, which recognises local `!include`, `!import`, `!theme ... from`, `<img:>` and `%load_json`. For such a source, the app renders with the browser engine and `PlantUMLFileLoader`, which reads only text files in the document's folder. All other sources go to the native process. The cost is that such a diagram renders more slowly, and with Graphviz instead of Smetana, so it can look a little different from its neighbours.

There is a later option, if Jeroen wants local includes in the native engine too. A short-lived sandboxed process per render, with one extra read rule for the document's folder, starts in about 0.2 s. That is acceptable for the rare diagram with a local include. It would let `<img:>` and `%load_json` read any file in that folder, which is wider than `PlantUMLFileLoader`.
