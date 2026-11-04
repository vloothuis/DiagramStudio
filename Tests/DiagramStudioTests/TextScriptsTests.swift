import Foundation
import Testing
@testable import DiagramStudio
@testable import DiagramStudioCore

struct TextScriptsTests {
    private func withFolder(_ body: (URL) async throws -> Void) async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("TextScriptsTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        try await body(folder)
    }

    private func write(_ text: String, to url: URL, executable: Bool = true) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try text.write(to: url, atomically: true, encoding: .utf8)
        if executable { try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path) }
    }

    // MARK: Menu names

    @Test func numberPrefixSetsTheOrderAndIsHidden() {
        #expect(ScriptMenuName.parse("10 Number Headings.zsh") == .init(order: 10, title: "Number Headings"))
        #expect(ScriptMenuName.parse("Sort Lines.py") == .init(order: nil, title: "Sort Lines"))
        #expect(ScriptMenuName.parse("02  Two Spaces") == .init(order: 2, title: "Two Spaces"))
        // Only the last extension goes, and only from files.
        #expect(ScriptMenuName.parse("tidy.config.sh") == .init(order: nil, title: "tidy.config"))
        #expect(ScriptMenuName.parse("20 Markdown Tools.v2", isFolder: true) == .init(order: 20, title: "Markdown Tools.v2"))
        // A number without a space after it, or with nothing after it, is the name.
        #expect(ScriptMenuName.parse("2024.sh") == .init(order: nil, title: "2024"))
        #expect(ScriptMenuName.parse("3D Diagram.sh") == .init(order: nil, title: "3D Diagram"))
        #expect(ScriptMenuName.parse("7 .sh") == .init(order: nil, title: "7 "))
    }

    @Test func numberedEntriesComeFirstThenByName() async throws {
        try await withFolder { folder in
            for name in ["b.sh", "20 Second.sh", "A.sh", "10 First.sh", "item 10.sh", "item 9.sh", ".hidden.sh"] {
                try write("#!/bin/sh\ncat\n", to: folder.appendingPathComponent(name))
            }
            try write("#!/bin/sh\ncat\n", to: folder.appendingPathComponent("15 Tools/Sort.sh"))
            try write("#!/bin/sh\ncat\n", to: folder.appendingPathComponent("15 Tools/05 Deep/Inner.sh"))
            try FileManager.default.createDirectory(at: folder.appendingPathComponent("Empty"), withIntermediateDirectories: true)
            let entries = ScriptFolder.entries(in: folder)
            #expect(entries.map(\.title) == ["First", "Tools", "Second", "A", "b", "item 9", "item 10"])
            guard case .folder(_, _, let tools) = entries[1] else { Issue.record("Tools is not a submenu"); return }
            #expect(tools.map(\.title) == ["Deep", "Sort"])
            #expect(entries.flatMap(\.scripts).map(\.name).prefix(3) == ["First", "Tools/Deep/Inner", "Tools/Sort"])
        }
    }

    @Test func findsScriptsByName() async throws {
        try await withFolder { folder in
            try write("#!/bin/sh\ncat\n", to: folder.appendingPathComponent("Number Headings.sh"))
            try write("#!/bin/sh\ncat\n", to: folder.appendingPathComponent("Tools/Sort Lines.sh"))
            let builtIn = TextScript(url: folder.appendingPathComponent("builtin"), path: ["Number Headings"], isBuiltIn: true)
            let entries = ScriptFolder.entries(in: folder) + [.script(builtIn)]
            #expect(ScriptFolder.script(named: "Number Headings", in: entries)?.isBuiltIn == false)
            #expect(ScriptFolder.script(named: "Tools/Sort Lines", in: entries)?.title == "Sort Lines")
            #expect(ScriptFolder.script(named: "sort lines", in: entries)?.name == "Tools/Sort Lines")
            #expect(ScriptFolder.script(named: "Missing", in: entries) == nil)
        }
    }

    @Test func listsTheBuiltInScripts() throws {
        let folder = try #require(BuiltInScripts.folder)
        let scripts = ScriptFolder.entries(in: folder, isBuiltIn: true, excluding: [ScriptFolder.checkersFolderName]).flatMap(\.scripts)
        #expect(scripts.map(\.title) == ["Number Headings", "Remove Heading Numbers", "Table of Contents", "Demote Headings", "Promote Headings"])
        #expect(scripts.allSatisfy { $0.isBuiltIn })
    }

    @Test func copiesTheBuiltInScriptsOnce() async throws {
        let source = try #require(BuiltInScripts.folder)
        try await withFolder { folder in
            let copied = try ScriptLibrary.copyScripts(from: source, to: folder)
            #expect(copied.map(\.lastPathComponent) == ["10 Number Headings.zsh", "20 Remove Heading Numbers.zsh", "30 Table of Contents.zsh", "40 Demote Headings.zsh", "50 Promote Headings.zsh"])
            #expect(copied.allSatisfy { FileManager.default.isExecutableFile(atPath: $0.path) })
            #expect(try ScriptLibrary.copyScripts(from: source, to: folder).isEmpty)
        }
    }

    // MARK: Environment

    @Test func environmentDescribesTheInput() {
        let file = URL(fileURLWithPath: "/tmp/Notes/plan.md")
        let context = ScriptContext(fileURL: file, kind: .markdown, isSelection: true, firstLine: 4, lastLine: 9)
        let environment = context.environment(base: ["PATH": "/usr/bin:/bin", "DIAGRAM_STUDIO_KIND": "old"])
        #expect(environment["PATH"] == "/usr/bin:/bin")
        #expect(environment["DIAGRAM_STUDIO_FILE"] == "/tmp/Notes/plan.md")
        #expect(environment["DIAGRAM_STUDIO_KIND"] == "markdown")
        #expect(environment["DIAGRAM_STUDIO_INPUT"] == "selection")
        #expect(environment["DIAGRAM_STUDIO_FIRST_LINE"] == "4")
        #expect(environment["DIAGRAM_STUDIO_LAST_LINE"] == "9")
        #expect(context.workingDirectory.path == "/tmp/Notes")

        let untitled = ScriptContext(fileURL: nil, kind: .mermaid, isSelection: false, firstLine: 1, lastLine: 12).environment(base: [:])
        #expect(untitled["DIAGRAM_STUDIO_FILE"] == "")
        #expect(untitled["DIAGRAM_STUDIO_KIND"] == "mermaid")
        #expect(untitled["DIAGRAM_STUDIO_INPUT"] == "document")
        #expect(ScriptContext(fileURL: nil, kind: .plantUML, isSelection: false, firstLine: 1, lastLine: 1).kindName == "plantuml")
    }

    // MARK: Results

    @Test func exitStatusZeroReplacesTheInput() {
        let outcome = ScriptOutcome.evaluate(.exited(0), output: Data("B\n".utf8), error: Data("a warning".utf8), input: "A\n")
        #expect(outcome == .replace("B\n"))
    }

    @Test func sameOutputChangesNothing() {
        #expect(ScriptOutcome.evaluate(.exited(0), output: Data("same\n".utf8), error: Data(), input: "same\n") == .unchanged)
        // The line break that a tool adds to a selection without one goes.
        #expect(ScriptOutcome.evaluate(.exited(0), output: Data("word\n".utf8), error: Data(), input: "word") == .unchanged)
        #expect(ScriptOutcome.evaluate(.exited(0), output: Data("WORD\r\n".utf8), error: Data(), input: "word") == .replace("WORD"))
        #expect(ScriptOutcome.evaluate(.exited(0), output: Data("two\n\n".utf8), error: Data(), input: "one") == .replace("two\n"))
    }

    @Test func otherExitStatusShowsTheFirstLinesOfStandardError() {
        let error = (1...14).map { "line \($0)" }.joined(separator: "\n")
        let outcome = ScriptOutcome.evaluate(.exited(2), output: Data("ignored".utf8), error: Data(error.utf8), input: "text")
        #expect(outcome == .failed((1...10).map { "line \($0)" }.joined(separator: "\n") + "\n…"))
        #expect(ScriptOutcome.evaluate(.exited(3), output: Data(), error: Data("\n\n".utf8), input: "") == .failed("The script ended with exit status 3 and gave no message."))
        #expect(ScriptOutcome.evaluate(.signaled(15), output: Data(), error: Data(), input: "") == .failed("The script was ended by signal 15."))
        #expect(ScriptOutcome.evaluate(.exited(0), output: Data([0xff, 0xfe]), error: Data(), input: "") == .failed("The script’s output is not UTF-8 text."))
    }

    // MARK: Processes

    @Test func runsAScriptWithItsEnvironmentAndFolder() async throws {
        try await withFolder { folder in
            let script = folder.appendingPathComponent("show.sh")
            try write("#!/bin/sh\necho \"$DIAGRAM_STUDIO_KIND $DIAGRAM_STUDIO_FIRST_LINE $(pwd -P)\"\ntr a-z A-Z\necho oops >&2\n", to: script)
            let context = ScriptContext(fileURL: folder.appendingPathComponent("doc.md"), kind: .markdown, isSelection: false, firstLine: 1, lastLine: 1)
            let result = try await ScriptProcess().run(script, environment: context.environment(base: ["PATH": "/usr/bin:/bin"]), directory: context.workingDirectory, input: Data("hello\n".utf8))
            #expect(result.exit == .exited(0))
            let resolved = try #require(realpath(folder.path, nil).map { pointer in defer { free(pointer) }; return String(cString: pointer) })
            #expect(String(decoding: result.output, as: UTF8.self) == "markdown 1 \(resolved)\nHELLO\n")
            #expect(String(decoding: result.error, as: UTF8.self) == "oops\n")
        }
    }

    @Test func reportsTheExitStatus() async throws {
        try await withFolder { folder in
            let script = folder.appendingPathComponent("fail.sh")
            try write("#!/bin/sh\necho 'no such heading' >&2\nexit 4\n", to: script)
            let result = try await ScriptProcess().run(script, environment: [:], directory: nil, input: Data())
            #expect(result.exit == .exited(4))
            #expect(ScriptOutcome.evaluate(result.exit, output: result.output, error: result.error, input: "") == .failed("no such heading"))
        }
    }

    @Test func refusesAFileThatIsNotExecutable() async throws {
        try await withFolder { folder in
            let script = folder.appendingPathComponent("plain.sh")
            try write("cat\n", to: script, executable: false)
            await #expect(throws: ScriptProcess.LaunchError.notExecutable("plain.sh")) {
                try await ScriptProcess().run(script, environment: [:], directory: nil, input: Data())
            }
        }
    }

    @Test func stopEndsTheScriptAndWhatItStarted() async throws {
        try await withFolder { folder in
            let script = folder.appendingPathComponent("slow.sh")
            try write("#!/bin/sh\nsleep 30 &\nwait\n", to: script)
            let process = ScriptProcess()
            let started = Date()
            async let result = process.run(script, environment: [:], directory: nil, input: Data())
            try await Task.sleep(for: .milliseconds(300))
            process.stop()
            let exit = try await result.exit
            #expect(exit == .signaled(SIGTERM))
            #expect(Date().timeIntervalSince(started) < 10)
        }
    }

    @Test func aScriptThatDoesNotReadItsInputStillEnds() async throws {
        try await withFolder { folder in
            let script = folder.appendingPathComponent("ignore.sh")
            try write("#!/bin/sh\necho done\n", to: script)
            let input = Data(repeating: 0x61, count: 4 << 20)
            let result = try await ScriptProcess().run(script, environment: [:], directory: nil, input: input)
            #expect(result.exit == .exited(0))
            #expect(String(decoding: result.output, as: UTF8.self) == "done\n")
        }
    }
}

/// The built-in scripts, run with zsh as the app runs them.
struct BuiltInScriptsTests {
    private func run(_ title: String, _ input: String, kind: String = "markdown") async throws -> (ScriptExit, String, String) {
        let folder = try #require(BuiltInScripts.folder)
        let script = try #require(ScriptFolder.entries(in: folder, isBuiltIn: true).flatMap(\.scripts).first { $0.title == title })
        let result = try await ScriptProcess().run(BuiltInScripts.shell, arguments: [script.url.path], environment: ["DIAGRAM_STUDIO_KIND": kind],
                                                   directory: nil, input: Data(input.utf8))
        return (result.exit, String(decoding: result.output, as: UTF8.self), String(decoding: result.error, as: UTF8.self))
    }

    private let document = """
    # Project Plan

    Intro with a # sign.

    ## 4 Goals

    ```plantuml
    ## Not a heading
    Alice -> Bob
    ```

    ### Details: the "fine" print!

    ~~~
    # Also not a heading
    ~~~

    #### Deep

    ## 2.1. Risks

    ### Ünïcode & More ##

    """

    @Test func numbersHeadingsButNotTheTitleOrFences() async throws {
        let (exit, output, _) = try await run("Number Headings", document)
        #expect(exit == .exited(0))
        #expect(output == """
        # Project Plan

        Intro with a # sign.

        ## 1 Goals

        ```plantuml
        ## Not a heading
        Alice -> Bob
        ```

        ### 1.1 Details: the "fine" print!

        ~~~
        # Also not a heading
        ~~~

        #### 1.1.1 Deep

        ## 2 Risks

        ### 2.1 Ünïcode & More ##

        """)
        // Running it again changes nothing.
        let (_, again, _) = try await run("Number Headings", output)
        #expect(again == output)
    }

    @Test func numbersEveryLevelOneHeadingWithoutATitle() async throws {
        let (_, output, _) = try await run("Number Headings", "# One\n\n## Sub\n\n# Two\n\n### Skipped level\n")
        #expect(output == "# 1 One\n\n## 1.1 Sub\n\n# 2 Two\n\n### 2.1.1 Skipped level\n")
        // A title that is not at the top is no title. The missing level
        // counts as 1, so the next heading of that level is 2.
        let (_, late, _) = try await run("Number Headings", "## Before\n\n# Late\n")
        #expect(late == "## 1.1 Before\n\n# 2 Late\n")
    }

    @Test func removesHeadingNumbers() async throws {
        let (numberedExit, numbered, _) = try await run("Number Headings", document)
        #expect(numberedExit == .exited(0))
        let (exit, output, _) = try await run("Remove Heading Numbers", numbered)
        #expect(exit == .exited(0))
        #expect(output == document.replacingOccurrences(of: "## 4 Goals", with: "## Goals").replacingOccurrences(of: "## 2.1. Risks", with: "## Risks"))
        let (_, fenced, _) = try await run("Remove Heading Numbers", "```\n# 1 Code\n```\n# 1 Real\n")
        #expect(fenced == "```\n# 1 Code\n```\n# Real\n")
    }

    @Test func demotesAndPromotesHeadings() async throws {
        let (exit, demoted, _) = try await run("Demote Headings", document)
        #expect(exit == .exited(0))
        #expect(demoted == """
        ## Project Plan

        Intro with a # sign.

        ### 4 Goals

        ```plantuml
        ## Not a heading
        Alice -> Bob
        ```

        #### Details: the "fine" print!

        ~~~
        # Also not a heading
        ~~~

        ##### Deep

        ### 2.1. Risks

        #### Ünïcode & More ##

        """)
        let (promotedExit, promoted, _) = try await run("Promote Headings", demoted)
        #expect(promotedExit == .exited(0))
        #expect(promoted == document)
        // Indentation and a closing sequence stay.
        let (_, indented, _) = try await run("Promote Headings", "  ## Part ##\n#not a heading\n")
        #expect(indented == "  # Part ##\n#not a heading\n")
    }

    /// A heading that cannot move stops the script, so the outline stays.
    @Test func headingsAtTheLimitDoNotMove() async throws {
        let (exit, output, error) = try await run("Promote Headings", document)
        #expect(exit == .exited(1))
        #expect(output.isEmpty)
        #expect(error == "A heading is at level 1 already, the highest level.\n")
        let (deepExit, _, deepError) = try await run("Demote Headings", "## Part\n\n###### Deepest\n")
        #expect(deepExit == .exited(1))
        #expect(deepError == "A heading is at level 6 already, the lowest level.\n")
        let (fencedExit, fenced, _) = try await run("Promote Headings", "```\n# Code\n```\n## Real\n")
        #expect(fencedExit == .exited(0))
        #expect(fenced == "```\n# Code\n```\n# Real\n")
    }

    @Test func addsATableOfContentsAfterTheTitle() async throws {
        let (exit, output, _) = try await run("Table of Contents", document)
        #expect(exit == .exited(0))
        #expect(output.hasPrefix("""
        # Project Plan

        * [4 Goals](#4-goals)
          * [Details: the "fine" print!](#details-the-fine-print)
            * [Deep](#deep)
        * [2.1. Risks](#21-risks)
          * [Ünïcode & More](#ünïcode--more)

        Intro with a # sign.

        """))
        // Running it again replaces the list.
        let (_, again, _) = try await run("Table of Contents", output)
        #expect(again == output)
        let renamed = output.replacingOccurrences(of: "## 4 Goals", with: "## Aims")
        let (_, updated, _) = try await run("Table of Contents", renamed)
        #expect(updated == renamed.replacingOccurrences(of: "* [4 Goals](#4-goals)", with: "* [Aims](#aims)"))
    }

    @Test func tableOfContentsWithoutATitleGoesAtTheTop() async throws {
        let (_, output, _) = try await run("Table of Contents", "## Intro\n\nText.\n\n## Intro\n")
        #expect(output == "* [Intro](#intro)\n* [Intro](#intro-1)\n\n## Intro\n\nText.\n\n## Intro\n")
    }

    /// Front matter as the editor reads it: YAML or TOML, spaces after a
    /// fence, and a byte order mark.
    @Test func builtInScriptsLeaveFrontMatterAlone() async throws {
        for front in ["---  \n# 1 Not a heading\n---\n", "\u{FEFF}+++\n# 1 Not a heading\n+++\t\n"] {
            let (_, numbered, _) = try await run("Number Headings", front + "\n## A\n")
            #expect(numbered == front + "\n## 1 A\n")
            let (_, removed, _) = try await run("Remove Heading Numbers", numbered)
            #expect(removed == front + "\n## A\n")
            let (_, contents, _) = try await run("Table of Contents", front + "\n## A\n")
            #expect(contents == front + "\n* [A](#a)\n\n## A\n")
            let (_, promoted, _) = try await run("Promote Headings", front + "\n## A\n")
            #expect(promoted == front + "\n# A\n")
        }
    }

    @Test func builtInScriptsRefuseDiagramFiles() async throws {
        for title in ["Number Headings", "Remove Heading Numbers", "Table of Contents", "Demote Headings", "Promote Headings"] {
            let (exit, output, error) = try await run(title, "@startuml\n@enduml\n", kind: "plantuml")
            #expect(exit == .exited(1))
            #expect(output.isEmpty)
            #expect(error == "\(title) works on Markdown documents.\n")
        }
    }
}
