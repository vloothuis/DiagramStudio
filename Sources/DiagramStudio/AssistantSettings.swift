import SwiftUI

/// Settings > Assistant: the provider, its address, key and model, a test,
/// consent and Activity. The assistant is off until the user picks a
/// provider.
struct AssistantSettings: View {
    @ObservedObject var service = AssistantService.shared
    @StateObject private var consent = AssistantConsentPrompt()

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Picker("Provider:", selection: Binding(get: { service.kind }, set: { service.kind = $0 })) {
                Text("Off").tag(AssistantProviderKind?.none)
                Divider()
                ForEach(AssistantProviderKind.allCases) { Text($0.displayName).tag(AssistantProviderKind?.some($0)) }
            }
            .fixedSize()
            .accessibilityLabel(Text("Assistant provider"))
            Text("The assistant helps with diagrams and writing. It proposes changes and never changes a document without you.")
                .font(.caption).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            if let kind = service.kind {
                Divider()
                AssistantProviderSettings(service: service, consent: consent, kind: kind)
                    .id(kind)
            }
            Divider()
            AssistantWritingSettings(service: service)
            Divider()
            AssistantDiagramActionSettings(service: service)
            Divider()
            AssistantActivityList(service: service)
        }
        .settingsPane()
        .assistantConsent(consent)
    }
}

/// The settings of one provider.
private struct AssistantProviderSettings: View {
    @ObservedObject var service: AssistantService
    @ObservedObject var consent: AssistantConsentPrompt
    let kind: AssistantProviderKind

    @State private var address = ""
    @State private var model = ""
    @State private var key = ""
    @State private var models: [String] = []
    @State private var status: String?
    @State private var working = false

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(summary)
                .font(.caption).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            if kind == .appleOnDevice {
                appleStatus
            }
            if kind == .claudeCode {
                claudeCodeStatus
            }
            if kind.hasAddress {
                LabeledContent("Address:") {
                    TextField("Address", text: $address, prompt: Text(kind == .localServer ? AssistantService.defaultLocalURL : AssistantService.defaultOpenAIURL))
                        .labelsHidden()
                        .onSubmit(saveAddress)
                        .accessibilityLabel(Text("Server address"))
                }
            }
            if kind.needsKey {
                LabeledContent("API key:") {
                    HStack {
                        SecureField("API key", text: $key, prompt: Text(service.hasKey(for: kind) ? String(localized: "Saved in the Keychain") : ""))
                            .labelsHidden()
                            .onSubmit(saveKey)
                            .accessibilityLabel(Text("API key"))
                        Button("Save") { saveKey() }.disabled(key.isEmpty)
                        if service.hasKey(for: kind) {
                            Button("Remove") { removeKey() }
                                .accessibilityLabel(Text("Remove API key"))
                        }
                    }
                }
            }
            if kind != .appleOnDevice {
                LabeledContent("Model:") {
                    HStack {
                        TextField("Model", text: $model, prompt: modelPrompt)
                            .labelsHidden()
                            .onSubmit { service.setModel(model, for: kind) }
                            .accessibilityLabel(Text("Model"))
                        Menu("Models") {
                            if models.isEmpty { Text("Use Load Models first") }
                            ForEach(models, id: \.self) { name in
                                Button(name) {
                                    model = name
                                    service.setModel(name, for: kind)
                                }
                            }
                        }
                        .fixedSize()
                        .disabled(models.isEmpty)
                        Button("Load Models") { Task { await loadModels() } }
                            .disabled(working)
                    }
                }
            }
            HStack {
                Button("Test") { Task { await test() } }
                    .disabled(working || (kind == .appleOnDevice && AppleOnDeviceProvider.availability != .available))
                    .accessibilityHint(Text("Sends a short request without document text."))
                if working { ProgressView().controlSize(.small) }
                if let status {
                    Text(status).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .textSelection(.enabled)
                }
            }
            if kind.sendsTextOffDevice {
                consentRow
            }
        }
        .onAppear {
            address = service.address(for: kind)
            model = service.model(for: kind)
        }
    }

    private var modelPrompt: Text {
        switch kind {
        case .anthropic: Text(verbatim: AnthropicProvider.defaultModel)
        case .claudeCode: Text("Claude Code’s default")
        case .localServer: Text(verbatim: "llama3.2") // Not localised: model id
        default: Text("Model name")
        }
    }

    private var summary: String {
        switch kind {
        case .appleOnDevice:
            String(localized: "Apple’s model runs on this Mac, so text stays here. It is small: good for words and hints, weaker for diagrams.")
        case .localServer:
            String(localized: "A server on this Mac with the OpenAI API, such as Ollama, LM Studio or llama.cpp. Text stays on this Mac.")
        case .openAICompatible:
            String(localized: "A service with the OpenAI API, such as OpenAI, Mistral or OpenRouter, with your own key. Text that a request needs goes to the service.")
        case .anthropic:
            String(localized: "Anthropic’s Claude models with your own key. Text that a request needs goes to Anthropic.")
        case .claudeCode:
            String(localized: "Claude models through Claude Code on this Mac, with your Claude Code sign-in instead of an API key. Requests run without tools, so Claude only answers with text. Text that a request needs goes to Anthropic.")
        }
    }

    @ViewBuilder private var appleStatus: some View {
        switch AppleOnDeviceProvider.availability {
        case .available:
            let dutch = AppleOnDeviceProvider.supports(language: "nl") == true
            Text(dutch ? String(localized: "Available. Supports English and Dutch.") : String(localized: "Available. Dutch is not supported on this Mac."))
                .foregroundStyle(.secondary)
        case .unavailable(let reason):
            Text(reason).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    @ViewBuilder private var claudeCodeStatus: some View {
        if let url = service.locateClaudeCode() {
            Text("Found at \(url.path).").foregroundStyle(.secondary)
                .textSelection(.enabled)
        } else {
            Text(ClaudeCodeProvider.notFoundMessage).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    @ViewBuilder private var consentRow: some View {
        let _ = service.consentRevision
        if let host = service.host(for: kind), let date = service.consentDate(for: kind) {
            HStack {
                Text("You allowed sending text to \(host) on \(date.formatted(date: .abbreviated, time: .omitted)).")
                    .font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer()
                Button("Withdraw") { service.withdrawConsent(for: kind) }
                    .accessibilityHint(Text("The next request asks again."))
            }
        } else {
            Text("The first request asks before it sends text to \(service.host(for: kind) ?? String(localized: "the service")).")
                .font(.caption).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func saveAddress() {
        service.setAddress(address, for: kind)
        do {
            _ = try service.checkedAddress(for: kind)
            status = nil
        } catch {
            status = error.localizedDescription
        }
    }

    private func saveKey() {
        do {
            try service.setKey(key, for: kind)
            key = ""
            status = String(localized: "The key is saved in the Keychain.")
        } catch {
            status = error.localizedDescription
        }
    }

    private func removeKey() {
        do {
            try service.setKey(nil, for: kind)
            status = String(localized: "The key is removed.")
        } catch {
            status = error.localizedDescription
        }
    }

    /// Saves the fields first, so a test uses what the user sees.
    private func saveFields() {
        if kind.hasAddress { service.setAddress(address, for: kind) }
        if kind != .appleOnDevice { service.setModel(model, for: kind) }
        if !key.isEmpty { saveKey() }
    }

    private func loadModels() async {
        saveFields()
        working = true
        defer { working = false }
        do {
            models = try await service.models(for: kind)
            status = models.isEmpty ? String(localized: "The provider lists no models.") : String(localized: "\(models.count) models.")
        } catch {
            status = error.localizedDescription
        }
    }

    private func test() async {
        saveFields()
        working = true
        status = nil
        defer { working = false }
        let started = Date()
        let request = AssistantRequest(instructions: "Answer with one word.", prompt: "Reply with OK.", maxTokens: 1_000) // Not localised: prompt for the model
        do {
            let reply = try await service.send(request, for: .connectionTest, to: kind) { await consent.ask($0) }
            let seconds = Date().timeIntervalSince(started).formatted(.number.precision(.fractionLength(1)))
            let answer = reply.text.trimmingCharacters(in: .whitespacesAndNewlines).prefix(60)
            status = String(localized: "Works. Answered “\(String(answer))” in \(seconds) s.")
        } catch {
            status = error.localizedDescription
        }
    }
}

/// Ghost text and the Assistant checker.
private struct AssistantWritingSettings: View {
    @ObservedObject var service: AssistantService

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Picker("Ghost text:", selection: $service.ghostText.mode) {
                ForEach(GhostTextSettings.Mode.allCases) { Text($0.title).tag($0) }
            }
            .fixedSize()
            Text("Assistant > Suggest Next Words shows a few keywords at the cursor, in grey. With Hint Only, you write the text in your own words.")
                .font(.caption).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Toggle("Suggest after a pause at the end of a paragraph", isOn: $service.ghostText.pauses)
                .disabled(service.ghostText.mode == .off)
            Toggle("Check Markdown documents with the assistant when saving", isOn: Binding(get: { service.checksOnSave }, set: { service.checksOnSave = $0 }))
            Text("The Assistant checker finds unclear references, unexplained terms and claims without support. It sends only the paragraphs that changed.")
                .font(.caption).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

/// The user's own diagram actions: a name for the menu and an instruction
/// for the assistant.
private struct AssistantDiagramActionSettings: View {
    @ObservedObject var service: AssistantService

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Diagram actions").font(.headline)
            Text("Your own actions for Assistant > Diagram Actions. The instruction tells the assistant how to change the diagram, such as “Translate the labels to Dutch”.")
                .font(.caption).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            ForEach($service.customDiagramActions) { $action in
                HStack(alignment: .top) {
                    TextField("Name", text: $action.name)
                        .frame(width: 140)
                        .accessibilityLabel(Text("Action name"))
                    TextField("Instruction", text: $action.instruction, axis: .vertical)
                        .lineLimit(1...4)
                        .accessibilityLabel(Text("Instruction for \(action.name)"))
                    Button {
                        service.customDiagramActions.removeAll { $0.id == action.id }
                    } label: {
                        Image(systemName: "minus.circle")
                    }
                    .buttonStyle(.borderless)
                    .help(Text("Remove Action"))
                    .accessibilityLabel(Text("Remove \(action.name)"))
                }
            }
            Button("Add Action") {
                service.customDiagramActions.append(CustomDiagramAction(name: "", instruction: ""))
            }
            .disabled(service.customDiagramActions.count >= CustomDiagramAction.maxCount)
        }
    }
}

/// The recent requests: when, to which provider, for what and how much text.
private struct AssistantActivityList: View {
    @ObservedObject var service: AssistantService
    /// The most rows that the tab shows.
    private let shown = 5

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("Activity").font(.headline)
                Spacer()
                Button("Clear") { service.clearActivity() }.disabled(service.activity.isEmpty)
            }
            if service.activity.isEmpty {
                Text("No requests since Diagram Studio started.")
                    .font(.caption).foregroundStyle(.secondary)
            } else {
                ForEach(service.activity.prefix(shown)) { entry in
                    AssistantActivityRow(entry: entry)
                }
            }
            Text("Activity shows the requests since Diagram Studio started, without their text.")
                .font(.caption).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

private struct AssistantActivityRow: View {
    let entry: AssistantActivity

    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            Image(systemName: symbol).foregroundStyle(color)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text("\(entry.date.formatted(date: .omitted, time: .shortened)) · \(entry.feature.title) · \(entry.provider)")
                Text(detail).font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .accessibilityElement(children: .combine)
    }

    private var symbol: String {
        switch entry.outcome {
        case .running: "clock"
        case .succeeded: "checkmark.circle"
        case .failed: "exclamationmark.triangle"
        }
    }

    private var color: Color {
        switch entry.outcome {
        case .running: .secondary
        case .succeeded: .green
        case .failed: .orange
        }
    }

    private var detail: String {
        var parts = [String(localized: "\(entry.characters) characters sent")]
        if let input = entry.inputTokens, let output = entry.outputTokens {
            parts.append(String(localized: "\(input) tokens in, \(output) out"))
        }
        if case .failed(let message) = entry.outcome { parts.append(message) }
        return parts.joined(separator: " · ")
    }
}

extension View {
    /// Shows the consent questions of `prompt` as an alert.
    /// A window that shows a sheet passes false while it does, so the
    /// sheet's own alert asks.
    func assistantConsent(_ prompt: AssistantConsentPrompt, isActive: Bool = true) -> some View {
        alert(
            Text("Send text to \(prompt.question?.provider ?? "")?"),
            isPresented: Binding(get: { isActive && prompt.question != nil }, set: { if !$0 { prompt.answer(false) } }),
            presenting: prompt.question
        ) { _ in
            Button("Allow") { prompt.answer(true) }
            Button("Don’t Allow", role: .cancel) { prompt.answer(false) }
        } message: { question in
            Text("Diagram Studio sends the text that each request needs to \(question.host), and only that. The provider’s own terms apply. You can withdraw this in Settings > Assistant.")
        }
    }
}
