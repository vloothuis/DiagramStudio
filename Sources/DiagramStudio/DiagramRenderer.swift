import Foundation
import CryptoKit
import zlib

/// Renderer plugins take source text and return SVG. Add another diagram family
/// by implementing this protocol and registering it in RendererRegistry.
protocol DiagramRenderer {
    var id: String { get }
    var displayName: String { get }
    func render(_ source: String, appearance: DiagramAppearance) async throws -> String
    /// A stored result for the source, so a preview can show it without waiting.
    func cachedRender(_ source: String, appearance: DiagramAppearance) -> String?
    /// The diagram as a light PNG or PDF, for export.
    func renderPNG(_ source: String) async throws -> Data
    func renderPDF(_ source: String) async throws -> Data
}

extension DiagramRenderer {
    func cachedRender(_ source: String, appearance: DiagramAppearance) -> String? { nil }
    func renderPNG(_ source: String) async throws -> Data { throw RendererError.renderFailed("\(displayName) cannot export PNG.") }
    func renderPDF(_ source: String) async throws -> Data { throw RendererError.renderFailed("\(displayName) cannot export PDF.") }
}

/// The look of a rendered diagram. Exports are always light, because
/// documents usually go on white paper.
enum DiagramAppearance: String, Sendable {
    case light, dark
}

/// The Diagram appearance choice in Settings. It applies to the preview and
/// to the diagrams in Markdown documents.
enum DiagramAppearanceSetting: String, CaseIterable, Identifiable {
    case system, light, dark

    static let key = "diagramAppearance"

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .system: return "Match System"
        case .light: return "Light"
        case .dark: return "Dark"
        }
    }

    static func current(defaults: UserDefaults = .standard) -> DiagramAppearanceSetting {
        defaults.string(forKey: key).flatMap(DiagramAppearanceSetting.init(rawValue:)) ?? .system
    }

    /// The appearance to render in, given the window's appearance.
    func resolved(system: DiagramAppearance) -> DiagramAppearance {
        switch self {
        case .system: return system
        case .light: return .light
        case .dark: return .dark
        }
    }
}

/// The PlantUML source to render in an appearance. PlantUML's `-darkmode`
/// option works only on the command line; its local server ignores it. A dark
/// render therefore adds two skinparams after the @start line:
/// `reversecolor dark` inverts the lightness of all colours, and a transparent
/// background shows the window behind the diagram. A source that sets its own
/// look with `!theme`, a `<style>` block or a colour skinparam keeps it, and so
/// do diagram kinds that do not use skinparams, such as ditaa or JSON.
struct PlantUMLStyledSource: Equatable {
    static let darkLines = ["skinparam reversecolor dark", "skinparam backgroundColor transparent"]
    /// The @start kinds that use skinparams. PlantUML wraps a source without
    /// a @start line in @startuml.
    static let styledKinds: Set<String> = ["uml", "mindmap", "wbs", "gantt", "salt", "ebnf", "regex", "chen", "board", "nwdiag", "wire", "chronology"]

    /// The source that PlantUML renders.
    private(set) var source: String
    /// The line after which the dark lines were added, counted from 1 as
    /// PlantUML counts, or nil when the source is unchanged.
    private(set) var insertedAfter: Int?

    init(_ source: String, appearance: DiagramAppearance) {
        self.source = source
        insertedAfter = nil
        guard appearance == .dark, !Self.hasOwnStyle(source) else { return }
        let lines = Self.darkLines.joined(separator: "\n")
        guard let start = source.firstMatch(of: #/(?m)^[ \t]*@start(\w*)/#) else {
            // PlantUML adds @startuml as line 1, so the added lines follow it.
            self.source = lines + "\n" + source
            insertedAfter = 1
            return
        }
        guard Self.styledKinds.contains(start.output.1.lowercased()) else { return }
        var styled = source
        if let newline = source[start.range.upperBound...].firstIndex(where: \.isNewline) {
            styled.insert(contentsOf: lines + "\n", at: source.index(after: newline))
        } else {
            styled += "\n" + lines
        }
        self.source = styled
        insertedAfter = source[..<start.range.lowerBound].filter(\.isNewline).count + 1
    }

    /// True when the source chooses its own theme, style or colours.
    static func hasOwnStyle(_ source: String) -> Bool {
        source.range(of: #"(?im)!theme\b|<style\b|^\s*skinparam\b[^\n{]*(colou?r|monochrome)|^\s*skinparam\s+\w+\s*\{[^}]*colou?r"#, options: .regularExpression) != nil
    }

    /// The line in the original source for a line that PlantUML reported.
    /// A line that PlantUML reports in the added lines maps to the @start line.
    func originalLine(_ line: Int) -> Int {
        guard let insertedAfter else { return line }
        return line > insertedAfter + Self.darkLines.count ? line - Self.darkLines.count : min(line, insertedAfter)
    }

    /// The message with each line number changed to the line in the original source.
    func mappingLines(in message: String) -> String {
        guard insertedAfter != nil else { return message }
        var result = message
        for match in message.matches(of: #/(?i)\bline\s+(\d+)/#).reversed() {
            guard let number = Int(match.output.1) else { continue }
            result.replaceSubrange(match.output.1.startIndex..<match.output.1.endIndex, with: String(originalLine(number)))
        }
        return result
    }
}

enum RendererError: LocalizedError {
    case jarMissing
    case jarNotFound(String)
    case engineNotFound(String)
    case javaMissing
    case serverStopped(Int32)
    case renderFailed(String)
    case mermaidUnavailable(String)

    var errorDescription: String? {
        switch self {
        case .jarMissing: return "No PlantUML renderer is set up. Open Settings to download PlantUML or choose a JAR."
        case .jarNotFound(let path): return "The PlantUML JAR was not found at \(path). Choose another JAR in Settings."
        case .engineNotFound(let path): return "The PlantUML engine at \(path) is missing or cannot run. Open Settings and click Update PlantUML."
        case .javaMissing: return "Java was not found. Install a Java runtime, then restart Diagram Studio."
        case .serverStopped(let status): return "PlantUML stopped while starting (exit status \(status)). Check the renderer in Settings."
        case .renderFailed(let message): return message.isEmpty ? "PlantUML could not render this source." : message
        case .mermaidUnavailable(let message): return message
        }
    }
}

enum PlantUMLDiagnostics {
    private static let fallback = "The diagram source could not be rendered. Check the highlighted source."
    private static let advice = " Check the highlighted diagram source."

    static func summary(from data: Data) -> String {
        guard let decoded = String(data: data, encoding: .utf8) else { return fallback }

        // PlantUML's error image repeats the source and writes the error in red
        // below the failing line. That red text is the most precise message.
        let errorText = decoded.matches(of: #/(?is)<text\b[^>]*\bfill="#(?:f00|ff0000)"[^>]*>(.*?)</text>/#)
            .map { plainText(String($0.output.1)) }.filter { !$0.isEmpty }.joined(separator: " ")
        let text = plainText(decoded)
        guard !text.isEmpty else { return fallback }
        let line = (text.firstMatch(of: #/\(line (\d+)\)/#).flatMap { Int($0.output.1) } ?? lineNumber(in: text)).map { "Line \($0): " } ?? ""

        // PlantUML prepends marketing and welcome text to its error responses.
        // Prefer the actionable diagnostic and keep service metadata out of the UI.
        let detail = errorText.isEmpty ? text : errorText
        if let range = detail.range(of: #"(?i)cannot include\s+(.+)$"#, options: .regularExpression) {
            let file = String(detail[range]).replacingOccurrences(of: #"(?i)^cannot include\s+"#, with: "", options: .regularExpression)
            return "\(line)Could not include ‘\(file)’. Check that the file exists and is accessible."
        }
        if !errorText.isEmpty { return "\(line)\(sentence(errorText))\(advice)" }
        if let match = text.range(of: #"(?i)(syntax error[^.]*)(?:\.|$)"#, options: .regularExpression) {
            return "\(line)\(sentence(String(text[match])))\(advice)"
        }
        return fallback
    }

    /// The part of a summary that the source editor shows at the failing line,
    /// without the line number and the advice to check the highlighted line.
    static func editorMessage(for summary: String) -> String {
        var message = summary.replacingOccurrences(of: #"^Line \d+: "#, with: "", options: .regularExpression)
        if message.hasSuffix(advice) { message.removeLast(advice.count) }
        return message
    }

    static func lineNumber(in message: String) -> Int? {
        guard let match = message.range(of: #"(?i)\bline\s+(\d+)"#, options: .regularExpression),
              let number = Int(message[match].split(whereSeparator: { !$0.isNumber }).last ?? "") else { return nil }
        return number
    }

    /// Text without tags, scripts and styles, with entities decoded and whitespace collapsed.
    private static func plainText(_ markup: String) -> String {
        var text = markup
        for pattern in [#"(?is)<(script|style)\b[^>]*>.*?</\1>"#, #"(?s)<[^>]+>"#] {
            if let regex = try? NSRegularExpression(pattern: pattern) {
                text = regex.stringByReplacingMatches(in: text, range: NSRange(text.startIndex..., in: text), withTemplate: " ")
            }
        }
        let entities = ["&nbsp;": " ", "&quot;": "\"", "&#39;": "'", "&apos;": "'", "&lt;": "<", "&gt;": ">", "&amp;": "&"]
        for (entity, replacement) in entities { text = text.replacingOccurrences(of: entity, with: replacement) }
        return text.components(separatedBy: .whitespacesAndNewlines).filter { !$0.isEmpty }.joined(separator: " ")
    }

    /// Ends the text with a period unless it already ends a sentence.
    private static func sentence(_ text: String) -> String {
        text.last.map { ".!?".contains($0) } == true ? text : text + "."
    }
}

/// The program that runs PlantUML: the native engine, or Java with a JAR.
enum PlantUMLEngine: Equatable {
    case native(String)
    case jar(java: String, jar: String)

    static let nativePathKey = "plantumlNativePath"
    static let jarPathKey = "plantumlJarPath"
    static let javaCandidates = ["/opt/homebrew/bin/java", "/usr/local/bin/java", "/usr/bin/java"]

    /// The native engine when it can run, otherwise a configured JAR. Throws
    /// an error that names the missing file when neither is usable.
    static func current(defaults: UserDefaults = .standard, javaCandidates: [String] = javaCandidates) throws -> PlantUMLEngine {
        let files = FileManager.default
        let nativePath = defaults.string(forKey: nativePathKey).flatMap { $0.isEmpty ? nil : $0 }
        if let nativePath, files.isExecutableFile(atPath: nativePath) { return .native(nativePath) }
        if let jarPath = defaults.string(forKey: jarPathKey), !jarPath.isEmpty {
            guard files.fileExists(atPath: jarPath) else { throw RendererError.jarNotFound(jarPath) }
            guard let java = javaCandidates.first(where: { files.isExecutableFile(atPath: $0) }) else { throw RendererError.javaMissing }
            return .jar(java: java, jar: jarPath)
        }
        if let nativePath { throw RendererError.engineNotFound(nativePath) }
        throw RendererError.jarMissing
    }

    /// Identifies the engine build by its file path, modification date and
    /// size. Installing or choosing another engine changes it, so renders
    /// cached for the previous engine are not used.
    var identity: String {
        let (kind, path) = switch self {
        case .native(let path): ("native", path)
        case .jar(let java, let jar): ("jar:\(java)", jar)
        }
        let attributes = try? FileManager.default.attributesOfItem(atPath: path)
        let date = (attributes?[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0
        let size = (attributes?[.size] as? NSNumber)?.intValue ?? 0
        return "\(kind):\(path):\(date):\(size)"
    }
}

struct PlantUMLRenderer: DiagramRenderer {
    let id = "plantuml"
    let displayName = "PlantUML"
    var cache = RenderCache.shared

    func render(_ source: String, appearance: DiagramAppearance) async throws -> String {
        let styled = PlantUMLStyledSource(source, appearance: appearance)
        let data = try await cached(source, format: "svg", appearance: appearance) { engine in
            do {
                let data = try await request(styled.source, format: "svg", engine: engine)
                guard let svg = String(data: data, encoding: .utf8), svg.contains("<svg") else {
                    throw RendererError.renderFailed(PlantUMLDiagnostics.summary(from: data))
                }
                if let svgStart = svg.range(of: "<svg"),
                   svg[..<svgStart.lowerBound].localizedCaseInsensitiveContains("ERROR") {
                    throw RendererError.renderFailed(PlantUMLDiagnostics.summary(from: data))
                }
                return data
            } catch RendererError.renderFailed(let message) {
                // Errors name the lines of the source the user wrote.
                throw RendererError.renderFailed(styled.mappingLines(in: message))
            }
        }
        // The cache keeps what PlantUML wrote, so a stored result is checked as well.
        return try SVGSanitizer.sanitize(String(decoding: data, as: UTF8.self))
    }

    func cachedRender(_ source: String, appearance: DiagramAppearance) -> String? {
        guard Self.isCacheable(source), let engine = try? PlantUMLEngine.current() else { return nil }
        let key = RenderCache.Key(renderer: id, format: "svg", engine: engine.identity, appearance: appearance, source: source)
        return cache.data(for: key).flatMap { try? SVGSanitizer.sanitize(String(decoding: $0, as: UTF8.self)) }
    }

    func renderPNG(_ source: String) async throws -> Data {
        try await cached(source, format: "png") { engine in try await request(source, format: "png", engine: engine) }
    }

    func renderPDF(_ source: String) async throws -> Data {
        try await cached(source, format: "pdf") { engine in try await renderPDF(source, engine: engine) }
    }

    /// Sources that read files or URLs, the clock, chance or the environment
    /// can render differently from the same text, so their results are not
    /// cached. Syntax errors are not cached either: they are quick to find
    /// again, and a fix in an included file must show.
    static func isCacheable(_ source: String) -> Bool {
        source.range(of: #"(?i)!include|!import|!theme\s+\S+\s+from\b|<img[:\s]|%(date|now|random|load_json|getenv|file_exists|dirpath|filename)\b"#, options: .regularExpression) == nil
    }

    /// Uses a stored result for the source, appearance and current engine, or
    /// renders and stores it. Engine failures throw before anything is stored.
    private func cached(_ source: String, format: String, appearance: DiagramAppearance = .light, render: (PlantUMLEngine) async throws -> Data) async throws -> Data {
        let engine = try PlantUMLEngine.current()
        guard Self.isCacheable(source) else { return try await render(engine) }
        let key = RenderCache.Key(renderer: id, format: format, engine: engine.identity, appearance: appearance, source: source)
        return try await cache.data(for: key) { try await render(engine) }
    }

    private func renderPDF(_ source: String, engine: PlantUMLEngine) async throws -> Data {
        let executable: String
        let arguments: [String]
        switch engine {
        case .native(let path):
            executable = path
            arguments = ["-pipe", "-tpdf"]
        case .jar(let java, let jar):
            executable = java
            arguments = ["-jar", jar, "-pipe", "-tpdf"]
        }
        return try await Task.detached {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: executable)
            process.arguments = arguments
            let input = Pipe(), output = Pipe(), errors = Pipe()
            process.standardInput = input; process.standardOutput = output; process.standardError = errors
            try process.run()
            input.fileHandleForWriting.write(Data(source.utf8))
            try? input.fileHandleForWriting.close()
            let data = output.fileHandleForReading.readDataToEndOfFile()
            let message = errors.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            guard process.terminationStatus == 0, data.starts(with: Data("%PDF".utf8)) else {
                throw RendererError.renderFailed(String(decoding: message, as: UTF8.self))
            }
            return data
        }.value
    }

    private func request(_ source: String, format: String, engine: PlantUMLEngine) async throws -> Data {
        switch engine {
        case .native(let path):
            return try await PlantUMLServer.shared.renderData(source, format: format, executable: path, arguments: { @Sendable port in
                ["--http-server:\(port):127.0.0.1"]
            })
        case .jar(let java, let jar):
            return try await PlantUMLServer.shared.renderData(source, format: format, executable: java, arguments: { @Sendable port in
                ["-jar", jar, "-picoweb:\(port):127.0.0.1"]
            })
        }
    }
}

/// Holds one local PlantUML process open for the lifetime of the app. Edits are
/// sent over loopback HTTP, so the native image/JVM startup cost is paid once.
/// Tracks the running PlantUML server outside the actor. App termination must
/// stop it synchronously, and a PID file per app instance lets the next launch
/// stop a server that a crashed or force-quit instance left behind.
final class PlantUMLServerProcesses: @unchecked Sendable {
    static let shared = PlantUMLServerProcesses()
    private let lock = NSLock()
    private var process: Process?

    private static var directory: URL? {
        try? FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
            .appendingPathComponent("DiagramStudio/servers", isDirectory: true)
    }

    func track(_ server: Process?) {
        lock.lock(); defer { lock.unlock() }
        process = server
        guard let directory = Self.directory else { return }
        let record = directory.appendingPathComponent("\(getpid()).pid")
        // Without a record, only the cleanup after a crash is lost; rendering still works.
        if let server, let executable = server.executableURL?.path {
            try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try? "\(server.processIdentifier)\n\(executable)".write(to: record, atomically: true, encoding: .utf8)
        } else {
            try? FileManager.default.removeItem(at: record)
        }
    }

    func terminate() {
        lock.lock(); let server = process; lock.unlock()
        server?.terminate()
        track(nil)
    }

    /// Stops servers recorded by app instances that are no longer running.
    static func terminateOrphans() {
        guard let directory,
              let records = try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil) else { return }
        for record in records where record.pathExtension == "pid" {
            guard let appPID = pid_t(record.deletingPathExtension().lastPathComponent),
                  kill(appPID, 0) != 0, errno == ESRCH else { continue }
            let fields = (try? String(contentsOf: record, encoding: .utf8))?.split(separator: "\n", maxSplits: 1).map(String.init) ?? []
            // Only signal the PID if it still runs the recorded executable; the
            // number may have been reused by an unrelated process.
            if fields.count == 2, let serverPID = pid_t(fields[0]), executablePath(of: serverPID) == URL(fileURLWithPath: fields[1]).resolvingSymlinksInPath().path {
                kill(serverPID, SIGTERM)
            }
            try? FileManager.default.removeItem(at: record)
        }
    }

    private static func executablePath(of pid: pid_t) -> String? {
        var buffer = [CChar](repeating: 0, count: 4 * Int(MAXPATHLEN))
        guard proc_pidpath(pid, &buffer, UInt32(buffer.count)) > 0 else { return nil }
        return URL(fileURLWithPath: String(cString: buffer)).resolvingSymlinksInPath().path
    }
}

/// Asks the OS for a loopback TCP port. Binding to port 0 makes the kernel
/// choose a port that is free at that moment. The socket is closed right away
/// so that PlantUML can bind the same port.
enum LoopbackPort {
    static func available() throws -> Int {
        let descriptor = socket(AF_INET, SOCK_STREAM, 0)
        guard descriptor >= 0 else { throw RendererError.renderFailed("Could not find a free local port for PlantUML.") }
        defer { close(descriptor) }
        var address = sockaddr_in()
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        address.sin_family = sa_family_t(AF_INET)
        address.sin_addr.s_addr = inet_addr("127.0.0.1")
        var length = socklen_t(MemoryLayout<sockaddr_in>.size)
        let bound = withUnsafeMutablePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { socketAddress in
                bind(descriptor, socketAddress, length) == 0 && getsockname(descriptor, socketAddress, &length) == 0
            }
        }
        let port = Int(UInt16(bigEndian: address.sin_port))
        guard bound, port > 0 else { throw RendererError.renderFailed("Could not find a free local port for PlantUML.") }
        return port
    }
}

/// Finds the TCP sockets that a process listens on, so the app only talks to
/// the PlantUML server it started and not to another program on the port.
enum ListeningSocket {
    static func isOwned(by pid: pid_t, port: Int) -> Bool {
        let size = proc_pidinfo(pid, PROC_PIDLISTFDS, 0, nil, 0)
        guard size > 0 else { return false }
        let stride = MemoryLayout<proc_fdinfo>.stride
        // Leave room for descriptors opened between the two calls.
        var descriptors = [proc_fdinfo](repeating: proc_fdinfo(), count: Int(size) / stride + 16)
        let filled = descriptors.withUnsafeMutableBytes { buffer in
            proc_pidinfo(pid, PROC_PIDLISTFDS, 0, buffer.baseAddress, Int32(buffer.count))
        }
        guard filled > 0 else { return false }
        for descriptor in descriptors.prefix(Int(filled) / stride) where descriptor.proc_fdtype == PROX_FDTYPE_SOCKET {
            var info = socket_fdinfo()
            let length = proc_pidfdinfo(pid, descriptor.proc_fd, PROC_PIDFDSOCKETINFO, &info, Int32(MemoryLayout<socket_fdinfo>.size))
            guard length == MemoryLayout<socket_fdinfo>.size, info.psi.soi_kind == SOCKINFO_TCP else { continue }
            let tcp = info.psi.soi_proto.pri_tcp
            let localPort = Int(UInt16(bigEndian: UInt16(truncatingIfNeeded: tcp.tcpsi_ini.insi_lport)))
            if tcp.tcpsi_state == TSI_S_LISTEN, localPort == port { return true }
        }
        return false
    }
}

actor PlantUMLServer {
    static let shared = PlantUMLServer()
    /// PlantUML renders each request on its own thread. A few at a time keep a
    /// document with many diagrams fast without taking over the Mac.
    static let defaultConcurrency = min(4, max(1, ProcessInfo.processInfo.activeProcessorCount / 2))
    private let freePort: @Sendable () throws -> Int
    private let attempts: Int
    private let readinessTimeout: Duration
    private let processes: PlantUMLServerProcesses?
    private let ownsPort: @Sendable (pid_t, Int) -> Bool
    private let maxConcurrentRequests: Int
    private var process: Process?
    private var baseURL: URL?
    private var starting: Task<URL, Error>?
    private var activeRequests = 0
    private var requestWaiters: [(id: UUID, continuation: CheckedContinuation<Void, Error>)] = []

    /// Tests pass their own port source, ownership check and no process record.
    init(freePort: @escaping @Sendable () throws -> Int = { try LoopbackPort.available() }, attempts: Int = 3,
         readinessTimeout: Duration = .seconds(5), processes: PlantUMLServerProcesses? = .shared,
         ownsPort: @escaping @Sendable (pid_t, Int) -> Bool = { ListeningSocket.isOwned(by: $0, port: $1) },
         maxConcurrentRequests: Int = PlantUMLServer.defaultConcurrency) {
        self.freePort = freePort
        self.attempts = attempts
        self.readinessTimeout = readinessTimeout
        self.processes = processes
        self.ownsPort = ownsPort
        self.maxConcurrentRequests = max(1, maxConcurrentRequests)
    }

    var isRunning: Bool { process?.isRunning == true }

    func renderData(_ source: String, format: String, executable: String,
                    arguments: @escaping @Sendable (Int) -> [String]) async throws -> Data {
        try await acquireRequestSlot()
        defer { releaseRequestSlot() }
        let baseURL = try await running(executable: executable, arguments: arguments)
        let encoded = try PlantUMLServer.encode(source)
        guard let url = URL(string: "plantuml/\(format)/\(encoded)", relativeTo: baseURL)?.absoluteURL else {
            throw RendererError.renderFailed("Could not prepare the local PlantUML request.")
        }
        let (data, response) = try await URLSession.shared.data(from: url)
        let statusCode = (response as? HTTPURLResponse)?.statusCode ?? -1
        guard statusCode == 200 else {
            throw RendererError.renderFailed(PlantUMLDiagnostics.summary(from: data))
        }
        return data
    }

    /// Returns the server's address and starts it first if needed. Concurrent
    /// requests share one start, and a cancelled request does not cancel it.
    private func running(executable: String, arguments: @escaping @Sendable (Int) -> [String]) async throws -> URL {
        if let starting { return try await starting.value }
        if process?.isRunning == true, let baseURL { return baseURL }
        let task = Task {
            try await start(executable: executable, arguments: arguments)
            guard let baseURL else { throw RendererError.renderFailed("The local PlantUML server did not start.") }
            return baseURL
        }
        starting = task
        defer { starting = nil }
        return try await task.value
    }

    /// Waits until fewer than `maxConcurrentRequests` requests run. A request
    /// that is cancelled while it waits leaves the queue at once.
    private func acquireRequestSlot() async throws {
        try Task.checkCancellation()
        if activeRequests < maxConcurrentRequests {
            activeRequests += 1
            return
        }
        let id = UUID()
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                if Task.isCancelled {
                    continuation.resume(throwing: CancellationError())
                } else {
                    requestWaiters.append((id, continuation))
                }
            }
        } onCancel: {
            Task { await self.cancelWaiter(id) }
        }
    }

    private func cancelWaiter(_ id: UUID) {
        guard let index = requestWaiters.firstIndex(where: { $0.id == id }) else { return }
        requestWaiters.remove(at: index).continuation.resume(throwing: CancellationError())
    }

    /// Hands the slot to the next waiting request, or frees it.
    private func releaseRequestSlot() {
        if requestWaiters.isEmpty {
            activeRequests -= 1
        } else {
            requestWaiters.removeFirst().continuation.resume()
        }
    }

    func stop() {
        process?.terminate()
        process = nil
        self.baseURL = nil
        processes?.track(nil)
    }

    /// Starts PlantUML on a port that the OS reports as free. Another program
    /// can take that port before PlantUML binds it. PlantUML then exits, or
    /// our process does not own the listener, and the next attempt uses a new
    /// port.
    func start(executable: String, arguments: (Int) -> [String]) async throws {
        // Drop the previous server first, so its address is never paired with
        // a new process that is still starting.
        stop()
        var failure = RendererError.serverStopped(0)
        for _ in 0..<attempts {
            let port = try freePort()
            let server = Process()
            server.executableURL = URL(fileURLWithPath: executable)
            server.arguments = arguments(port)
            server.standardOutput = FileHandle.nullDevice
            server.standardError = FileHandle.nullDevice
            try server.run()
            let url = URL(string: "http://127.0.0.1:\(port)/")!
            process = server
            processes?.track(server)
            switch try await waitUntilReady(server, port: port, at: url) {
            case .ready:
                baseURL = url
                return
            case .exited:
                failure = .serverStopped(server.terminationStatus)
            case .foreignListener:
                failure = .renderFailed("Another program answered on PlantUML's local port. Try again, or check the renderer in Settings.")
            }
            stop()
        }
        throw failure
    }

    private enum Readiness { case ready, exited, foreignListener }

    /// Waits until PlantUML answers or the process exits. A response counts
    /// only while our process runs and owns the listening socket, so another
    /// program on the same port is never used. The ownership check runs once.
    private func waitUntilReady(_ server: Process, port: Int, at baseURL: URL) async throws -> Readiness {
        guard let url = URL(string: "plantuml/txt/\(try PlantUMLServer.encode("@startuml\nA -> B\n@enduml"))", relativeTo: baseURL)?.absoluteURL else {
            throw RendererError.renderFailed("Could not prepare the local PlantUML request.")
        }
        let deadline = ContinuousClock.now + readinessTimeout
        while ContinuousClock.now < deadline {
            if !server.isRunning { return .exited }
            do {
                var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData)
                request.timeoutInterval = 0.5
                let (_, response) = try await URLSession.shared.data(for: request)
                if let response = response as? HTTPURLResponse, Self.isPlantUML(response), server.isRunning {
                    return ownsPort(server.processIdentifier, port) ? .ready : .foreignListener
                }
            } catch {
                // The server refuses connections until it has started.
            }
            try? await Task.sleep(for: .milliseconds(50))
        }
        if !server.isRunning { return .exited }
        stop()
        throw RendererError.renderFailed("PlantUML's local server did not start in time. Try again, or check the renderer in Settings.")
    }

    /// PlantUML's built-in web server names itself and describes the diagram
    /// in its response headers.
    static func isPlantUML(_ response: HTTPURLResponse) -> Bool {
        guard response.statusCode == 200 else { return false }
        let server = response.value(forHTTPHeaderField: "Server") ?? ""
        return server.hasPrefix("PlantUML") || response.value(forHTTPHeaderField: "X-PlantUML-Diagram-Description") != nil
    }

    static func encode(_ source: String) throws -> String {
        let input = Array(source.utf8)
        var compressed = [UInt8](repeating: 0, count: Int(compressBound(uLong(input.count))))
        var compressedLength = uLong(compressed.count)
        let result = input.withUnsafeBytes { inputBuffer in
            compressed.withUnsafeMutableBytes { outputBuffer in
                compress2(outputBuffer.bindMemory(to: Bytef.self).baseAddress,
                          &compressedLength,
                          inputBuffer.bindMemory(to: Bytef.self).baseAddress,
                          uLong(input.count), Z_BEST_COMPRESSION)
            }
        }
        guard result == Z_OK, compressedLength > 6 else {
            throw RendererError.renderFailed("Could not encode the PlantUML source for local rendering.")
        }
        // PlantUML URLs contain raw DEFLATE data (the zlib wrapper is removed)
        // and use a URL-safe Base64 alphabet without '=' padding.
        let deflate = compressed[2..<Int(compressedLength - 4)]
        let alphabet = Array("0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz-_")
        var encoded = String()
        encoded.reserveCapacity((deflate.count * 4 + 2) / 3)
        var index = deflate.startIndex
        while index < deflate.endIndex {
            let remaining = deflate.distance(from: index, to: deflate.endIndex)
            let a = Int(deflate[index]); index = deflate.index(after: index)
            let b = remaining > 1 ? Int(deflate[index]) : 0
            if remaining > 1 { index = deflate.index(after: index) }
            let c = remaining > 2 ? Int(deflate[index]) : 0
            if remaining > 2 { index = deflate.index(after: index) }
            let values = [a >> 2, ((a & 3) << 4) | (b >> 4), ((b & 15) << 2) | (c >> 6), c & 63]
            for value in values.prefix(remaining + 1) { encoded.append(alphabet[value]) }
        }
        return encoded
    }
}

enum PlantUMLInstaller {
    private struct Release: Decodable { let assets: [Asset] }
    private struct Asset: Decodable { let name: String; let browser_download_url: URL; let digest: String? }

    static func installLatest() async throws -> String {
        #if !arch(arm64)
        throw NSError(domain: "DiagramStudio", code: 2, userInfo: [NSLocalizedDescriptionKey: "The official native download currently targets Apple Silicon. On Intel Macs, select a PlantUML JAR and use Java."])
        #endif
        let api = URL(string: "https://api.github.com/repos/plantuml/plantuml/releases/latest")!
        var request = URLRequest(url: api)
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        let (metadata, _) = try await URLSession.shared.data(for: request)
        let release = try JSONDecoder().decode(Release.self, from: metadata)
        guard let asset = release.assets.first(where: { $0.name.hasPrefix("native-plantuml-macos-arm64-") && $0.name.hasSuffix(".zip") }),
              let digest = asset.digest, digest.hasPrefix("sha256:") else {
            throw NSError(domain: "DiagramStudio", code: 3, userInfo: [NSLocalizedDescriptionKey: "GitHub's latest stable release did not include a verifiable Apple Silicon binary."])
        }
        let (archiveURL, _) = try await URLSession.shared.download(from: asset.browser_download_url)
        let archiveData = try Data(contentsOf: archiveURL)
        let actual = SHA256.hash(data: archiveData).map { String(format: "%02x", $0) }.joined()
        guard actual == String(digest.dropFirst("sha256:".count)) else {
            throw NSError(domain: "DiagramStudio", code: 4, userInfo: [NSLocalizedDescriptionKey: "The downloaded PlantUML file did not pass its SHA-256 check."])
        }
        let version = asset.name.replacingOccurrences(of: "native-plantuml-macos-arm64-", with: "").replacingOccurrences(of: ".zip", with: "")
        let root = try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
            .appendingPathComponent("DiagramStudio/engines/plantuml/\(version)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let extracted = root.appendingPathComponent("plantuml")
        // There is usually no previous copy; unzip overwrites one it could not remove.
        try? FileManager.default.removeItem(at: extracted)
        let tempZip = root.appendingPathComponent("download.zip")
        try archiveData.write(to: tempZip, options: .atomic)
        let unzip = Process(); unzip.executableURL = URL(fileURLWithPath: "/usr/bin/unzip")
        unzip.arguments = ["-oq", tempZip.path, "-d", root.path]
        let errors = Pipe(); unzip.standardError = errors
        try unzip.run()
        let unzipMessage = String(decoding: errors.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        unzip.waitUntilExit()
        try? FileManager.default.removeItem(at: tempZip)
        guard unzip.terminationStatus == 0, FileManager.default.fileExists(atPath: extracted.path) else {
            let detail = unzipMessage.isEmpty ? "" : " \(unzipMessage)"
            throw NSError(domain: "DiagramStudio", code: 5, userInfo: [NSLocalizedDescriptionKey: "Could not unpack the PlantUML download.\(detail)"])
        }
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: extracted.path)
        UserDefaults.standard.set(extracted.path, forKey: PlantUMLEngine.nativePathKey)
        return version
    }
}

struct RendererRegistry {
    private let renderers: [String: any DiagramRenderer]

    init(renderers: [any DiagramRenderer] = [PlantUMLRenderer(), MermaidRenderer()]) {
        self.renderers = Dictionary(uniqueKeysWithValues: renderers.map { ($0.id, $0) })
    }

    var ids: [String] { Array(renderers.keys).sorted() }
    func renderer(for id: String) -> (any DiagramRenderer)? { renderers[id] }
    func displayName(for id: String) -> String { renderers[id]?.displayName ?? id }
}
