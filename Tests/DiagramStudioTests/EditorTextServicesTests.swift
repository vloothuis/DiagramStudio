import AppKit
import Testing
import WebKit
@testable import DiagramStudio
@testable import DiagramStudioCore

/// The macOS text services of the editors: Writing Tools, spelling and the
/// Edit menu's text items. See `EditorTextServices`.
@MainActor
struct EditorTextServicesTests {
    @Test func writingToolsAreCompleteForProseAndOffForCode() throws {
        guard #available(macOS 15.0, *) else { return }
        let prose = WKWebViewConfiguration()
        EditorTextServices.configure(prose, for: .prose)
        #expect(prose.writingToolsBehavior == .complete)
        let code = WKWebViewConfiguration()
        EditorTextServices.configure(code, for: .code)
        #expect(code.writingToolsBehavior == NSWritingToolsBehavior.none)
        // The web view keeps the behaviour of its configuration.
        let webView = EditorWebView(frame: .zero, configuration: prose)
        #expect(webView.configuration.writingToolsBehavior == .complete)
    }

    final class Loader: NSObject, WKNavigationDelegate {
        var continuation: CheckedContinuation<Void, any Error>?
        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) { continuation?.resume(); continuation = nil }
        func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: any Error) { continuation?.resume(throwing: error); continuation = nil }
        func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: any Error) { continuation?.resume(throwing: error); continuation = nil }
    }

    /// The bundled editor page, as the Markdown editor or, with
    /// `sourceEditor`, as the source editor and the inspector load it.
    private func loadedEditor(sourceEditor: Bool) async throws -> (EditorWebView, Loader) {
        let page = try #require(WebPagePolicy.bundledPage("Milkdown"))
        let url = sourceEditor ? try #require(URL(string: page.absoluteString + "?sourceEditor=1")) : page
        let webView: EditorWebView = sourceEditor ? SourceEditorWebView(frame: CGRect(x: 0, y: 0, width: 800, height: 600), configuration: WKWebViewConfiguration())
            : EditorWebView(frame: CGRect(x: 0, y: 0, width: 800, height: 600), configuration: WKWebViewConfiguration())
        let loader = Loader()
        webView.navigationDelegate = loader
        try await withCheckedThrowingContinuation { continuation in
            loader.continuation = continuation
            webView.loadFileURL(url, allowingReadAccessTo: page.deletingLastPathComponent())
        }
        for _ in 0..<100 {
            if try await webView.callAsyncJavaScript("return window.diagramStudio?.ready === true", contentWorld: .page) as? Bool == true { break }
            try await Task.sleep(for: .milliseconds(50))
        }
        return (webView, loader)
    }

    /// The `spellcheck` and `lang` that apply to the first element that
    /// matches, as WebKit reads them: inherited from its ancestors.
    private func textAttributes(_ webView: WKWebView, _ selector: String) async throws -> [String: Any] {
        let script = """
        const element = document.querySelector(selector)
        if (!element) return null
        return { spellcheck: element.spellcheck, lang: element.closest('[lang]')?.getAttribute('lang') ?? null }
        """
        var result: [String: Any] = [:]
        for _ in 0..<50 {
            if let value = try await webView.callAsyncJavaScript(script, arguments: ["selector": selector], contentWorld: .page) as? [String: Any] {
                result = value
                break
            }
            try await Task.sleep(for: .milliseconds(50))
        }
        return result
    }

    /// Markdown text is checked and has no language of its own; code is not checked.
    @Test func markdownTextIsCheckedAndCodeIsNot() async throws {
        let (webView, _) = try await loadedEditor(sourceEditor: false)
        _ = try await webView.callAsyncJavaScript("window.diagramStudio.setMarkdown(text)", arguments: ["text": "Een zin.\n\nInline `codde` here.\n\n```js\nlet x\n```\n"], contentWorld: .page)
        let text = try await textAttributes(webView, ".ProseMirror p")
        #expect(text["spellcheck"] as? Bool == true)
        #expect(text["lang"] as? String == "")
        let inlineCode = try await textAttributes(webView, ".ProseMirror p code")
        #expect(inlineCode["spellcheck"] as? Bool == false)
        let codeBlock = try await textAttributes(webView, ".ProseMirror .milkdown-code-block code")
        #expect(codeBlock["spellcheck"] as? Bool == false)
        // The find bar and the rest of the page are in the app's language.
        let page = try await webView.callAsyncJavaScript("return document.documentElement.lang", contentWorld: .page) as? String
        #expect(page == "en")
    }

    /// Gives the editor text and the keyboard focus.
    private func fill(_ webView: WKWebView, sourceEditor: Bool) async throws {
        if sourceEditor {
            _ = try await webView.callAsyncJavaScript("window.diagramStudio.setSourceEditor({ index: 1, source, language: 'plantuml' })", arguments: ["source": "@startuml\nAlice -> Bob: helo\n@enduml"], contentWorld: .page)
        } else {
            _ = try await webView.callAsyncJavaScript("window.diagramStudio.setMarkdown('Een zin met een fout.')", contentWorld: .page)
        }
        try await Task.sleep(for: .milliseconds(300))
        _ = try await webView.callAsyncJavaScript("document.querySelector('.ProseMirror, .cm-content').focus()", contentWorld: .page)
        try await Task.sleep(for: .milliseconds(300))
    }

    @Test func sourceEditorIsNotChecked() async throws {
        let (webView, _) = try await loadedEditor(sourceEditor: true)
        try await fill(webView, sourceEditor: true)
        let content = try await textAttributes(webView, ".cm-content")
        #expect(content["spellcheck"] as? Bool == false)
        let autocorrect = try await webView.callAsyncJavaScript("return document.querySelector('.cm-content').getAttribute('autocorrect')", contentWorld: .page) as? String
        #expect(autocorrect == "off")
    }

    /// The Edit menu's spelling, substitution and speech items stay with
    /// WebKit, which enables them in both editors.
    @Test(arguments: [false, true])
    func editMenuTextItemsAreEnabled(sourceEditor: Bool) async throws {
        let (webView, _) = try await loadedEditor(sourceEditor: sourceEditor)
        // WebKit enables the items for an editor with the focus in a window.
        let window = NSWindow(contentRect: CGRect(x: -10_000, y: -10_000, width: 800, height: 600), styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        window.contentView?.addSubview(webView)
        window.makeFirstResponder(webView)
        try await fill(webView, sourceEditor: sourceEditor)
        for action in ["showGuessPanel:", "checkSpelling:", "toggleContinuousSpellChecking:", "toggleGrammarChecking:",
                       "orderFrontSubstitutionsPanel:", "toggleAutomaticQuoteSubstitution:", "toggleAutomaticDashSubstitution:",
                       "toggleAutomaticTextReplacement:", "toggleAutomaticLinkDetection:", "startSpeaking:"] {
            let item = NSMenuItem(title: action, action: NSSelectorFromString(action), keyEquivalent: "")
            #expect(webView.validateUserInterfaceItem(item), "\(action) is disabled")
        }
        // WebKit reads Check Spelling While Typing once per process, so its
        // state depends on the tests that ran before. `swift
        // Scripts/check-text-bindings.swift` checks it in a new process.
    }
}
