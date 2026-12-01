import Foundation
import Security

/// Where the assistant keeps API keys. The app uses the Keychain; tests use
/// a store in memory.
protocol AssistantSecretStore: Sendable {
    func key(for account: String) -> String?
    /// Stores a key, or removes it when `key` is nil or empty.
    func setKey(_ key: String?, for account: String) throws
}

/// API keys in the login Keychain, as generic passwords of the service
/// `<bundle id>.assistant`, so the debug build has keys of its own.
struct KeychainSecretStore: AssistantSecretStore {
    var service = (Bundle.main.bundleIdentifier ?? "com.adaptiveconstant.diagramstudio") + ".assistant" // Not localised: Keychain service

    private func query(_ account: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: service,
         kSecAttrAccount as String: account]
    }

    func key(for account: String) -> String? {
        var query = query(account)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: AnyObject?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess, let data = result as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    func setKey(_ key: String?, for account: String) throws {
        let status: OSStatus
        if let key, !key.isEmpty {
            let data = Data(key.utf8)
            let update = SecItemUpdate(query(account) as CFDictionary, [kSecValueData as String: data] as CFDictionary)
            if update == errSecItemNotFound {
                var item = query(account)
                item[kSecValueData as String] = data
                item[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlocked
                item[kSecAttrLabel as String] = "Diagram Studio assistant key" // Not localised: Keychain label
                status = SecItemAdd(item as CFDictionary, nil)
            } else {
                status = update
            }
        } else {
            let delete = SecItemDelete(query(account) as CFDictionary)
            status = delete == errSecItemNotFound ? errSecSuccess : delete
        }
        guard status == errSecSuccess else {
            throw AssistantError.unavailable(String(localized: "The key could not be saved in the Keychain (\(Int(status)))."))
        }
    }
}

/// A store in memory, for tests.
final class MemorySecretStore: AssistantSecretStore, @unchecked Sendable {
    private let lock = NSLock()
    private var keys: [String: String] = [:]

    func key(for account: String) -> String? { lock.withLock { keys[account] } }

    func setKey(_ key: String?, for account: String) throws {
        lock.withLock { keys[account] = (key?.isEmpty ?? true) ? nil : key }
    }
}

/// What a request is for. Activity names it, and later each feature can
/// use a provider of its own.
enum AssistantFeature: String, Sendable, CaseIterable {
    case connectionTest, fixDiagram, findingHint, findingRewrites, suggestWords, sentenceHelp, diagramFromDescription, planPoints, planCoverage, checker, ghostText, review, reviewAgain, reviewTry, reviewFix, diagramActions

    var title: String {
        switch self {
        case .connectionTest: String(localized: "Test")
        case .fixDiagram: String(localized: "Suggest Fix")
        case .findingHint: String(localized: "Finding Hint")
        case .findingRewrites: String(localized: "Finding Rewrites")
        case .suggestWords: String(localized: "Suggest Words")
        case .sentenceHelp: String(localized: "Help with Sentence")
        case .diagramFromDescription: String(localized: "Diagram from Description")
        case .planPoints: String(localized: "Plan Points")
        case .planCoverage: String(localized: "Check Coverage")
        case .checker: String(localized: "Assistant Checker")
        case .ghostText: String(localized: "Ghost Text")
        case .review: String(localized: "Review")
        case .reviewAgain: String(localized: "Review Again")
        case .reviewTry: String(localized: "Try Reviewer")
        case .reviewFix: String(localized: "Suggest Fix for Comment")
        case .diagramActions: String(localized: "Diagram Actions")
        }
    }
}

/// Ghost text: a hint at the cursor of the Markdown editor that leaves the
/// document unchanged. See WebEditor/src/assistant.js.
struct GhostTextSettings: Equatable {
    enum Mode: String, CaseIterable, Identifiable {
        /// No ghost text.
        case off
        /// The hint shows; the writer types their own words.
        case hint
        /// Tab accepts the hint.
        case tab

        var id: String { rawValue }

        var title: String {
            switch self {
            case .off: String(localized: "Off")
            case .hint: String(localized: "Hint Only")
            case .tab: String(localized: "Accept with Tab")
            }
        }
    }

    var mode = Mode.hint
    /// Whether a pause in typing at the end of a paragraph asks for it.
    var pauses = false
}

/// A question to the user before the first request to a provider that
/// sends text off the Mac.
struct AssistantConsentQuestion: Equatable, Identifiable {
    var id: String
    var provider: String
    /// The host that receives the text, such as `api.anthropic.com`.
    var host: String
}

/// One request in Activity. The text itself is not kept.
struct AssistantActivity: Identifiable, Equatable {
    enum Outcome: Equatable {
        case running
        case succeeded
        case failed(String)
    }

    let id = UUID()
    var date: Date
    var provider: String
    var feature: AssistantFeature
    var characters: Int
    var inputTokens: Int?
    var outputTokens: Int?
    var outcome: Outcome
}

/// The settings of the assistant, the requests that it sends, consent and
/// Activity. See docs/assistant-design.md.
@MainActor
final class AssistantService: ObservableObject {
    static let shared = AssistantService()

    enum Keys {
        static let provider = "assistantProvider"
        static let localURL = "assistantLocalURL"
        static let localModel = "assistantLocalModel"
        static let openAIURL = "assistantOpenAIURL"
        static let openAIModel = "assistantOpenAIModel"
        static let anthropicModel = "assistantAnthropicModel"
        static let claudeCodeModel = "assistantClaudeCodeModel"
        static let consent = "assistantConsent"
        static let ghostText = "assistantGhostText"
        static let ghostTextPauses = "assistantGhostTextPauses"
        static let checkOnSave = "assistantCheckOnSave"
        static let reviewProvider = "assistantReviewProvider"
    }

    nonisolated static let defaultLocalURL = "http://localhost:11434/v1" // Not localised: URL
    nonisolated static let defaultOpenAIURL = "https://api.openai.com/v1" // Not localised: URL
    /// The most entries that Activity keeps.
    static let activityLimit = 50

    let defaults: UserDefaults
    let secrets: AssistantSecretStore
    let http: AssistantHTTP
    /// Anthropic's API. Tests point it at a fake server.
    var anthropicBaseURL = URL(string: "https://api.anthropic.com/v1")! // Not localised: URL
    /// Finds the `claude` command of Claude Code. Tests give it a fake.
    var locateClaudeCode: () -> URL? = { ClaudeCodeProvider.locate() }
    /// Runs the `claude` command. Tests give it a fake.
    var claudeCodeRunner: ClaudeCodeProvider.Runner = { try await ClaudeCodeProvider.runProcess($0, $1, $2, $3, $4) }
    @Published private(set) var activity: [AssistantActivity] = []
    /// Changes when consent changes, so Settings can show it.
    @Published private(set) var consentRevision = 0

    init(defaults: UserDefaults = .standard, secrets: AssistantSecretStore = KeychainSecretStore(), http: AssistantHTTP = AssistantHTTP()) {
        self.defaults = defaults
        self.secrets = secrets
        self.http = http
        ghostText = GhostTextSettings(mode: defaults.string(forKey: Keys.ghostText).flatMap(GhostTextSettings.Mode.init(rawValue:)) ?? .hint,
                                      pauses: defaults.bool(forKey: Keys.ghostTextPauses))
        customDiagramActions = CustomDiagramAction.load(defaults)
    }

    /// The diagram actions that the user wrote, as Settings edits them.
    @Published var customDiagramActions: [CustomDiagramAction] = [] {
        didSet { CustomDiagramAction.save(customDiagramActions, to: defaults) }
    }

    /// The custom actions that the Assistant menu offers.
    var diagramActions: [DiagramAction] { CustomDiagramAction.valid(customDiagramActions).map(DiagramAction.init) }

    // MARK: Settings

    /// The chosen provider, or nil when the assistant is off, as it is at first.
    var kind: AssistantProviderKind? {
        get { defaults.string(forKey: Keys.provider).flatMap(AssistantProviderKind.init(rawValue:)) }
        set {
            objectWillChange.send()
            defaults.set(newValue?.rawValue ?? "", forKey: Keys.provider)
        }
    }

    func address(for kind: AssistantProviderKind) -> String {
        switch kind {
        case .localServer: defaults.string(forKey: Keys.localURL) ?? Self.defaultLocalURL
        case .openAICompatible: defaults.string(forKey: Keys.openAIURL) ?? Self.defaultOpenAIURL
        case .appleOnDevice, .anthropic, .claudeCode: ""
        }
    }

    func setAddress(_ address: String, for kind: AssistantProviderKind) {
        objectWillChange.send()
        switch kind {
        case .localServer: defaults.set(address, forKey: Keys.localURL)
        case .openAICompatible: defaults.set(address, forKey: Keys.openAIURL)
        case .appleOnDevice, .anthropic, .claudeCode: break
        }
    }

    func model(for kind: AssistantProviderKind) -> String {
        switch kind {
        case .localServer: defaults.string(forKey: Keys.localModel) ?? ""
        case .openAICompatible: defaults.string(forKey: Keys.openAIModel) ?? ""
        case .anthropic: defaults.string(forKey: Keys.anthropicModel) ?? AnthropicProvider.defaultModel
        case .claudeCode: defaults.string(forKey: Keys.claudeCodeModel) ?? ""
        case .appleOnDevice: ""
        }
    }

    func setModel(_ model: String, for kind: AssistantProviderKind) {
        objectWillChange.send()
        let model = model.trimmingCharacters(in: .whitespacesAndNewlines)
        switch kind {
        case .localServer: defaults.set(model, forKey: Keys.localModel)
        case .openAICompatible: defaults.set(model, forKey: Keys.openAIModel)
        case .anthropic: defaults.set(model, forKey: Keys.anthropicModel)
        case .claudeCode: defaults.set(model, forKey: Keys.claudeCodeModel)
        case .appleOnDevice: break
        }
    }

    /// Ghost text in the Markdown editor; see `GhostTextSettings`. The
    /// editors follow its changes.
    @Published var ghostText = GhostTextSettings() {
        didSet {
            defaults.set(ghostText.mode.rawValue, forKey: Keys.ghostText)
            defaults.set(ghostText.pauses, forKey: Keys.ghostTextPauses)
        }
    }

    /// The provider for reviews, or nil for the same as the assistant's.
    /// A strong cloud model can then review while a local one does ghost text.
    var reviewKind: AssistantProviderKind? {
        get { defaults.string(forKey: Keys.reviewProvider).flatMap(AssistantProviderKind.init(rawValue:)) }
        set {
            objectWillChange.send()
            defaults.set(newValue?.rawValue ?? "", forKey: Keys.reviewProvider)
        }
    }

    /// The provider that reviews go to, or nil when the assistant is off.
    var effectiveReviewKind: AssistantProviderKind? { reviewKind ?? kind }

    /// Whether saving a Markdown document runs the Assistant checker.
    var checksOnSave: Bool {
        get { defaults.bool(forKey: Keys.checkOnSave) }
        set {
            objectWillChange.send()
            defaults.set(newValue, forKey: Keys.checkOnSave)
        }
    }

    func hasKey(for kind: AssistantProviderKind) -> Bool { secrets.key(for: kind.rawValue) != nil }

    func setKey(_ key: String?, for kind: AssistantProviderKind) throws {
        objectWillChange.send()
        try secrets.setKey(key?.trimmingCharacters(in: .whitespacesAndNewlines), for: kind.rawValue)
    }

    /// The checked address of a provider that has one.
    func checkedAddress(for kind: AssistantProviderKind) throws -> URL {
        try Self.check(address: address(for: kind), for: kind)
    }

    /// A local server must be on this Mac, so text does not leave it
    /// without consent. A cloud service must use https. Neither may carry
    /// a user name or password in the address.
    nonisolated static func check(address: String, for kind: AssistantProviderKind) throws -> URL {
        let text = address.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: text), let scheme = url.scheme?.lowercased(), let host = url.host?.lowercased(), !host.isEmpty,
              url.user == nil, url.password == nil, url.query == nil, url.fragment == nil else {
            throw AssistantError.invalidAddress(String(localized: "Enter an address such as \(kind == .localServer ? defaultLocalURL : defaultOpenAIURL)."))
        }
        switch kind {
        case .localServer:
            guard ["http", "https"].contains(scheme) else { throw AssistantError.invalidAddress(String(localized: "The address must start with http:// or https://.")) }
            guard ["localhost", "127.0.0.1", "::1", "[::1]"].contains(host) else {
                throw AssistantError.invalidAddress(String(localized: "A local server must be on this Mac: use localhost or 127.0.0.1. For a server elsewhere, choose OpenAI-compatible service."))
            }
        case .openAICompatible:
            guard scheme == "https" else { throw AssistantError.invalidAddress(String(localized: "The address of a service must start with https://.")) }
        case .appleOnDevice, .anthropic, .claudeCode:
            break
        }
        return url
    }

    /// The provider for a kind, from the settings.
    func provider(for kind: AssistantProviderKind) throws -> AssistantProvider {
        switch kind {
        case .appleOnDevice:
            return AppleOnDeviceProvider()
        case .localServer:
            return OpenAICompatibleProvider(baseURL: try checkedAddress(for: kind), model: model(for: kind), apiKey: nil, sendsReasoningEffort: true, http: http)
        case .openAICompatible:
            guard let key = secrets.key(for: kind.rawValue) else { throw AssistantError.missingKey }
            return OpenAICompatibleProvider(baseURL: try checkedAddress(for: kind), model: model(for: kind), apiKey: key, http: http)
        case .anthropic:
            guard let key = secrets.key(for: kind.rawValue) else { throw AssistantError.missingKey }
            return AnthropicProvider(model: model(for: kind), apiKey: key, baseURL: anthropicBaseURL, http: http)
        case .claudeCode:
            return ClaudeCodeProvider(executable: locateClaudeCode(), model: model(for: kind), run: claudeCodeRunner)
        }
    }

    // MARK: Consent

    /// The host that receives text from a provider, or nil when text stays on the Mac.
    func host(for kind: AssistantProviderKind) -> String? {
        switch kind {
        case .appleOnDevice, .localServer: nil
        case .anthropic: anthropicBaseURL.host?.lowercased()
        // Claude Code sends to Anthropic with the user's sign-in.
        case .claudeCode: "api.anthropic.com" // Not localised: host
        case .openAICompatible: (try? checkedAddress(for: kind))?.host?.lowercased()
        }
    }

    /// Consent belongs to a provider and, for an OpenAI-compatible service,
    /// to its host, so a changed address asks again.
    private func consentID(for kind: AssistantProviderKind) -> String? {
        guard kind.sendsTextOffDevice, let host = host(for: kind) else { return nil }
        return "\(kind.rawValue):\(host)"
    }

    private var consents: [String: Date] {
        get { defaults.dictionary(forKey: Keys.consent) as? [String: Date] ?? [:] }
        set {
            defaults.set(newValue, forKey: Keys.consent)
            consentRevision += 1
        }
    }

    /// Whether requests to a provider may go out without asking.
    func hasConsent(for kind: AssistantProviderKind) -> Bool {
        guard kind.sendsTextOffDevice else { return true }
        guard let id = consentID(for: kind) else { return false }
        return consents[id] != nil
    }

    func consentDate(for kind: AssistantProviderKind) -> Date? {
        consentID(for: kind).flatMap { consents[$0] }
    }

    func grantConsent(for kind: AssistantProviderKind, now: Date = Date()) {
        guard let id = consentID(for: kind) else { return }
        consents[id] = now
    }

    func withdrawConsent(for kind: AssistantProviderKind) {
        guard let id = consentID(for: kind) else { return }
        consents[id] = nil
    }

    /// Asks for consent once, before requests that run side by side, so
    /// their questions do not decline each other.
    func ensureConsent(for kind: AssistantProviderKind, consent: (AssistantConsentQuestion) async -> Bool) async throws {
        guard !hasConsent(for: kind) else { return }
        guard let host = host(for: kind) else { throw AssistantError.notConfigured }
        let question = AssistantConsentQuestion(id: consentID(for: kind) ?? kind.rawValue, provider: kind.displayName, host: host)
        guard await consent(question) else { throw AssistantError.consentDeclined }
        grantConsent(for: kind)
    }

    // MARK: Requests

    /// Sends a request to the chosen provider, or to `kind`. A provider that
    /// sends text off the Mac asks `consent` first, unless the user agreed
    /// before. Every request shows in Activity.
    func send(_ request: AssistantRequest, for feature: AssistantFeature, to kind: AssistantProviderKind? = nil,
              consent: (AssistantConsentQuestion) async -> Bool) async throws -> AssistantReply {
        guard let kind = kind ?? self.kind else { throw AssistantError.notConfigured }
        let provider = try provider(for: kind)
        try await ensureConsent(for: kind, consent: consent)
        let entry = AssistantActivity(date: Date(), provider: kind.displayName, feature: feature, characters: request.characterCount, outcome: .running)
        record(entry)
        do {
            let reply = try await provider.complete(request)
            update(entry.id) {
                $0.outcome = .succeeded
                $0.inputTokens = reply.inputTokens
                $0.outputTokens = reply.outputTokens
            }
            return reply
        } catch is CancellationError {
            update(entry.id) { $0.outcome = .failed(String(localized: "Stopped.")) }
            throw CancellationError()
        } catch {
            update(entry.id) { $0.outcome = .failed(error.localizedDescription) }
            throw error
        }
    }

    /// The models of a provider, for the model menu in Settings. A cloud
    /// provider gets only the key; no document text.
    func models(for kind: AssistantProviderKind) async throws -> [String] {
        try await provider(for: kind).models()
    }

    func clearActivity() { activity = [] }

    private func record(_ entry: AssistantActivity) {
        activity.insert(entry, at: 0)
        if activity.count > Self.activityLimit { activity.removeLast(activity.count - Self.activityLimit) }
    }

    private func update(_ id: UUID, _ change: (inout AssistantActivity) -> Void) {
        guard let index = activity.firstIndex(where: { $0.id == id }) else { return }
        change(&activity[index])
    }
}

/// Asks the user for consent with an alert in a view; see
/// `View.assistantConsent(_:)`. A second question while one waits declines
/// the first.
@MainActor
final class AssistantConsentPrompt: ObservableObject {
    @Published var question: AssistantConsentQuestion?
    private var continuation: CheckedContinuation<Bool, Never>?

    func ask(_ question: AssistantConsentQuestion) async -> Bool {
        answer(false)
        return await withCheckedContinuation { continuation in
            self.continuation = continuation
            self.question = question
        }
    }

    func answer(_ allowed: Bool) {
        let continuation = self.continuation
        self.continuation = nil
        question = nil
        continuation?.resume(returning: allowed)
    }
}
