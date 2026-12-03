import Foundation

/// Claude through the `claude` command of Claude Code, with the user's own
/// Claude Code sign-in instead of an API key. This is what the Claude Agent
/// SDK does underneath. Each request runs `claude -p` once, in an empty
/// temporary folder, with no tools, no MCP servers, no settings files, no
/// commands and no saved session, so the model can only answer with text.
struct ClaudeCodeProvider: AssistantProvider {
    /// What the command wrote and how it ended.
    struct Output: Sendable {
        var status: Int32
        var standardOutput: Data
        var standardError: Data
        var timedOut = false
    }

    /// Runs the command with arguments, input, a working folder and an
    /// environment. Tests give it a fake.
    typealias Runner = @Sendable (_ executable: URL, _ arguments: [String], _ input: Data,
                                  _ directory: URL, _ environment: [String: String]) async throws -> Output

    /// Aliases that the command takes for its latest models.
    static let modelAliases = ["fable", "opus", "sonnet", "haiku"] // Not localised: model aliases
    /// The longest that a request may take, in seconds.
    static let timeLimit: TimeInterval = 300

    /// The `claude` command, or nil when it was not found.
    var executable: URL?
    /// A model id or alias, or empty for Claude Code's own default.
    var model: String
    var run: Runner = { try await ClaudeCodeProvider.runProcess($0, $1, $2, $3, $4) }

    func complete(_ request: AssistantRequest) async throws -> AssistantReply {
        guard let executable else { throw AssistantError.unavailable(Self.notFoundMessage) }
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("DiagramStudio-claude-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        // The instructions go in a file, so long ones fit and do not show in `ps`.
        let instructionsFile = directory.appendingPathComponent("instructions.txt")
        try Data(request.instructions.utf8).write(to: instructionsFile)
        let output = try await run(executable, Self.arguments(model: model, effort: request.effort, instructionsFile: instructionsFile),
                                   Data(AppleOnDeviceProvider.prompt(for: request.messages).utf8), directory,
                                   Self.environment(maxTokens: request.maxTokens))
        try Task.checkCancellation()
        return try Self.reply(from: output)
    }

    func models() async throws -> [String] { Self.modelAliases }

    static var notFoundMessage: String {
        String(localized: "Claude Code was not found. Install it, then run “claude” once in Terminal to sign in.")
    }

    static func arguments(model: String, effort: AssistantRequest.Effort, instructionsFile: URL) -> [String] {
        // Not localised: command arguments
        var arguments = [
            "--print", "--output-format", "json",
            "--tools", "", "--strict-mcp-config", "--setting-sources", "",
            "--disable-slash-commands", "--no-session-persistence",
            "--effort", effort.rawValue,
            "--system-prompt-file", instructionsFile.path,
        ]
        let model = model.trimmingCharacters(in: .whitespacesAndNewlines)
        if !model.isEmpty { arguments += ["--model", model] }
        return arguments
    }

    /// The app's environment with the answer limit. Variables that make the
    /// command think it runs inside another Claude Code session are left out.
    static func environment(maxTokens: Int, base: [String: String] = ProcessInfo.processInfo.environment) -> [String: String] {
        var environment = base.filter { $0.key != "CLAUDECODE" && !$0.key.hasPrefix("CLAUDE_CODE_") } // Not localised: variable names
        environment["CLAUDE_CODE_MAX_OUTPUT_TOKENS"] = String(maxTokens) // Not localised: variable name
        return environment
    }

    /// The answer in the command's JSON result.
    static func reply(from output: Output) throws -> AssistantReply {
        if output.timedOut { throw AssistantError.network(String(localized: "Claude Code did not answer in time.")) }
        guard output.standardOutput.count <= AssistantHTTP.limit else { throw AssistantError.tooLarge }
        guard let object = (try? JSONSerialization.jsonObject(with: output.standardOutput)) as? [String: Any] else {
            let message = String(decoding: output.standardError.prefix(2_000), as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
            if output.status != 0 {
                throw AssistantError.unavailable(message.isEmpty
                    ? String(localized: "Claude Code stopped with status \(Int(output.status)).")
                    : String(localized: "Claude Code stopped: \(String(message.prefix(500)))"))
            }
            throw AssistantError.unreadable
        }
        let result = object["result"] as? String
        if object["is_error"] as? Bool == true {
            let message = result.map { String($0.prefix(500)) }
            if let status = object["api_error_status"] as? Int { throw AssistantError.http(status: status, message: message) }
            throw AssistantError.unavailable(message ?? String(localized: "Claude Code reported an error."))
        }
        switch object["stop_reason"] as? String {
        case "refusal": throw AssistantError.refused
        case "max_tokens": throw AssistantError.truncated
        default: break
        }
        guard let result else { throw AssistantError.unreadable }
        let usage = object["usage"] as? [String: Any]
        // Cached input is input too.
        let input = ["input_tokens", "cache_creation_input_tokens", "cache_read_input_tokens"].compactMap { usage?[$0] as? Int }
        return AssistantReply(text: result, inputTokens: input.isEmpty ? nil : input.reduce(0, +), outputTokens: usage?["output_tokens"] as? Int)
    }

    /// Where the installers put the command. An app started from the Finder
    /// does not get the PATH of a shell, so the app looks in these places.
    static func candidates(home: URL = FileManager.default.homeDirectoryForCurrentUser) -> [URL] {
        [home.appendingPathComponent(".local/bin/claude"), // Not localised: paths
         home.appendingPathComponent(".claude/local/claude"),
         URL(fileURLWithPath: "/opt/homebrew/bin/claude"),
         URL(fileURLWithPath: "/usr/local/bin/claude")]
    }

    /// The first command that exists and can run.
    static func locate(candidates: [URL] = candidates()) -> URL? {
        candidates.first { FileManager.default.isExecutableFile(atPath: $0.path) }
    }

    /// Runs the command as a child process. Cancelling the task or the time
    /// limit stops it.
    static func runProcess(_ executable: URL, _ arguments: [String], _ input: Data,
                           _ directory: URL, _ environment: [String: String]) async throws -> Output {
        let process = Process()
        process.executableURL = executable
        process.arguments = arguments
        process.currentDirectoryURL = directory
        process.environment = environment
        let standardInput = Pipe(), standardOutput = Pipe(), standardError = Pipe()
        process.standardInput = standardInput
        process.standardOutput = standardOutput
        process.standardError = standardError
        let box = ProcessBox(process)
        // waitUntilExit on a dispatch thread can wait forever after the
        // command ended, as seen under heavy load, so wait for the handler.
        let exited = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in exited.signal() }
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Output, Error>) in
                do {
                    try process.run()
                } catch {
                    continuation.resume(throwing: AssistantError.unavailable(String(localized: "Claude Code could not start: \(error.localizedDescription)")))
                    return
                }
                if Task.isCancelled { box.stop(timedOut: false) }
                let timer = DispatchWorkItem { box.stop(timedOut: true) }
                DispatchQueue.global().asyncAfter(deadline: .now() + timeLimit, execute: timer)
                DispatchQueue.global().async {
                    try? standardInput.fileHandleForWriting.write(contentsOf: input)
                    try? standardInput.fileHandleForWriting.close()
                }
                DispatchQueue.global().async {
                    // Both pipes are read to the end, so neither fills up and blocks the command.
                    let group = DispatchGroup()
                    var errorData = Data()
                    group.enter()
                    DispatchQueue.global().async {
                        errorData = standardError.fileHandleForReading.readDataToEndOfFile()
                        group.leave()
                    }
                    let outputData = standardOutput.fileHandleForReading.readDataToEndOfFile()
                    group.wait()
                    exited.wait()
                    timer.cancel()
                    continuation.resume(returning: Output(status: process.terminationStatus, standardOutput: outputData,
                                                          standardError: errorData, timedOut: box.timedOut))
                }
            }
        } onCancel: {
            box.stop(timedOut: false)
        }
    }
}

/// A process that another thread may stop.
private final class ProcessBox: @unchecked Sendable {
    private let process: Process
    private let lock = NSLock()
    private var didTimeOut = false

    init(_ process: Process) { self.process = process }

    var timedOut: Bool { lock.withLock { didTimeOut } }

    func stop(timedOut: Bool) {
        lock.withLock { if timedOut { didTimeOut = true } }
        if process.isRunning { process.terminate() }
    }
}
