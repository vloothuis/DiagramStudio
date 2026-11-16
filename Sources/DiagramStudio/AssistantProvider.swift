import Foundation

/// A request to a language model: instructions, the conversation so far and
/// limits. Features build requests; providers send them. See
/// docs/assistant-design.md.
struct AssistantRequest: Equatable, Sendable {
    struct Message: Equatable, Sendable {
        enum Role: String, Sendable { case user, assistant }
        var role: Role
        var text: String
    }

    /// How hard the model should think. Providers that have no such
    /// setting ignore it.
    enum Effort: String, Sendable { case low, medium, high }

    /// The instructions, which the provider sends as its system prompt.
    var instructions: String
    var messages: [Message]
    /// The most tokens of the answer.
    var maxTokens = 4_000
    var effort = Effort.low

    init(instructions: String, messages: [Message], maxTokens: Int = 4_000, effort: Effort = .low) {
        self.instructions = instructions
        self.messages = messages
        self.maxTokens = maxTokens
        self.effort = effort
    }

    init(instructions: String, prompt: String, maxTokens: Int = 4_000, effort: Effort = .low) {
        self.init(instructions: instructions, messages: [Message(role: .user, text: prompt)], maxTokens: maxTokens, effort: effort)
    }

    /// The number of characters that the request sends, for Activity.
    var characterCount: Int { instructions.count + messages.reduce(0) { $0 + $1.text.count } }
}

/// The answer of a language model.
struct AssistantReply: Equatable, Sendable {
    var text: String
    /// The tokens of the request and the answer, when the provider reports them.
    var inputTokens: Int?
    var outputTokens: Int?
}

/// Why a request failed. The messages are for people, in Settings and alerts.
enum AssistantError: Error, Equatable, LocalizedError {
    case notConfigured
    case missingKey
    case missingModel
    case invalidAddress(String)
    case unavailable(String)
    case consentDeclined
    case http(status: Int, message: String?)
    case network(String)
    case unreadable
    case refused
    case truncated
    case tooLarge

    var errorDescription: String? {
        switch self {
        case .notConfigured: String(localized: "No assistant provider is chosen in Settings > Assistant.")
        case .missingKey: String(localized: "The provider needs an API key. Enter it in Settings > Assistant.")
        case .missingModel: String(localized: "Choose a model in Settings > Assistant.")
        case .invalidAddress(let reason): reason
        case .unavailable(let reason): reason
        case .consentDeclined: String(localized: "Nothing was sent, because you did not allow sending text to this provider.")
        case .http(let status, let message):
            if let message, !message.isEmpty { String(localized: "The provider answered with an error (\(status)): \(message)") }
            else { String(localized: "The provider answered with an error (\(status)).") }
        case .network(let message): String(localized: "The provider could not be reached: \(message)")
        case .unreadable: String(localized: "The provider’s answer could not be read.")
        case .refused: String(localized: "The model declined to answer this request.")
        case .truncated: String(localized: "The answer was cut off because it reached its length limit.")
        case .tooLarge: String(localized: "The provider’s answer was too large.")
        }
    }
}

/// A language model that the assistant can use.
protocol AssistantProvider: Sendable {
    func complete(_ request: AssistantRequest) async throws -> AssistantReply
    /// The models that the provider offers, for the model menu in Settings.
    func models() async throws -> [String]
}

/// The kinds of provider. The raw values are stored in the settings.
enum AssistantProviderKind: String, CaseIterable, Identifiable, Codable, Sendable {
    case appleOnDevice = "apple"
    case localServer = "local"
    case openAICompatible = "openai"
    case anthropic
    case claudeCode = "claudecode"

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .appleOnDevice: String(localized: "Apple on-device model")
        case .localServer: String(localized: "Local server")
        case .openAICompatible: String(localized: "OpenAI-compatible service")
        case .anthropic: String(localized: "Anthropic")
        case .claudeCode: String(localized: "Claude Code")
        }
    }

    /// Whether text leaves the Mac, so the first request needs consent.
    var sendsTextOffDevice: Bool {
        switch self {
        case .appleOnDevice, .localServer: false
        case .openAICompatible, .anthropic, .claudeCode: true
        }
    }

    var needsKey: Bool {
        switch self {
        case .appleOnDevice, .localServer, .claudeCode: false
        case .openAICompatible, .anthropic: true
        }
    }

    var hasAddress: Bool { self == .localServer || self == .openAICompatible }
}

/// Talks to an HTTP API with JSON: URLSession with an ephemeral
/// configuration, no cookies, no cache, time limits and a size limit on the
/// answer. Tests give it a session with a URLProtocol of their own.
struct AssistantHTTP: Sendable {
    var session: URLSession = Self.makeSession()
    /// The largest answer that the app reads.
    static let limit = 4_000_000

    static func makeSession(protocolClasses: [AnyClass]? = nil) -> URLSession {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpCookieAcceptPolicy = .never
        configuration.httpShouldSetCookies = false
        configuration.httpCookieStorage = nil
        configuration.urlCredentialStorage = nil
        configuration.urlCache = nil
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        // A local model on a busy Mac can take minutes for a long answer.
        configuration.timeoutIntervalForRequest = 120
        configuration.timeoutIntervalForResource = 300
        configuration.waitsForConnectivity = false
        if let protocolClasses { configuration.protocolClasses = protocolClasses + (configuration.protocolClasses ?? []) }
        return URLSession(configuration: configuration)
    }

    /// Sends `body` as JSON, or makes a GET request without it, and returns
    /// the JSON object of a successful answer. `errorMessage` reads the
    /// provider's message from an error answer.
    func json(_ url: URL, headers: [String: String], body: [String: Any]? = nil,
              errorMessage: ([String: Any]) -> String?) async throws -> [String: Any] {
        var request = URLRequest(url: url)
        request.httpMethod = body == nil ? "GET" : "POST" // Not localised: HTTP method
        for (name, value) in headers { request.setValue(value, forHTTPHeaderField: name) }
        if let body {
            request.setValue("application/json", forHTTPHeaderField: "Content-Type") // Not localised: header
            request.httpBody = try JSONSerialization.data(withJSONObject: body)
        }
        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.data(for: request)
        } catch is CancellationError {
            throw CancellationError()
        } catch let error as URLError where error.code == .cancelled {
            throw CancellationError()
        } catch {
            throw AssistantError.network(error.localizedDescription)
        }
        guard data.count <= Self.limit else { throw AssistantError.tooLarge }
        let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(status) else {
            throw AssistantError.http(status: status, message: object.flatMap(errorMessage).map { String($0.prefix(500)) })
        }
        guard let object else { throw AssistantError.unreadable }
        return object
    }
}
