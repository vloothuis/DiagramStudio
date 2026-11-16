import Foundation
import Testing
@testable import DiagramStudio

/// What a fake `claude` command received.
private final class ClaudeCodeCall: @unchecked Sendable {
    private let lock = NSLock()
    private var values: (arguments: [String], input: String, directory: URL, environment: [String: String], instructions: String)?

    func record(_ arguments: [String], _ input: Data, _ directory: URL, _ environment: [String: String]) {
        let file = arguments.firstIndex(of: "--system-prompt-file").map { arguments[$0 + 1] }
        let instructions = file.flatMap { try? String(contentsOfFile: $0, encoding: .utf8) } ?? ""
        lock.withLock { values = (arguments, String(decoding: input, as: UTF8.self), directory, environment, instructions) }
    }

    var arguments: [String] { lock.withLock { values?.arguments ?? [] } }
    var input: String { lock.withLock { values?.input ?? "" } }
    var directory: URL? { lock.withLock { values?.directory } }
    var environment: [String: String] { lock.withLock { values?.environment ?? [:] } }
    var instructions: String { lock.withLock { values?.instructions ?? "" } }
}

struct ClaudeCodeProviderTests {
    private static let command = URL(fileURLWithPath: "/usr/local/bin/claude")

    private func provider(model: String = "", json: Any? = nil, status: Int32 = 0, standardError: String = "", timedOut: Bool = false,
                          call: ClaudeCodeCall = ClaudeCodeCall()) -> ClaudeCodeProvider {
        let output = json.map { try! JSONSerialization.data(withJSONObject: $0) } ?? Data()
        return ClaudeCodeProvider(executable: Self.command, model: model) { _, arguments, input, directory, environment in
            call.record(arguments, input, directory, environment)
            return .init(status: status, standardOutput: output, standardError: Data(standardError.utf8), timedOut: timedOut)
        }
    }

    @Test func runsWithoutToolsAndReadsTheResult() async throws {
        let call = ClaudeCodeCall()
        let provider = provider(model: "sonnet", json: [
            "type": "result", "is_error": false, "stop_reason": "end_turn", "result": "Fixed.",
            "usage": ["input_tokens": 3, "cache_creation_input_tokens": 1_000, "cache_read_input_tokens": 20, "output_tokens": 7],
        ], call: call)
        let request = AssistantRequest(instructions: "Be brief.", messages: [.init(role: .user, text: "Hello"), .init(role: .assistant, text: "Hi"),
                                                                            .init(role: .user, text: "Fix this")],
                                       maxTokens: 900, effort: .medium)
        let reply = try await provider.complete(request)
        #expect(reply == AssistantReply(text: "Fixed.", inputTokens: 1_023, outputTokens: 7))

        let arguments = call.arguments
        #expect(arguments.starts(with: ["--print", "--output-format", "json", "--tools", "", "--strict-mcp-config", "--setting-sources", "",
                                        "--disable-slash-commands", "--no-session-persistence", "--effort", "medium", "--system-prompt-file"]))
        #expect(arguments.suffix(2) == ["--model", "sonnet"])
        #expect(call.instructions == "Be brief.")
        #expect(call.input == "User: Hello\n\nAssistant: Hi\n\nUser: Fix this")
        #expect(call.environment["CLAUDE_CODE_MAX_OUTPUT_TOKENS"] == "900")
        // The command runs in a temporary folder that is gone afterwards.
        let directory = try #require(call.directory)
        #expect(directory.path.hasPrefix(FileManager.default.temporaryDirectory.path))
        #expect(!FileManager.default.fileExists(atPath: directory.path))
    }

    @Test func leavesOutAnEmptyModel() async throws {
        let call = ClaudeCodeCall()
        _ = try await provider(json: ["is_error": false, "result": "OK"], call: call).complete(AssistantRequest(instructions: "", prompt: "Hi"))
        #expect(!call.arguments.contains("--model"))
    }

    @Test func leavesOutClaudeCodeSessionVariables() {
        let environment = ClaudeCodeProvider.environment(maxTokens: 50, base: ["HOME": "/Users/a", "CLAUDECODE": "1", "CLAUDE_CODE_ENTRYPOINT": "cli"])
        #expect(environment == ["HOME": "/Users/a", "CLAUDE_CODE_MAX_OUTPUT_TOKENS": "50"])
    }

    @Test func readsStopsAndErrors() async throws {
        let request = AssistantRequest(instructions: "", prompt: "Hi")
        await #expect(throws: AssistantError.refused) {
            try await provider(json: ["is_error": false, "stop_reason": "refusal", "result": ""]).complete(request)
        }
        await #expect(throws: AssistantError.truncated) {
            try await provider(json: ["is_error": false, "stop_reason": "max_tokens", "result": "Half"]).complete(request)
        }
        await #expect(throws: AssistantError.http(status: 404, message: "There's an issue with the selected model.")) {
            try await provider(json: ["is_error": true, "api_error_status": 404, "result": "There's an issue with the selected model."], status: 1).complete(request)
        }
        await #expect(throws: AssistantError.unavailable("Not logged in")) {
            try await provider(json: ["is_error": true, "result": "Not logged in"], status: 1).complete(request)
        }
        await #expect(throws: AssistantError.unavailable("Claude Code stopped: unknown option")) {
            try await provider(status: 1, standardError: "unknown option\n").complete(request)
        }
        await #expect(throws: AssistantError.unreadable) { try await provider().complete(request) }
        await #expect(throws: AssistantError.network("Claude Code did not answer in time.")) {
            try await provider(status: 15, timedOut: true).complete(request)
        }
        await #expect(throws: AssistantError.unavailable(ClaudeCodeProvider.notFoundMessage)) {
            try await ClaudeCodeProvider(executable: nil, model: "").complete(request)
        }
    }

    @Test func locatesTheCommand() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("ClaudeCodeLocate-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let missing = folder.appendingPathComponent("missing")
        let plain = folder.appendingPathComponent("plain")
        let command = folder.appendingPathComponent("claude")
        try Data().write(to: plain)
        try Data("#!/bin/sh\n".utf8).write(to: command)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: command.path)
        #expect(ClaudeCodeProvider.locate(candidates: [missing, plain, command]) == command)
        #expect(ClaudeCodeProvider.locate(candidates: [missing, plain]) == nil)
    }

    private func script(_ body: String) throws -> (command: URL, folder: URL) {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("ClaudeCodeScript-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let command = folder.appendingPathComponent("claude")
        try Data("#!/bin/sh\n\(body)\n".utf8).write(to: command)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: command.path)
        return (command, folder)
    }

    @Test func runsAProcess() async throws {
        // Echoes its input and an argument, so the test sees both pipes work.
        let (command, folder) = try script(#"input=$(cat); echo warning >&2; printf '{"is_error":false,"result":"%s %s"}' "$input" "$2""#)
        defer { try? FileManager.default.removeItem(at: folder) }
        let output = try await ClaudeCodeProvider.runProcess(command, ["--print", "json"], Data("hello".utf8), folder, [:])
        #expect(output.status == 0)
        #expect(String(decoding: output.standardError, as: UTF8.self) == "warning\n")
        #expect(try ClaudeCodeProvider.reply(from: output).text == "hello json")
    }

    @Test func stopsAProcessWhenCancelled() async throws {
        let (command, folder) = try script("sleep 30")
        defer { try? FileManager.default.removeItem(at: folder) }
        let start = Date()
        let task = Task { try await ClaudeCodeProvider.runProcess(command, [], Data(), folder, [:]) }
        try await Task.sleep(for: .milliseconds(300))
        task.cancel()
        _ = try? await task.value
        #expect(Date().timeIntervalSince(start) < 10)
    }
}

@MainActor
struct ClaudeCodeServiceTests {
    @Test func needsNoKeyAndAsksConsentForAnthropic() async throws {
        let name = "ClaudeCodeServiceTests-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: name))
        defaults.removePersistentDomain(forName: name)
        let service = AssistantService(defaults: defaults, secrets: MemorySecretStore())
        let call = ClaudeCodeCall()
        service.locateClaudeCode = { URL(fileURLWithPath: "/usr/local/bin/claude") }
        service.claudeCodeRunner = { _, arguments, input, directory, environment in
            call.record(arguments, input, directory, environment)
            return .init(status: 0, standardOutput: Data(#"{"is_error":false,"result":"OK"}"#.utf8), standardError: Data())
        }
        service.kind = .claudeCode
        #expect(service.model(for: .claudeCode) == "")
        #expect(!AssistantProviderKind.claudeCode.needsKey)
        #expect(!AssistantProviderKind.claudeCode.hasAddress)

        var questions: [AssistantConsentQuestion] = []
        let reply = try await service.send(AssistantRequest(instructions: "", prompt: "Hi"), for: .connectionTest) { questions.append($0); return true }
        #expect(reply.text == "OK")
        #expect(questions.map(\.host) == ["api.anthropic.com"])
        #expect(service.activity.first?.provider == "Claude Code")

        service.setModel(" opus ", for: .claudeCode)
        _ = try await service.send(AssistantRequest(instructions: "", prompt: "Hi"), for: .connectionTest) { _ in false }
        #expect(call.arguments.suffix(2) == ["--model", "opus"])
        #expect(try await service.models(for: .claudeCode) == ["fable", "opus", "sonnet", "haiku"])
    }
}

/// Talks to the real `claude` command only when `DIAGRAMSTUDIO_CLAUDE_CODE`
/// is set, such as `DIAGRAMSTUDIO_CLAUDE_CODE=haiku swift test --filter ClaudeCodeLiveTests`.
struct ClaudeCodeLiveTests {
    @Test(.enabled(if: ProcessInfo.processInfo.environment["DIAGRAMSTUDIO_CLAUDE_CODE"] != nil))
    func answersWithText() async throws {
        let model = ProcessInfo.processInfo.environment["DIAGRAMSTUDIO_CLAUDE_CODE"] ?? ""
        let provider = ClaudeCodeProvider(executable: try #require(ClaudeCodeProvider.locate()), model: model == "1" ? "" : model)
        let reply = try await provider.complete(AssistantRequest(instructions: "Answer with one word.", prompt: "What colour is the sky on a clear day?"))
        #expect(reply.text.localizedCaseInsensitiveContains("blue"))
        #expect((reply.outputTokens ?? 0) > 0)
    }
}
