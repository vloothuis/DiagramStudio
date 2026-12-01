import DiagramStudioHandoff
import Darwin
import Foundation

// The `diagramstudio` command-line tool. build-app.sh puts it in the app at
// Contents/Helpers/diagramstudio. See docs/agent-handoff-design.md.

let usage = """
Usage: diagramstudio open [--activate] <file>
       diagramstudio show <file>
       diagramstudio wait <file>

open      Opens the file in Diagram Studio, in the background. A missing file
          is created empty first. --activate brings the window to the front.
show      Prints the text of the open document, with unsaved edits.
wait      Waits until you choose File > Done, Hand Back to Agent, then prints
          the text.

Files must end in .puml, .plantuml, .pu, .iuml, .wsd, .mmd, .mermaid, .md
or .markdown.
"""

func fail(_ message: String, status: Int32 = 1) -> Never {
    FileHandle.standardError.write(Data("diagramstudio: \(Handoff.terminalSafe(message))\n".utf8))
    exit(status)
}

/// The app that contains this tool, after symbolic links, or the app that
/// DIAGRAMSTUDIO_APP names.
func appURL() -> URL {
    if let path = ProcessInfo.processInfo.environment["DIAGRAMSTUDIO_APP"], !path.isEmpty {
        return URL(fileURLWithPath: path)
    }
    var size: UInt32 = 0
    _NSGetExecutablePath(nil, &size)
    var buffer = [CChar](repeating: 0, count: Int(size))
    guard _NSGetExecutablePath(&buffer, &size) == 0, let real = realpath(buffer, nil) else { fail("Cannot find this tool's path.") } // Not localised
    let executable = URL(fileURLWithPath: String(cString: real))
    free(real)
    // <app>/Contents/Helpers/diagramstudio
    let app = executable.deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    guard app.pathExtension == "app" else { fail("This tool must run from Diagram Studio.app, or set DIAGRAMSTUDIO_APP.") } // Not localised
    return app
}

func bundleIdentifier(of app: URL) -> String {
    let plist = app.appendingPathComponent("Contents/Info.plist")
    guard let data = try? Data(contentsOf: plist),
          let info = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
          let identifier = info["CFBundleIdentifier"] as? String else { fail("Cannot read \(plist.path).") } // Not localised
    return identifier
}

/// Connects to the app, and starts it hidden in the background first when
/// nothing listens.
func connect(app: URL, socket: URL, launch: Bool) -> Int32 {
    if let descriptor = try? Handoff.connect(to: socket) { return descriptor }
    guard launch else { fail("Diagram Studio does not run, or the file is not open.") } // Not localised
    let open = Process()
    open.executableURL = URL(fileURLWithPath: "/usr/bin/open")
    open.arguments = ["-g", "-j", "-a", app.path]
    do { try open.run() } catch { fail("Cannot start \(app.path).") } // Not localised
    open.waitUntilExit()
    for _ in 0..<300 {
        if let descriptor = try? Handoff.connect(to: socket) { return descriptor }
        usleep(100_000)
    }
    fail("Diagram Studio did not start within 30 seconds.") // Not localised
}

/// Makes an empty file when the path does not exist. The tool does this with
/// the rights of its user, so the app never writes for a client.
func createIfMissing(_ url: URL) {
    guard !FileManager.default.fileExists(atPath: url.path) else { return }
    guard Handoff.extensions.contains(url.pathExtension.lowercased()) else { return }
    guard FileManager.default.createFile(atPath: url.path, contents: Data()) else { fail("Cannot create \(url.path).") } // Not localised
}

var arguments = Array(CommandLine.arguments.dropFirst())
if arguments.first == "-h" || arguments.first == "--help" || arguments.first == "help" {
    print(usage)
    exit(0)
}
guard let commandName = arguments.first, let command = Handoff.Command(rawValue: commandName) else { fail("Give a command.\n\(usage)", status: 2) } // Not localised
arguments.removeFirst()
var activate = false
if command == .open, let index = arguments.firstIndex(of: "--activate") {
    activate = true
    arguments.remove(at: index)
}
guard arguments.count == 1 else { fail("Give one file.\n\(usage)", status: 2) } // Not localised

let cwd = URL(fileURLWithPath: FileManager.default.currentDirectoryPath, isDirectory: true)
let file = URL(fileURLWithPath: arguments[0], relativeTo: cwd).standardizedFileURL
if command == .open { createIfMissing(file) }

let app = appURL()
let socketURL = Handoff.socketURL(bundleIdentifier: bundleIdentifier(of: app))
let socket = connect(app: app, socket: socketURL, launch: command == .open)
defer { close(socket) }

let request = Handoff.Request(command: command, path: file.path, activate: command == .open ? activate : nil)
guard let data = try? Handoff.encode(request), Handoff.writeAll(socket, data) else { fail("Cannot send the request.") } // Not localised
guard let line = Handoff.readLine(socket, limit: Int.max), let reply = try? Handoff.decode(Handoff.Reply.self, from: line) else {
    fail("Diagram Studio closed the connection.") // Not localised
}
if let error = reply.error { fail(error) }
if let text = reply.text {
    // A terminal gets the text without control characters; a pipe gets it as it is.
    FileHandle.standardOutput.write(Data((isatty(STDOUT_FILENO) == 1 ? Handoff.terminalSafe(text) : text).utf8))
    if !text.isEmpty, !text.hasSuffix("\n") { FileHandle.standardOutput.write(Data("\n".utf8)) }
}
