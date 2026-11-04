import Foundation
#if canImport(FoundationModels)
import FoundationModels
#endif

/// A server with the OpenAI chat completions API: a local server such as
/// Ollama or LM Studio, or a cloud service such as OpenAI, Mistral or
/// OpenRouter. `baseURL` ends before `/chat/completions`, such as
/// `http://localhost:11434/v1`.
struct OpenAICompatibleProvider: AssistantProvider {
    var baseURL: URL
    var model: String
    var apiKey: String?
    /// Whether requests carry `reasoning_effort`. Local servers such as
    /// Ollama read it: without it, a thinking model such as Gemma 4 thinks
    /// first and takes ten times as long. Cloud services leave it out,
    /// because models that do not reason refuse it there.
    var sendsReasoningEffort = false
    var http = AssistantHTTP()

    private var headers: [String: String] {
        guard let apiKey, !apiKey.isEmpty else { return [:] }
        return ["Authorization": "Bearer \(apiKey)"] // Not localised: header
    }

    func complete(_ request: AssistantRequest) async throws -> AssistantReply {
        guard !model.isEmpty else { throw AssistantError.missingModel }
        var messages: [[String: Any]] = []
        if !request.instructions.isEmpty { messages.append(["role": "system", "content": request.instructions]) }
        messages += request.messages.map { ["role": $0.role.rawValue, "content": $0.text] }
        var body: [String: Any] = ["model": model, "messages": messages, "max_tokens": request.maxTokens, "stream": false]
        let url = baseURL.appendingPathComponent("chat/completions")
        let object: [String: Any]
        if sendsReasoningEffort {
            body["reasoning_effort"] = Self.reasoningEffort(request.effort)
            do {
                object = try await http.json(url, headers: headers, body: body, errorMessage: Self.errorMessage)
            } catch AssistantError.http(400, let message?) where message.localizedCaseInsensitiveContains("reasoning") {
                // A server that does not know the setting gets the request without it.
                body["reasoning_effort"] = nil
                object = try await http.json(url, headers: headers, body: body, errorMessage: Self.errorMessage)
            }
        } else {
            object = try await http.json(url, headers: headers, body: body, errorMessage: Self.errorMessage)
        }
        guard let choice = (object["choices"] as? [[String: Any]])?.first,
              let text = (choice["message"] as? [String: Any])?["content"] as? String else { throw AssistantError.unreadable }
        if choice["finish_reason"] as? String == "length" { throw AssistantError.truncated }
        if choice["finish_reason"] as? String == "content_filter" { throw AssistantError.refused }
        let usage = object["usage"] as? [String: Any]
        return AssistantReply(text: text, inputTokens: usage?["prompt_tokens"] as? Int, outputTokens: usage?["completion_tokens"] as? Int)
    }

    func models() async throws -> [String] {
        let object = try await http.json(baseURL.appendingPathComponent("models"), headers: headers, errorMessage: Self.errorMessage)
        let ids = (object["data"] as? [[String: Any]] ?? []).compactMap { $0["id"] as? String }
        return Array(Set(ids)).sorted()
    }

    /// Low effort turns thinking off: the assistant's quick requests, such
    /// as a hint or a word, need no reasoning.
    static func reasoningEffort(_ effort: AssistantRequest.Effort) -> String {
        switch effort {
        case .low: "none" // Not localised: API value
        case .medium: "medium" // Not localised: API value
        case .high: "high" // Not localised: API value
        }
    }

    /// OpenAI's `{"error": {"message": …}}`, or a bare `{"error": "…"}` as
    /// Ollama sends it.
    static func errorMessage(_ object: [String: Any]) -> String? {
        if let error = object["error"] as? [String: Any] { return error["message"] as? String }
        return object["error"] as? String
    }
}

/// Anthropic's Messages API with the user's own key.
struct AnthropicProvider: AssistantProvider {
    static let defaultModel = "claude-opus-5-5" // Not localised: model id
    /// The API version. Requests on it send no `temperature`.
    static let apiVersion = "2026-10-21" // Not localised: header value
    /// Models that accept the server-side fallback for declined requests.
    static let fallbackModels: Set<String> = ["claude-opus-5-5", "claude-opus-5", "claude-fable-5-1", "claude-sonnet-5-5"] // Not localised: model ids

    var model: String
    var apiKey: String
    var baseURL = URL(string: "https://api.anthropic.com/v1")! // Not localised: URL
    var http = AssistantHTTP()

    private var headers: [String: String] {
        var headers = ["x-api-key": apiKey, "anthropic-version": Self.apiVersion] // Not localised: headers
        if Self.fallbackModels.contains(model) { headers["anthropic-beta"] = "server-side-fallback-2026-07-01" } // Not localised: header
        return headers
    }

    func complete(_ request: AssistantRequest) async throws -> AssistantReply {
        guard !apiKey.isEmpty else { throw AssistantError.missingKey }
        guard !model.isEmpty else { throw AssistantError.missingModel }
        var body: [String: Any] = [
            "model": model,
            "max_tokens": request.maxTokens,
            "messages": request.messages.map { ["role": $0.role.rawValue, "content": $0.text] },
            "output_config": ["effort": request.effort.rawValue],
        ]
        if !request.instructions.isEmpty { body["system"] = request.instructions }
        if Self.fallbackModels.contains(model) { body["fallbacks"] = "default" }
        let object = try await http.json(baseURL.appendingPathComponent("messages"), headers: headers, body: body, errorMessage: Self.errorMessage)
        switch object["stop_reason"] as? String {
        case "refusal": throw AssistantError.refused
        case "max_tokens": throw AssistantError.truncated
        default: break
        }
        guard let content = object["content"] as? [[String: Any]] else { throw AssistantError.unreadable }
        // Thinking blocks and others carry no answer text.
        let text = content.filter { $0["type"] as? String == "text" }.compactMap { $0["text"] as? String }.joined()
        let usage = object["usage"] as? [String: Any]
        return AssistantReply(text: text, inputTokens: usage?["input_tokens"] as? Int, outputTokens: usage?["output_tokens"] as? Int)
    }

    func models() async throws -> [String] {
        guard !apiKey.isEmpty else { throw AssistantError.missingKey }
        var components = URLComponents(url: baseURL.appendingPathComponent("models"), resolvingAgainstBaseURL: false)!
        components.queryItems = [URLQueryItem(name: "limit", value: "100")]
        let object = try await http.json(components.url!, headers: headers, errorMessage: Self.errorMessage)
        return (object["data"] as? [[String: Any]] ?? []).compactMap { $0["id"] as? String }
    }

    static func errorMessage(_ object: [String: Any]) -> String? {
        (object["error"] as? [String: Any])?["message"] as? String
    }
}

/// Apple's on-device model, through the Foundation Models framework. It
/// needs macOS 26 with Apple Intelligence on.
struct AppleOnDeviceProvider: AssistantProvider {
    /// Whether the model can answer now, or why not.
    enum Availability: Equatable {
        case available
        case unavailable(String)
    }

    static var availability: Availability {
        #if canImport(FoundationModels)
        if #available(macOS 26, *) {
            switch SystemLanguageModel.default.availability {
            case .available: return .available
            case .unavailable(.deviceNotEligible):
                return .unavailable(String(localized: "This Mac cannot run Apple Intelligence."))
            case .unavailable(.appleIntelligenceNotEnabled):
                return .unavailable(String(localized: "Turn on Apple Intelligence in System Settings to use the on-device model."))
            case .unavailable(.modelNotReady):
                return .unavailable(String(localized: "The on-device model is not ready yet. macOS may still be downloading it."))
            case .unavailable:
                return .unavailable(String(localized: "The on-device model is not available."))
            }
        }
        #endif
        return .unavailable(String(localized: "The on-device model needs macOS 26 or later."))
    }

    /// Whether the model supports a language, such as `nl`, or nil when
    /// the model is not available.
    static func supports(language code: String) -> Bool? {
        #if canImport(FoundationModels)
        if #available(macOS 26, *), availability == .available {
            let language = Locale.Language(identifier: code)
            return SystemLanguageModel.default.supportedLanguages.contains { $0.languageCode == language.languageCode }
        }
        #endif
        return nil
    }

    func complete(_ request: AssistantRequest) async throws -> AssistantReply {
        if case .unavailable(let reason) = Self.availability { throw AssistantError.unavailable(reason) }
        #if canImport(FoundationModels)
        if #available(macOS 26, *) {
            let session = LanguageModelSession(instructions: request.instructions)
            let options = GenerationOptions(maximumResponseTokens: request.maxTokens)
            do {
                let response = try await session.respond(to: Self.prompt(for: request.messages), options: options)
                return AssistantReply(text: response.content)
            } catch let error as LanguageModelSession.GenerationError {
                if case .guardrailViolation = error { throw AssistantError.refused }
                if case .refusal = error { throw AssistantError.refused }
                throw AssistantError.unavailable(error.localizedDescription)
            }
        }
        #endif
        throw AssistantError.unavailable(String(localized: "The on-device model needs macOS 26 or later."))
    }

    func models() async throws -> [String] { [] }

    /// One prompt from the conversation. A session of its own for each
    /// request keeps requests apart; earlier turns become part of the text.
    static func prompt(for messages: [AssistantRequest.Message]) -> String {
        guard messages.count > 1 else { return messages.first?.text ?? "" }
        return messages.map { message in
            let speaker = message.role == .user ? "User" : "Assistant" // Not localised: prompt text for the model
            return "\(speaker): \(message.text)"
        }.joined(separator: "\n\n")
    }
}
