import Darwin
import Foundation
import CryptoKit

/// Renders PlantUML with PlantUML's official native image for macOS on
/// Apple Silicon, which the app downloads (`PlantUMLNativeRelease`). The
/// image runs as one long-lived process under `sandbox-exec` with the
/// bundled profile `plantuml-native.sb`: it reads diagrams on standard input
/// and writes each SVG to standard output, followed by a delimiter line.
/// The profile denies the network, the user's files and every program
/// except the bundled Graphviz `dot`, which inherits the sandbox. See
/// docs/plantuml-native-sandbox-spike.md.
///
/// PlantUML has dark mode only as a command-line option, so the engine
/// keeps one process for each appearance, started at its first render.
/// Renders run one at a time. A render that takes longer than `timeout`
/// fails with `RendererError.engineUnavailable`, as in `PlantUMLEngine`,
/// and its process is stopped; the next render starts a new one, which
/// takes about 0.2 s. A process is also replaced after `rendersPerProcess`
/// renders, because its memory grows slowly, and stopped after `idleTime`
/// without renders.
///
/// The engine cannot read the document's folder, so diagrams that include
/// local files render with `PlantUMLEngine` (`PlantUMLEngine.readsFiles`).
@MainActor
package final class PlantUMLNativeEngine {
    /// The engine is not installed, its process could not start, or it
    /// stopped during a render. The app then renders with `PlantUMLEngine`.
    /// A timeout is not this error: it throws
    /// `RendererError.engineUnavailable`, as the browser engine does.
    package struct Unavailable: LocalizedError, Equatable {
        package let message: String
        package var errorDescription: String? { message }
    }

    /// The programs and the profile that a process needs.
    package struct Programs: Equatable, Sendable {
        package var plantUML: URL
        /// The bundled Graphviz `dot`, or nil to let PlantUML use Smetana,
        /// its own port of Graphviz.
        package var dot: URL?
        package var profile: URL

        package init(plantUML: URL, dot: URL?, profile: URL) {
            self.plantUML = plantUML
            self.dot = dot
            self.profile = profile
        }
    }

    /// The Graphviz release that `Scripts/build-graphviz.sh` builds for the
    /// app bundle.
    package nonisolated static let graphvizVersion = "16.1.0"

    /// The sandbox profile in the bundled resources.
    package nonisolated static var profile: URL? {
        Bundle.module.url(forResource: "plantuml-native", withExtension: "sb", subdirectory: "PlantUMLNative")
    }

    /// The bundled Graphviz `dot`, in the app's Contents/Helpers.
    package nonisolated static var bundledDot: URL? {
        let dot = Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/dot")
        return FileManager.default.isExecutableFile(atPath: dot.path) ? dot : nil
    }

    /// Identifies the PlantUML version, the layout engine and the profile,
    /// for the key of a cached render.
    package nonisolated static func identity(version: String, hasDot: Bool) -> String {
        let layout = hasDot ? "dot-\(graphvizVersion)" : "smetana"
        return "plantuml-native:\(version):\(layout):\(profileDigest)"
    }

    private nonisolated static let profileDigest: String = {
        let data = profile.flatMap { try? Data(contentsOf: $0) } ?? Data()
        return SHA256.hash(data: data).prefix(6).map { String(format: "%02x", $0) }.joined()
    }()

    package let timeout: Duration
    let idleTime: Duration
    let rendersPerProcess: Int
    private let programs: @MainActor () -> Programs?
    private var processes: [DiagramAppearance: PlantUMLNativeProcess] = [:]
    /// The last render in line. Each render waits for the one before it.
    private var lastOperation: Task<Void, Never>?
    private var idleTimer: Task<Void, Never>?
    /// How many processes the engine started. Tests read it.
    package private(set) var processStarts = 0

    package init(timeout: Duration = .seconds(20), idleTime: Duration = .seconds(90), rendersPerProcess: Int = 500, programs: @escaping @MainActor () -> Programs?) {
        self.timeout = timeout
        self.idleTime = idleTime
        self.rendersPerProcess = rendersPerProcess
        self.programs = programs
    }

    /// Renders source to SVG. The theme goes after `@startuml`, as in
    /// `PlantUMLEngine`. A source error throws `RendererError.renderFailed`
    /// with the failing line of the source without the theme. A render that
    /// does not finish in time throws `RendererError.engineUnavailable`. A
    /// process that cannot start or stops throws `Unavailable`.
    package func svg(for source: String, appearance: DiagramAppearance, theme: DiagramTheme = .classic) async throws -> String {
        // Line breaks first, so the theme's line numbers match PlantUML's.
        let themed = theme.applied(toPlantUML: Self.normalizedLineBreaks(source))
        let request = Self.frame(themed.text)
        let reply = try await serially {
            let process = try self.process(for: appearance)
            let reply: String
            do {
                reply = try await process.reply(to: request.text, timeout: self.timeout)
            } catch PlantUMLNativeProcess.Failure.timedOut {
                self.stop(appearance, force: true)
                throw self.timeoutError
            } catch {
                self.stop(appearance, force: true)
                let reason = (error as? PlantUMLNativeProcess.Failure)?.reason ?? error.localizedDescription
                throw Unavailable(message: String(localized: "The native PlantUML engine stopped: \(reason)"))
            }
            if process.renders >= self.rendersPerProcess { self.stop(appearance, force: false) }
            return reply
        }
        // Off the main actor: a large diagram's SVG takes a while to check.
        return try await Task.detached(priority: .userInitiated) {
            try Self.result(of: reply, request: request, sourceLine: themed.sourceLine)
        }.value
    }

    /// Stops the processes. The next render starts a new one.
    package func stopAll() {
        idleTimer?.cancel()
        for appearance in Array(processes.keys) { stop(appearance, force: false) }
    }

    /// A render that runs out of time is not a source error: a slow or busy
    /// engine can render the same source in time later, so it is tried again.
    private var timeoutError: RendererError {
        .engineUnavailable(String(localized: "PlantUML did not finish rendering within \(timeout.components.seconds) seconds. Simplify the diagram and try again."))
    }

    private func process(for appearance: DiagramAppearance) throws -> PlantUMLNativeProcess {
        if let process = processes[appearance], process.isRunning { return process }
        processes[appearance] = nil
        guard let programs = programs() else {
            throw Unavailable(message: String(localized: "The native PlantUML engine is not installed."))
        }
        do {
            let process = try PlantUMLNativeProcess(programs: programs, dark: appearance == .dark)
            processStarts += 1
            processes[appearance] = process
            return process
        } catch {
            throw Unavailable(message: String(localized: "The native PlantUML engine could not start: \(error.localizedDescription)"))
        }
    }

    private func stop(_ appearance: DiagramAppearance, force: Bool) {
        processes.removeValue(forKey: appearance)?.stop(force: force)
    }

    /// Runs a render after the ones before it. A render that is cancelled
    /// while it waits does not run.
    private func serially<T>(_ operation: @escaping @MainActor () async throws -> T) async throws -> T {
        idleTimer?.cancel()
        let previous = lastOperation
        let task = Task { @MainActor in
            await previous?.value
            try Task.checkCancellation()
            let activity = ProcessInfo.processInfo.beginActivity(options: .userInitiated, reason: "Rendering a PlantUML diagram")
            defer { ProcessInfo.processInfo.endActivity(activity) }
            return try await operation()
        }
        lastOperation = Task { @MainActor in
            _ = await task.result
            self.scheduleIdleStop()
        }
        return try await withTaskCancellationHandler { try await task.value } onCancel: { task.cancel() }
    }

    private func scheduleIdleStop() {
        idleTimer?.cancel()
        idleTimer = Task { @MainActor [idleTime] in
            try? await Task.sleep(for: idleTime)
            guard !Task.isCancelled else { return }
            self.stopAll()
        }
    }

    // MARK: Requests and replies

    /// The text that the process reads for one diagram, and the line of the
    /// `@start` line in the themed source, counted from 1, or 0 when the
    /// engine added one.
    package struct Request: Equatable, Sendable {
        package let text: String
        package let startLine: Int
    }

    /// PlantUML reads diagrams, not requests, so each request must be
    /// exactly one `@start` to `@end` block. A second block would give a
    /// second reply, and a block without its end gives no reply; either way
    /// a later reply would go to the wrong render.
    ///
    /// In `-pipe` mode PlantUML splits lines at `\n`, `\r\n` and a lone
    /// `\r`, but not at U+2028 or U+0085. A block starts at a line that
    /// begins with `@start` and ends at a line that begins with `@end` and
    /// the same kind, both in column 1 and in lower case. So the request
    /// has line breaks of `\n` only, its first line is the source's
    /// `@start` line without its indent, and the block stops before any
    /// other line that could look like a start or an end, even with
    /// leading spaces, control characters or capitals. The request then
    /// ends with its own `@end` line. The diagram's own end line goes, as
    /// does anything after it, which PlantUML ignores anyway. A source
    /// without a `@start` line is wrapped in `@startuml` and `@enduml`. Of
    /// a source with several blocks, the first renders, as in the browser
    /// engine.
    package nonisolated static func frame(_ text: String) -> Request {
        let lines = normalizedLineBreaks(text).components(separatedBy: "\n")
        let start = lines.firstIndex { DiagramTheme.startKind(of: $0) != nil }
        let kind = start.flatMap { DiagramTheme.startKind(of: lines[$0]) } ?? "uml"
        var block = ["@start\(kind)"]
        var body = lines[...]
        if let start {
            let rest = lines[start].drop { $0 == " " || $0 == "\t" }.dropFirst(6 + kind.count)
            block[0] += rest
            body = lines[(start + 1)...]
        }
        for line in body {
            if mayDelimit(line) { break }
            block.append(line)
        }
        block.append("@end\(kind)")
        return Request(text: block.joined(separator: "\n") + "\n", startLine: start.map { $0 + 1 } ?? 0)
    }

    /// The text with `\r\n` and lone `\r` line breaks turned into `\n`, so
    /// the engine and PlantUML count the same lines.
    package nonisolated static func normalizedLineBreaks(_ text: String) -> String {
        // Bytes, because a String holds "\r\n" as one Character, which is
        // not "\r".
        guard text.utf8.contains(0x0d) else { return text }
        return text.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
    }

    /// Whether a line could start or end a block, with any leading spaces
    /// or control characters and in any case.
    private nonisolated static func mayDelimit(_ line: String) -> Bool {
        let scalars = line.unicodeScalars.drop {
            $0.value <= 0x20 || $0.properties.isWhitespace || [.control, .format].contains($0.properties.generalCategory)
        }
        let head = String(String.UnicodeScalarView(scalars.prefix(6))).lowercased()
        return head.hasPrefix("@end") || head.hasPrefix("@start")
    }

    /// The SVG of a reply, or the error it reports. With `-pipenostderr`
    /// PlantUML reports a source error as text: `ERROR`, the failing line
    /// counted from the line after `@start`, and the message.
    package nonisolated static func result(of reply: String, request: Request, sourceLine: (Int) -> Int) throws -> String {
        let text = reply.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.hasPrefix("ERROR") {
            var lines = text.components(separatedBy: "\n").dropFirst()
            let number = lines.first.flatMap { Int($0.trimmingCharacters(in: .whitespaces)) }
            if number != nil { lines = lines.dropFirst() }
            let message = lines.map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }.joined(separator: " ")
            let line = number.map { sourceLine(max(request.startLine + $0, 1)) }
            throw RendererError.renderFailed(PlantUMLDiagnostics.summary(error: message, line: line))
        }
        guard let start = text.range(of: "<svg") else {
            throw RendererError.renderFailed(String(localized: "PlantUML could not render this diagram."))
        }
        let svg = String(text[start.lowerBound...])
        // Line N of the request is line N + startLine - 1 of the themed
        // source, also when the engine added the `@startuml` line.
        if let error = PlantUMLDiagnostics.errorImageSummary(svg, sourceLine: { sourceLine(max($0 + request.startLine - 1, 1)) }) {
            throw RendererError.renderFailed(error)
        }
        return svg
    }
}

/// One `plantuml -pipe` process under `sandbox-exec`, in its own process
/// group and with its own temporary folder, which is removed when it ends.
final class PlantUMLNativeProcess: @unchecked Sendable {
    enum Failure: Error {
        case timedOut
        case ended(String)

        var reason: String {
            switch self {
            case .timedOut: return "timeout"
            case .ended(let reason): return reason
            }
        }
    }

    let pid: pid_t
    let folder: URL
    /// Renders sent to this process. Only the engine's actor uses it.
    private(set) var renders = 0
    private let input: Int32
    private let output: Int32
    /// Writes to `input`, and finally its close, one after the other.
    private let writes = DispatchQueue(label: "PlantUMLNativeProcess.writes", qos: .userInitiated)
    private var reaped = false
    /// A line that a diagram cannot print: `<` is escaped in SVG text, and
    /// the random part cannot be guessed for an error message.
    private let delimiter: Data
    private let lock = NSLock()
    private var buffer = Data()
    private var waiter: ((Result<String, Failure>) -> Void)?
    private var request = 0
    private var endReason: String?

    var isRunning: Bool { lock.withLock { endReason == nil } }

    init(programs: PlantUMLNativeEngine.Programs, dark: Bool) throws {
        guard let plantUML = Self.realPath(programs.plantUML.path) else { throw POSIXError(.ENOENT) }
        let dot = programs.dot.flatMap { Self.realPath($0.path) }
        var template = Array((FileManager.default.temporaryDirectory.appendingPathComponent("plantuml-native-XXXXXX").path + "\0").utf8CString)
        guard mkdtemp(&template) != nil, let folderPath = Self.realPath(String(cString: template)) else { throw POSIXError(.EIO) }
        folder = URL(fileURLWithPath: folderPath, isDirectory: true)
        let marker = "<<<DS-END-\(UUID().uuidString)>>>"
        delimiter = Data(marker.utf8)

        var environment = ["PATH": "/usr/bin:/bin", "TMPDIR": folderPath + "/", "HOME": folderPath, "LANG": "en_US.UTF-8",
                           // A second layer: PlantUML itself refuses files and URLs.
                           "PLANTUML_SECURITY_PROFILE": "SANDBOX",
                           // The sandbox cannot read /etc/localtime; without TZ, %date is in GMT.
                           "TZ": TimeZone.current.identifier]
        if let dot { environment["GRAPHVIZ_DOT"] = dot }
        let arguments = ["-f", programs.profile.path, "-D", "BINARY=\(plantUML)", "-D", "DOT=\(dot ?? "/var/empty/no-dot")", "-D", "TMP=\(folderPath)",
                         plantUML, "-Djava.io.tmpdir=\(folderPath)", "-charset", "UTF-8", "-tsvg", "-pipe", "-pipedelimitor", marker, "-pipenostderr"]
            + (dark ? ["-darkmode"] : [])
        let launched: (pid: pid_t, input: Int32, output: Int32)
        do {
            launched = try Self.launch("/usr/bin/sandbox-exec", arguments: arguments, environment: environment,
                                       directory: folderPath, errorFile: folderPath + "/stderr.txt")
        } catch {
            try? FileManager.default.removeItem(at: folder)
            throw error
        }
        pid = launched.pid
        input = launched.input
        output = launched.output
        DispatchQueue.global(qos: .userInitiated).async { [self] in readReplies() }
    }

    /// Sends one framed diagram and waits for its reply, for at most `timeout`.
    @MainActor func reply(to text: String, timeout: Duration) async throws -> String {
        renders += 1
        let data = Data(text.utf8)
        return try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<String, any Error>) in
            let id: Int
            lock.lock()
            if let endReason {
                lock.unlock()
                continuation.resume(throwing: Failure.ended(endReason))
                return
            }
            // Output before a request belongs to no render, so the process
            // is out of step. Only the line break after a delimiter may
            // remain.
            if buffer.contains(where: { !Self.isSpace($0) }) {
                lock.unlock()
                outOfStep()
                continuation.resume(throwing: Failure.ended(Self.outOfStepReason))
                return
            }
            buffer.removeAll()
            request += 1
            id = request
            waiter = { continuation.resume(with: $0.mapError { $0 as any Error }) }
            lock.unlock()
            writes.async { [self] in
                if !Self.write(data, to: input) { end(String(localized: "could not send the diagram")) }
            }
            let seconds = Double(timeout.components.seconds) + Double(timeout.components.attoseconds) / 1e18
            DispatchQueue.global().asyncAfter(deadline: .now() + seconds) { [weak self] in
                guard let self else { return }
                lock.lock()
                guard request == id, let waiter = self.waiter else { lock.unlock(); return }
                self.waiter = nil
                lock.unlock()
                waiter(.failure(.timedOut))
            }
            deliver()
        }
    }

    /// Ends the process: by closing its input, after which PlantUML exits,
    /// or at once with `force`, for a process that does not answer. Either
    /// way the whole process group ends within two seconds, so a `dot` that
    /// PlantUML started does not stay behind.
    func stop(force: Bool) {
        end("stopped")
        if force { killGroup() }
        // After a pending write, so the write cannot reach another file
        // that gets the same descriptor number.
        writes.async { [input] in close(input) }
        DispatchQueue.global().asyncAfter(deadline: .now() + 2) { [weak self] in self?.killGroup() }
    }

    /// Ends the process group, unless the process was already waited for:
    /// its number could then belong to another process.
    private func killGroup() {
        lock.lock()
        defer { lock.unlock() }
        if !reaped { kill(-pid, SIGKILL) }
    }

    private func end(_ reason: String) {
        lock.lock()
        if endReason == nil { endReason = reason }
        let waiter = self.waiter
        self.waiter = nil
        lock.unlock()
        waiter?(.failure(.ended(reason)))
    }

    /// Hands a complete reply to the waiting render. Each request has one
    /// reply. A reply without a waiting render, or a second reply for one
    /// request, means that the process is out of step: it is stopped, and
    /// the render fails rather than get another diagram's result.
    private func deliver() {
        lock.lock()
        guard let range = buffer.range(of: delimiter) else { lock.unlock(); return }
        guard let waiter = self.waiter, buffer[range.upperBound...].range(of: delimiter) == nil else {
            lock.unlock()
            outOfStep()
            return
        }
        let reply = String(decoding: buffer[buffer.startIndex..<range.lowerBound], as: UTF8.self)
        buffer.removeSubrange(buffer.startIndex..<range.upperBound)
        self.waiter = nil
        lock.unlock()
        waiter(.success(reply))
    }

    static let outOfStepReason = String(localized: "its replies were out of step with the diagrams")

    private func outOfStep() {
        end(Self.outOfStepReason)
        killGroup()
    }

    private static func isSpace(_ byte: UInt8) -> Bool {
        byte == 0x20 || byte == 0x0a || byte == 0x0d || byte == 0x09
    }

    /// Reads standard output until the process closes it, then waits for the
    /// process and removes its folder.
    private func readReplies() {
        var chunk = [UInt8](repeating: 0, count: 64 << 10)
        while true {
            let count = read(output, &chunk, chunk.count)
            if count > 0 {
                lock.withLock { buffer.append(chunk, count: count) }
                deliver()
            } else if count < 0 && errno == EINTR {
                continue
            } else {
                break
            }
        }
        close(output)
        var status: Int32 = 0
        // Waits for the exit without reaping, then reaps holding the lock,
        // so killGroup() cannot signal a number that was just released.
        var info = siginfo_t()
        while waitid(P_PID, id_t(pid), &info, WEXITED | WNOWAIT) == -1 && errno == EINTR {}
        lock.lock()
        while waitpid(pid, &status, 0) == -1 && errno == EINTR {}
        reaped = true
        lock.unlock()
        let detail = (try? String(contentsOf: folder.appendingPathComponent("stderr.txt"), encoding: .utf8))?
            .trimmingCharacters(in: .whitespacesAndNewlines).split(separator: "\n").last.map(String.init) ?? ""
        let exit = (status & 0x7f) == 0 ? String(localized: "exit status \((status >> 8) & 0xff)") : String(localized: "signal \(status & 0x7f)")
        end(detail.isEmpty ? String(localized: "the process ended (\(exit))") : String(localized: "the process ended (\(exit)): \(String(detail.prefix(200)))"))
        try? FileManager.default.removeItem(at: folder)
    }

    // MARK: Launch

    private static func realPath(_ path: String) -> String? {
        guard let resolved = realpath(path, nil) else { return nil }
        defer { free(resolved) }
        return String(cString: resolved)
    }

    /// Starts the program in its own process group, with only standard
    /// input, output and error open, and the default signal handling.
    private static func launch(_ executable: String, arguments: [String], environment: [String: String], directory: String, errorFile: String) throws -> (pid_t, Int32, Int32) {
        var stdinPipe: [Int32] = [0, 0], stdoutPipe: [Int32] = [0, 0]
        guard pipe(&stdinPipe) == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        guard pipe(&stdoutPipe) == 0 else {
            close(stdinPipe[0]); close(stdinPipe[1])
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
        // A process that ended makes the write fail instead of raising SIGPIPE in the app.
        _ = fcntl(stdinPipe[1], F_SETNOSIGPIPE, 1)
        // The app's ends must not leak into a process started later.
        _ = fcntl(stdinPipe[1], F_SETFD, FD_CLOEXEC)
        _ = fcntl(stdoutPipe[0], F_SETFD, FD_CLOEXEC)

        var actions: posix_spawn_file_actions_t?
        posix_spawn_file_actions_init(&actions)
        defer { posix_spawn_file_actions_destroy(&actions) }
        posix_spawn_file_actions_adddup2(&actions, stdinPipe[0], 0)
        posix_spawn_file_actions_adddup2(&actions, stdoutPipe[1], 1)
        posix_spawn_file_actions_addopen(&actions, 2, errorFile, O_WRONLY | O_CREAT | O_TRUNC, 0o600)
        posix_spawn_file_actions_addchdir_np(&actions, directory)

        var attributes: posix_spawnattr_t?
        posix_spawnattr_init(&attributes)
        defer { posix_spawnattr_destroy(&attributes) }
        posix_spawnattr_setflags(&attributes, Int16(POSIX_SPAWN_SETPGROUP | POSIX_SPAWN_CLOEXEC_DEFAULT | POSIX_SPAWN_SETSIGDEF | POSIX_SPAWN_SETSIGMASK))
        posix_spawnattr_setpgroup(&attributes, 0)
        var allSignals = sigset_t(), noSignals = sigset_t()
        sigfillset(&allSignals)
        sigemptyset(&noSignals)
        posix_spawnattr_setsigdefault(&attributes, &allSignals)
        posix_spawnattr_setsigmask(&attributes, &noSignals)

        let argv = ([executable] + arguments).map { strdup($0) } + [nil]
        let envp = environment.map { strdup("\($0.key)=\($0.value)") } + [nil]
        defer {
            for pointer in argv { free(pointer) }
            for pointer in envp { free(pointer) }
        }
        var pid: pid_t = 0
        let result = posix_spawn(&pid, executable, &actions, &attributes, argv, envp)
        close(stdinPipe[0]); close(stdoutPipe[1])
        guard result == 0 else {
            close(stdinPipe[1]); close(stdoutPipe[0])
            throw POSIXError(POSIXErrorCode(rawValue: result) ?? .EIO)
        }
        return (pid, stdinPipe[1], stdoutPipe[0])
    }

    /// Writes all of the data, or returns false when the process stopped reading.
    private static func write(_ data: Data, to descriptor: Int32) -> Bool {
        data.withUnsafeBytes { buffer in
            guard var pointer = buffer.baseAddress else { return true }
            var remaining = buffer.count
            while remaining > 0 {
                let written = Darwin.write(descriptor, pointer, remaining)
                if written < 0 {
                    if errno == EINTR { continue }
                    return false
                }
                remaining -= written
                pointer += written
            }
            return true
        }
    }
}
