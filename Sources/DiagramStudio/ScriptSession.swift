import AppKit
import DiagramStudioCore
import SwiftUI
import WebKit

/// Runs scripts from the Scripts menu on one window's document. The editor
/// page gives the input and stays read-only until the script ends; then it
/// puts the output in place of the input as one undo step with the script's
/// name. See TextScripts.swift and `beginScript` in WebEditor/src/main.js.
@MainActor
final class ScriptSession: ObservableObject {
    /// What a run did.
    enum Result: Equatable {
        case changed
        /// The output was the same as the input.
        case unchanged
        /// Stop ended the script; nothing changed.
        case stopped
        /// Nothing changed, for the reason in the message.
        case failed(String)
    }

    /// The alert for a script that failed.
    struct Failure: Identifiable, Equatable {
        let id = UUID()
        let title: String
        let message: String
    }

    /// The script that runs now, or nil.
    @Published private(set) var running: TextScript?
    /// Whether the progress sheet with the Stop button shows.
    @Published var showsProgress = false
    @Published var failure: Failure?

    /// How long a script runs before the progress sheet shows.
    static let progressDelay: Duration = .seconds(10)

    /// The editor web view of the document: Milkdown for Markdown, and the
    /// source editor of a diagram file.
    weak var editor: WKWebView?
    /// The window, which the Shortcuts action and the debug server look up.
    var window: () -> NSWindow? = { nil }
    /// The document's file and kind, read when a script starts.
    var document: () -> (fileURL: URL?, kind: DocumentKind) = { (nil, .markdown) }

    private var process: ScriptProcess?
    private var wasStopped = false

    private static var sessions: [WeakSession] = []

    init() {
        Self.sessions.removeAll { $0.session == nil }
        Self.sessions.append(WeakSession(session: self))
    }

    /// The session of a document window.
    static func session(for window: NSWindow) -> ScriptSession? {
        sessions.lazy.compactMap(\.session).first { $0.window() === window }
    }

    /// The session of the frontmost document window, also while the app is
    /// in the background.
    static var frontmost: ScriptSession? {
        NSApp.orderedWindows.lazy.compactMap { session(for: $0) }.first
    }

    /// Runs a script on the selection, or on the whole document when nothing
    /// is selected. A failure shows an alert on the window when
    /// `showsFailure`; the Shortcuts action reports it itself.
    func run(_ script: TextScript, showsFailure: Bool = true) async -> Result {
        let result = await perform(script)
        if case .failed(let message) = result, showsFailure {
            failure = Failure(title: String(localized: "The script “\(script.title)” failed."), message: message)
        }
        return result
    }

    /// Ends the running script without changing the document.
    func stop() {
        guard running != nil else { return }
        wasStopped = true
        process?.stop()
    }

    private func perform(_ script: TextScript) async -> Result {
        guard running == nil else { return .failed(String(localized: "Another script is running in this window.")) }
        guard let editor, let input = try? await editor.callAsyncJavaScript("return window.diagramStudio?.beginScript?.() ?? null", arguments: [:], contentWorld: .page) as? [String: Any],
              let text = input["text"] as? String else {
            return .failed(String(localized: "The editor is not ready. Try again in a moment."))
        }
        running = script
        wasStopped = false
        let (fileURL, kind) = document()
        let context = ScriptContext(fileURL: fileURL, kind: kind, isSelection: input["isSelection"] as? Bool ?? false,
                                    firstLine: input["firstLine"] as? Int ?? 1, lastLine: input["lastLine"] as? Int ?? 1)
        let process = ScriptProcess()
        self.process = process
        let progress = Task { [weak self] in
            try? await Task.sleep(for: Self.progressDelay)
            if !Task.isCancelled { self?.showsProgress = true }
        }
        var outcome: ScriptOutcome
        do {
            // Built-in scripts run with zsh, so they need not be executable in the app.
            let executable = script.isBuiltIn ? BuiltInScripts.shell : script.url
            let arguments = script.isBuiltIn ? [script.url.path] : []
            let result = try await process.run(executable, arguments: arguments, environment: context.environment(),
                                               directory: context.workingDirectory, input: Data(text.utf8))
            outcome = ScriptOutcome.evaluate(result.exit, output: result.output, error: result.error, input: text)
        } catch {
            outcome = .failed(error.localizedDescription)
        }
        progress.cancel()
        showsProgress = false
        let stopped = wasStopped
        var output: Any = NSNull()
        if !stopped, case .replace(let text) = outcome { output = text }
        let applied = try? await editor.callAsyncJavaScript("return window.diagramStudio?.endScript?.(output, name) ?? 'unchanged'",
                                                            arguments: ["output": output, "name": script.title], contentWorld: .page) as? String
        running = nil
        self.process = nil
        if stopped { return .stopped }
        switch outcome {
        case .failed(let message): return .failed(message)
        case .unchanged: return .unchanged
        case .replace:
            switch applied {
            case "changed": return .changed
            case "documentChanged": return .failed(String(localized: "The document changed while the script ran, so the script’s output was not used."))
            default: return .unchanged
            }
        }
    }
}

private struct WeakSession {
    weak var session: ScriptSession?
}

/// The sheet that shows while a script runs longer than
/// `ScriptSession.progressDelay`, with a Stop button.
struct ScriptProgressSheet: View {
    let title: String
    let stop: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Running “\(title)”…")
                .font(.headline)
            ProgressView()
                .progressViewStyle(.linear)
                .accessibilityLabel(Text("Running “\(title)”…"))
            Text("The document cannot be edited until the script ends.")
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            HStack {
                Spacer()
                Button("Stop", action: stop)
                    .keyboardShortcut(.cancelAction)
            }
        }
        .padding(20)
        .frame(width: 380)
        .interactiveDismissDisabled()
    }
}
