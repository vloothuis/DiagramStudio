import Foundation
import Testing
@testable import DiagramStudio

/// A fake model server for URLSession. It records each request with its
/// body and answers from a table by host and path. Each test uses a host
/// of its own, ending in `.assistant.test`.
final class AssistantStub: URLProtocol, @unchecked Sendable {
    struct Answer {
        var status = 200
        var json: Any
    }

    struct Recorded {
        var method: String
        var url: URL
        var headers: [String: String]
        var body: [String: Any]?
    }

    private static let lock = NSLock()
    nonisolated(unsafe) private static var answers: [String: Answer] = [:]
    nonisolated(unsafe) private static var recorded: [String: [Recorded]] = [:]

    static func set(_ url: String, status: Int = 200, json: Any) {
        let url = URL(string: url)!
        lock.withLock { answers[url.host! + url.path] = Answer(status: status, json: json) }
    }

    static func requests(to host: String) -> [Recorded] { lock.withLock { recorded[host] ?? [] } }

    override class func canInit(with request: URLRequest) -> Bool { request.url?.host?.hasSuffix(".assistant.test") == true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let url = request.url, let host = url.host else { return }
        var body: [String: Any]?
        if let stream = request.httpBodyStream {
            stream.open()
            var data = Data()
            var buffer = [UInt8](repeating: 0, count: 4096)
            while stream.hasBytesAvailable {
                let count = stream.read(&buffer, maxLength: buffer.count)
                if count <= 0 { break }
                data.append(buffer, count: count)
            }
            stream.close()
            body = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        }
        let entry = Recorded(method: request.httpMethod ?? "GET", url: url, headers: request.allHTTPHeaderFields ?? [:], body: body)
        let answer = Self.lock.withLock { () -> Answer? in
            Self.recorded[host, default: []].append(entry)
            return Self.answers[host + url.path]
        } ?? Answer(status: 404, json: ["error": "not found"])
        let data = try! JSONSerialization.data(withJSONObject: answer.json)
        let response = HTTPURLResponse(url: url, statusCode: answer.status, httpVersion: "HTTP/1.1", headerFields: ["Content-Type": "application/json"])!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: data)
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}

    static func http() -> AssistantHTTP { AssistantHTTP(session: AssistantHTTP.makeSession(protocolClasses: [AssistantStub.self])) }
    static func host(_ name: String) -> String { "\(name.lowercased())-\(UUID().uuidString.prefix(8).lowercased()).assistant.test" }
}

struct AssistantProviderTests {
    private let request = AssistantRequest(instructions: "Be brief.", messages: [
        .init(role: .user, text: "Hello"), .init(role: .assistant, text: "Hi"), .init(role: .user, text: "Fix this"),
    ], maxTokens: 300)

    @Test func sendsOpenAIChatCompletions() async throws {
        let host = AssistantStub.host("openai")
        AssistantStub.set("https://\(host)/v1/chat/completions", json: [
            "choices": [["message": ["role": "assistant", "content": "Fixed."], "finish_reason": "stop"]],
            "usage": ["prompt_tokens": 12, "completion_tokens": 3],
        ])
        let provider = OpenAICompatibleProvider(baseURL: URL(string: "https://\(host)/v1")!, model: "m1", apiKey: "sk-test", http: AssistantStub.http())
        let reply = try await provider.complete(request)
        #expect(reply == AssistantReply(text: "Fixed.", inputTokens: 12, outputTokens: 3))
        let sent = try #require(AssistantStub.requests(to: host).first)
        #expect(sent.method == "POST")
        #expect(sent.headers["Authorization"] == "Bearer sk-test")
        let body = try #require(sent.body)
        #expect(body["model"] as? String == "m1")
        #expect(body["max_tokens"] as? Int == 300)
        #expect(body["temperature"] == nil)
        let messages = try #require(body["messages"] as? [[String: String]])
        #expect(messages == [["role": "system", "content": "Be brief."], ["role": "user", "content": "Hello"],
                             ["role": "assistant", "content": "Hi"], ["role": "user", "content": "Fix this"]])
    }

    @Test func localServerSendsNoKey() async throws {
        let host = AssistantStub.host("local")
        AssistantStub.set("https://\(host)/v1/chat/completions", json: ["choices": [["message": ["content": "OK"]]]])
        let provider = OpenAICompatibleProvider(baseURL: URL(string: "https://\(host)/v1")!, model: "llama", apiKey: nil, http: AssistantStub.http())
        #expect(try await provider.complete(request).text == "OK")
        #expect(AssistantStub.requests(to: host).first?.headers["Authorization"] == nil)
        #expect(AssistantStub.requests(to: host).first?.body?["reasoning_effort"] == nil)
    }

    @Test func turnsThinkingOffOnALocalServer() async throws {
        let host = AssistantStub.host("local-effort")
        AssistantStub.set("https://\(host)/v1/chat/completions", json: ["choices": [["message": ["content": "OK"]]]])
        let provider = OpenAICompatibleProvider(baseURL: URL(string: "https://\(host)/v1")!, model: "gemma4:12b", apiKey: nil,
                                                sendsReasoningEffort: true, http: AssistantStub.http())
        _ = try await provider.complete(request)
        var high = request
        high.effort = .high
        _ = try await provider.complete(high)
        #expect(AssistantStub.requests(to: host).map { $0.body?["reasoning_effort"] as? String } == ["none", "high"])

        // A server that refuses the setting gets the request again without it.
        AssistantStub.set("https://\(host)/v1/chat/completions", status: 400, json: ["error": ["message": "unknown field reasoning_effort"]])
        await #expect(throws: AssistantError.self) { try await provider.complete(request) }
        let last = AssistantStub.requests(to: host).suffix(2).map { $0.body?["reasoning_effort"] as? String }
        #expect(last == ["none", nil])
    }

    @Test func readsOpenAIErrorsAndLimits() async throws {
        let host = AssistantStub.host("openai-errors")
        let provider = OpenAICompatibleProvider(baseURL: URL(string: "https://\(host)/v1")!, model: "m1", apiKey: "k", http: AssistantStub.http())
        AssistantStub.set("https://\(host)/v1/chat/completions", status: 401, json: ["error": ["message": "Incorrect API key"]])
        await #expect(throws: AssistantError.http(status: 401, message: "Incorrect API key")) { try await provider.complete(request) }
        // Ollama sends the error as a string.
        AssistantStub.set("https://\(host)/v1/chat/completions", status: 404, json: ["error": "model 'm1' not found"])
        await #expect(throws: AssistantError.http(status: 404, message: "model 'm1' not found")) { try await provider.complete(request) }
        AssistantStub.set("https://\(host)/v1/chat/completions", json: ["choices": [["message": ["content": "Half"], "finish_reason": "length"]]])
        await #expect(throws: AssistantError.truncated) { try await provider.complete(request) }
        AssistantStub.set("https://\(host)/v1/chat/completions", json: ["nothing": true])
        await #expect(throws: AssistantError.unreadable) { try await provider.complete(request) }
        let noModel = OpenAICompatibleProvider(baseURL: URL(string: "https://\(host)/v1")!, model: "", apiKey: "k", http: AssistantStub.http())
        await #expect(throws: AssistantError.missingModel) { try await noModel.complete(request) }
    }

    @Test func listsOpenAIModels() async throws {
        let host = AssistantStub.host("openai-models")
        AssistantStub.set("https://\(host)/v1/models", json: ["data": [["id": "b"], ["id": "a"], ["id": "b"]]])
        let provider = OpenAICompatibleProvider(baseURL: URL(string: "https://\(host)/v1")!, model: "", apiKey: nil, http: AssistantStub.http())
        #expect(try await provider.models() == ["a", "b"])
        #expect(AssistantStub.requests(to: host).first?.method == "GET")
    }

    @Test func sendsAnthropicMessages() async throws {
        let host = AssistantStub.host("anthropic")
        AssistantStub.set("https://\(host)/v1/messages", json: [
            "content": [["type": "thinking", "thinking": ""], ["type": "text", "text": "Fixed"], ["type": "text", "text": " diagram."]],
            "stop_reason": "end_turn",
            "usage": ["input_tokens": 20, "output_tokens": 5],
        ])
        let provider = AnthropicProvider(model: "claude-opus-5-5", apiKey: "sk-ant-test", baseURL: URL(string: "https://\(host)/v1")!, http: AssistantStub.http())
        let reply = try await provider.complete(request)
        #expect(reply == AssistantReply(text: "Fixed diagram.", inputTokens: 20, outputTokens: 5))
        let sent = try #require(AssistantStub.requests(to: host).first)
        #expect(sent.headers["x-api-key"] == "sk-ant-test")
        #expect(sent.headers["anthropic-version"] == "2026-10-21")
        #expect(sent.headers["anthropic-beta"] == "server-side-fallback-2026-07-01")
        let body = try #require(sent.body)
        #expect(body["system"] as? String == "Be brief.")
        #expect(body["fallbacks"] as? String == "default")
        #expect(body["temperature"] == nil)
        #expect((body["output_config"] as? [String: String])?["effort"] == "low")
        #expect((body["messages"] as? [[String: String]])?.map { $0["role"] } == ["user", "assistant", "user"])
    }

    @Test func anthropicFallbackOnlyForModelsThatTakeIt() async throws {
        let host = AssistantStub.host("anthropic-haiku")
        AssistantStub.set("https://\(host)/v1/messages", json: ["content": [["type": "text", "text": "OK"]], "stop_reason": "end_turn"])
        let provider = AnthropicProvider(model: "claude-haiku-5-5", apiKey: "k", baseURL: URL(string: "https://\(host)/v1")!, http: AssistantStub.http())
        _ = try await provider.complete(request)
        let sent = try #require(AssistantStub.requests(to: host).first)
        #expect(sent.headers["anthropic-beta"] == nil)
        #expect(sent.body?["fallbacks"] == nil)
    }

    @Test func readsAnthropicStopsAndErrors() async throws {
        let host = AssistantStub.host("anthropic-errors")
        let provider = AnthropicProvider(model: "claude-opus-5-5", apiKey: "k", baseURL: URL(string: "https://\(host)/v1")!, http: AssistantStub.http())
        AssistantStub.set("https://\(host)/v1/messages", json: ["content": [], "stop_reason": "refusal"])
        await #expect(throws: AssistantError.refused) { try await provider.complete(request) }
        AssistantStub.set("https://\(host)/v1/messages", json: ["content": [["type": "text", "text": "Half"]], "stop_reason": "max_tokens"])
        await #expect(throws: AssistantError.truncated) { try await provider.complete(request) }
        AssistantStub.set("https://\(host)/v1/messages", status: 429, json: ["type": "error", "error": ["type": "rate_limit_error", "message": "Slow down"]])
        await #expect(throws: AssistantError.http(status: 429, message: "Slow down")) { try await provider.complete(request) }
        let noKey = AnthropicProvider(model: "claude-opus-5-5", apiKey: "", baseURL: URL(string: "https://\(host)/v1")!, http: AssistantStub.http())
        await #expect(throws: AssistantError.missingKey) { try await noKey.complete(request) }
    }

    @Test func listsAnthropicModels() async throws {
        let host = AssistantStub.host("anthropic-models")
        AssistantStub.set("https://\(host)/v1/models", json: ["data": [["id": "claude-opus-5-5"], ["id": "claude-haiku-5-5"]]])
        let provider = AnthropicProvider(model: "", apiKey: "k", baseURL: URL(string: "https://\(host)/v1")!, http: AssistantStub.http())
        #expect(try await provider.models() == ["claude-opus-5-5", "claude-haiku-5-5"])
        #expect(AssistantStub.requests(to: host).first?.url.query == "limit=100")
    }

    @Test func joinsTurnsForTheOnDeviceModel() {
        #expect(AppleOnDeviceProvider.prompt(for: [.init(role: .user, text: "Only")]) == "Only")
        #expect(AppleOnDeviceProvider.prompt(for: request.messages) == "User: Hello\n\nAssistant: Hi\n\nUser: Fix this")
    }
}

@MainActor
struct AssistantServiceTests {
    private func service(http: AssistantHTTP = AssistantStub.http()) throws -> AssistantService {
        let name = "AssistantServiceTests-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: name))
        defaults.removePersistentDomain(forName: name)
        return AssistantService(defaults: defaults, secrets: MemorySecretStore(), http: http)
    }

    private let request = AssistantRequest(instructions: "Be brief.", prompt: "Hello")

    @Test func isOffAtFirst() async throws {
        let service = try service()
        #expect(service.kind == nil)
        await #expect(throws: AssistantError.notConfigured) { try await service.send(request, for: .connectionTest) { _ in true } }
        #expect(service.activity.isEmpty)
        #expect(service.address(for: .localServer) == "http://localhost:11434/v1")
        #expect(service.model(for: .anthropic) == "claude-opus-5-5")
    }

    @Test func checksAddresses() throws {
        for good in ["http://localhost:11434/v1", "http://127.0.0.1:1234/v1", "http://[::1]:8080/v1", "https://LOCALHOST/v1"] {
            #expect(throws: Never.self, "\(good)") { _ = try AssistantService.check(address: good, for: .localServer) }
        }
        // A local server must be on this Mac.
        for bad in ["http://192.168.1.5:11434/v1", "http://example.com/v1", "ftp://localhost/v1", "localhost:11434", "http://user:pw@localhost/v1", ""] {
            #expect(throws: AssistantError.self, "\(bad)") { _ = try AssistantService.check(address: bad, for: .localServer) }
        }
        #expect(throws: Never.self) { _ = try AssistantService.check(address: "https://api.mistral.ai/v1", for: .openAICompatible) }
        for bad in ["http://api.openai.com/v1", "https://key@api.openai.com/v1", "https://api.openai.com/v1?key=1"] {
            #expect(throws: AssistantError.self, "\(bad)") { _ = try AssistantService.check(address: bad, for: .openAICompatible) }
        }
    }

    @Test func keepsKeysInTheStore() throws {
        let service = try service()
        #expect(!service.hasKey(for: .anthropic))
        try service.setKey("  sk-ant  ", for: .anthropic)
        #expect(service.secrets.key(for: "anthropic") == "sk-ant")
        #expect(service.defaults.dictionaryRepresentation().values.contains { ($0 as? String)?.contains("sk-ant") == true } == false)
        try service.setKey("", for: .anthropic)
        #expect(!service.hasKey(for: .anthropic))
    }

    @Test func asksConsentOnceForACloudProvider() async throws {
        let host = AssistantStub.host("consent")
        AssistantStub.set("https://\(host)/v1/chat/completions", json: ["choices": [["message": ["content": "OK"]]]])
        let service = try service()
        service.kind = .openAICompatible
        service.setAddress("https://\(host)/v1", for: .openAICompatible)
        service.setModel("m", for: .openAICompatible)
        try service.setKey("k", for: .openAICompatible)

        // Declined: nothing goes out.
        var questions: [AssistantConsentQuestion] = []
        await #expect(throws: AssistantError.consentDeclined) {
            try await service.send(request, for: .connectionTest) { questions.append($0); return false }
        }
        #expect(questions.map(\.host) == [host])
        #expect(AssistantStub.requests(to: host).isEmpty)
        #expect(service.activity.isEmpty)

        // Allowed once, then not asked again.
        #expect(try await service.send(request, for: .connectionTest) { questions.append($0); return true }.text == "OK")
        #expect(try await service.send(request, for: .connectionTest) { questions.append($0); return true }.text == "OK")
        #expect(questions.count == 2)
        #expect(AssistantStub.requests(to: host).count == 2)
        #expect(service.hasConsent(for: .openAICompatible))

        // Another host asks again.
        service.setAddress("https://other-\(host)/v1", for: .openAICompatible)
        #expect(!service.hasConsent(for: .openAICompatible))
        service.setAddress("https://\(host)/v1", for: .openAICompatible)
        #expect(service.hasConsent(for: .openAICompatible))
        service.withdrawConsent(for: .openAICompatible)
        #expect(!service.hasConsent(for: .openAICompatible))
    }

    @Test func localProvidersNeedNoConsent() throws {
        let service = try service()
        #expect(service.hasConsent(for: .localServer))
        #expect(service.hasConsent(for: .appleOnDevice))
        #expect(!service.hasConsent(for: .anthropic))
        #expect(service.host(for: .anthropic) == "api.anthropic.com")
        #expect(service.host(for: .localServer) == nil)
    }

    @Test func recordsActivityWithoutText() async throws {
        let host = AssistantStub.host("activity")
        let service = try service()
        service.anthropicBaseURL = URL(string: "https://\(host)/v1")!
        service.kind = .anthropic
        await #expect(throws: AssistantError.missingKey) { try await service.send(request, for: .connectionTest) { _ in true } }
        try service.setKey("k", for: .anthropic)
        service.grantConsent(for: .anthropic)
        #expect(service.consentDate(for: .anthropic) != nil)

        AssistantStub.set("https://\(host)/v1/messages", json: ["content": [["type": "text", "text": "OK"]], "stop_reason": "end_turn",
                                                              "usage": ["input_tokens": 7, "output_tokens": 1]])
        _ = try await service.send(request, for: .connectionTest) { _ in Issue.record("asked again"); return false }
        let entry = try #require(service.activity.first)
        #expect(entry.characters == request.characterCount)
        #expect(entry.provider == "Anthropic")
        #expect(entry.inputTokens == 7 && entry.outputTokens == 1)
        #expect(entry.outcome == .succeeded)

        AssistantStub.set("https://\(host)/v1/messages", status: 500, json: ["error": ["message": "Overloaded"]])
        await #expect(throws: AssistantError.self) { try await service.send(request, for: .connectionTest) { _ in true } }
        #expect(service.activity.count == 2)
        #expect(service.activity.first?.outcome == .failed(AssistantError.http(status: 500, message: "Overloaded").localizedDescription))
        service.clearActivity()
        #expect(service.activity.isEmpty)
    }

    @Test func consentPromptAnswersOnce() async {
        let prompt = AssistantConsentPrompt()
        let question = AssistantConsentQuestion(id: "a", provider: "Anthropic", host: "api.anthropic.com")
        async let answer = prompt.ask(question)
        while prompt.question == nil { await Task.yield() }
        #expect(prompt.question == question)
        prompt.answer(true)
        #expect(await answer)
        #expect(prompt.question == nil)
        // An answer without a question does nothing.
        prompt.answer(false)
    }
}

/// Talks to a real local server, only when `DIAGRAMSTUDIO_OLLAMA_MODEL`
/// names a model, such as `gemma4:12b`. `swift test` skips it otherwise.
struct AssistantOllamaTests {
    static let model = ProcessInfo.processInfo.environment["DIAGRAMSTUDIO_OLLAMA_MODEL"]

    @Test(.enabled(if: model != nil)) func answersInDutch() async throws {
        let provider = OpenAICompatibleProvider(baseURL: URL(string: "http://localhost:11434/v1")!, model: Self.model ?? "",
                                                apiKey: nil, sendsReasoningEffort: true)
        #expect(try await provider.models().contains(Self.model ?? ""))
        let started = Date()
        let reply = try await provider.complete(AssistantRequest(
            instructions: "Answer with the rewritten sentence only.",
            prompt: "Herschrijf in eenvoudig Nederlands (B1): 'Indien u wenst gebruik te maken van deze faciliteit, dient u zich voorafgaand te registreren.'"))
        let seconds = Date().timeIntervalSince(started)
        print("Ollama \(Self.model ?? ""): \(reply.text) (\(reply.outputTokens ?? 0) tokens, \(String(format: "%.1f", seconds)) s)") // Not localised: test output
        #expect(!reply.text.isEmpty)
        #expect(reply.text.localizedCaseInsensitiveContains("indien") == false)
    }
}
