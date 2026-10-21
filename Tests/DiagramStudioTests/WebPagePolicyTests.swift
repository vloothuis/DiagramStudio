import Foundation
import Testing
import WebKit
@testable import DiagramStudio
@testable import DiagramStudioCore

struct ContentSecurityPolicyTests {
    /// The policy's directives, by name.
    static func policy(in html: String) throws -> [String: String] {
        let content = try #require(html.firstMatch(of: #/<meta http-equiv="Content-Security-Policy" content="([^"]+)"/#)?.output.1)
        var directives: [String: String] = [:]
        for directive in content.split(separator: ";") {
            let parts = directive.trimmingCharacters(in: .whitespaces).split(separator: " ", maxSplits: 1)
            directives[String(parts[0])] = parts.count > 1 ? String(parts[1]) : ""
        }
        return directives
    }

    @Test(arguments: ["Milkdown", "Mermaid", "Preview"])
    func appPagesAllowOnlyTheirOwnScripts(folder: String) throws {
        let page = try #require(WebPagePolicy.bundledPage(folder))
        let html = try String(contentsOf: page, encoding: .utf8)
        let policy = try Self.policy(in: html)
        #expect(policy["default-src"] == "'none'")
        #expect(policy["script-src"] == "'self'")
        #expect(policy["connect-src"] == "'none'")
        #expect(policy["base-uri"] == "'none'")
        #expect(policy["form-action"] == "'none'")
        #expect(policy["img-src"]?.contains("http") == false)
        // Inline scripts and event handlers would be blocked, so the pages have none.
        #expect(html.range(of: #"<script(?![^>]*\bsrc=)"#, options: .regularExpression) == nil)
        #expect(html.range(of: #"\son[a-z]+="#, options: .regularExpression) == nil)
    }

    @Test func exportedDocumentsAllowNoScripts() throws {
        let policy = try Self.policy(in: DocumentHTML.page(title: "T", body: ""))
        #expect(policy["default-src"] == "'none'")
        #expect(policy["script-src"] == nil)
        #expect(policy["img-src"] == "data:")
        #expect(policy["base-uri"] == "'none'" && policy["form-action"] == "'none'")
    }
}

struct WebPagePolicyTests {
    let page = URL(fileURLWithPath: "/Applications/Diagram Studio.app/Contents/Resources/Milkdown/index.html")

    @Test func allowsOnlyThePageItself() {
        #expect(WebPagePolicy.decision(for: page, page: page, isLinkClick: false) == .allow)
        #expect(WebPagePolicy.decision(for: URL(string: page.absoluteString + "#heading"), page: page, isLinkClick: true) == .allow)
        #expect(WebPagePolicy.decision(for: URL(fileURLWithPath: "/Applications/Diagram Studio.app/Contents/Resources/Milkdown/../Milkdown/index.html"), page: page, isLinkClick: false) == .allow)
        #expect(WebPagePolicy.decision(for: URL(string: "about:blank"), page: URL(string: "about:blank"), isLinkClick: false) == .allow)
    }

    @Test func keepsTheQueryOfThePage() throws {
        let sourceEditor = try #require(URL(string: page.absoluteString + "?sourceEditor=1"))
        #expect(WebPagePolicy.decision(for: sourceEditor, page: sourceEditor, isLinkClick: false) == .allow)
        #expect(WebPagePolicy.decision(for: page, page: sourceEditor, isLinkClick: false) == .cancel)
        #expect(WebPagePolicy.decision(for: sourceEditor, page: page, isLinkClick: true) == .cancel)
    }

    @Test func opensClickedWebLinksInTheDefaultApp() throws {
        for link in ["https://example.com/a", "http://example.com", "mailto:someone@example.com"] {
            let url = try #require(URL(string: link))
            #expect(WebPagePolicy.decision(for: url, page: page, isLinkClick: true) == .openInDefaultApp(url))
            // A script or a redirect does not open them.
            #expect(WebPagePolicy.decision(for: url, page: page, isLinkClick: false) == .cancel)
        }
    }

    @Test func cancelsEverythingElse() {
        let others = [
            URL(fileURLWithPath: "/etc/passwd"),
            URL(fileURLWithPath: "/Users/someone/Documents/notes.md"),
            URL(fileURLWithPath: "/Applications/Diagram Studio.app/Contents/Resources/Mermaid/index.html"),
            URL(string: "javascript:alert(1)"),
            URL(string: "data:text/html,<script>alert(1)</script>"),
            URL(string: "diagramstudio://render/plantuml/QQ"),
            URL(string: "ftp://example.com/file"),
            URL(string: "about:blank"),
            nil,
        ]
        for url in others {
            #expect(WebPagePolicy.decision(for: url, page: page, isLinkClick: true) == .cancel, "\(String(describing: url))")
            #expect(WebPagePolicy.decision(for: url, page: page, isLinkClick: false) == .cancel, "\(String(describing: url))")
        }
        #expect(WebPagePolicy.decision(for: URL(string: "https://example.com"), page: nil, isLinkClick: false) == .cancel)
    }
}

/// Loads the preview page in a real web view, as the app does.
@MainActor
struct PreviewPageTests {
    final class Loader: NSObject, WKNavigationDelegate {
        var continuation: CheckedContinuation<Void, any Error>?
        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) { continuation?.resume(); continuation = nil }
        func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: any Error) { continuation?.resume(throwing: error); continuation = nil }
        func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: any Error) { continuation?.resume(throwing: error); continuation = nil }
    }

    @Test func showsTheDiagramAsAnImageWithoutRunningIt() async throws {
        let page = try #require(WebPagePolicy.bundledPage("Preview"))
        let webView = WKWebView(frame: CGRect(x: 0, y: 0, width: 800, height: 600))
        let loader = Loader()
        webView.navigationDelegate = loader
        try await withCheckedThrowingContinuation { continuation in
            loader.continuation = continuation
            webView.loadFileURL(page, allowingReadAccessTo: page.deletingLastPathComponent())
        }
        // Even unchecked SVG cannot run scripts in the preview.
        let svg = #"<svg xmlns="http://www.w3.org/2000/svg" width="200" height="100" onload="window.ran = 1"><script>window.ran = 2</script><rect width="200" height="100" fill="red"/></svg>"#
        _ = try await webView.callAsyncJavaScript("showDiagram(svg, 1)", arguments: ["svg": svg], contentWorld: .page)
        var state: [String: Any] = [:]
        for _ in 0..<50 {
            state = try await webView.callAsyncJavaScript("const image = document.getElementById('diagram'); return { hidden: image.hidden, width: image.style.width, source: image.src.slice(0, 5), ran: window.ran ?? 0, svgElements: document.querySelectorAll('svg').length }", contentWorld: .page) as? [String: Any] ?? [:]
            if state["hidden"] as? Bool == false { break }
            try await Task.sleep(for: .milliseconds(100))
        }
        #expect(state["hidden"] as? Bool == false)
        #expect(state["width"] as? String == "200px")
        #expect(state["source"] as? String == "blob:")
        #expect(state["ran"] as? Int == 0)
        #expect(state["svgElements"] as? Int == 0)
    }
}

struct PandocVersionTests {
    @Test func readsTheVersion() {
        #expect(PandocExecutable.parseVersion("pandoc 3.1.2\nFeatures: +server +lua\n") == [3, 1, 2])
        #expect(PandocExecutable.parseVersion("pandoc.exe 2.9.2.1\n") == [2, 9, 2, 1])
        #expect(PandocExecutable.parseVersion("something else") == nil)
        #expect(PandocExecutable.isSupported([2, 15]) && PandocExecutable.isSupported([3, 0]) && PandocExecutable.isSupported(nil))
        #expect(!PandocExecutable.isSupported([2, 14, 2]) && !PandocExecutable.isSupported([1, 19]))
    }

    @Test func skipsAPandocWithoutSandbox() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("DiagramStudio-pandoc-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        func pandoc(_ folder: String, version: String) throws -> URL {
            let directory = root.appendingPathComponent(folder)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            let executable = directory.appendingPathComponent("pandoc")
            try Data("#!/bin/sh\necho 'pandoc \(version)'\n".utf8).write(to: executable)
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: executable.path)
            return directory
        }
        let old = try pandoc("old", version: "2.9.2.1"), new = try pandoc("new", version: "3.1")
        let defaults = try #require(UserDefaults(suiteName: "DiagramStudioTests-\(UUID().uuidString)"))
        // The PATH comes before Homebrew's folders.
        #expect(PandocExecutable.find(defaults: defaults, environment: ["PATH": "\(old.path):\(new.path)"])?.path == new.appendingPathComponent("pandoc").path)
        let outdated = try #require(PandocExecutable.outdated(environment: ["PATH": old.path]))
        #expect(outdated.path == old.appendingPathComponent("pandoc").path && outdated.version == "2.9.2.1")
        #expect(PandocExecutable.outdatedNote(environment: ["PATH": old.path])?.contains("Exports need pandoc 2.15 or later") == true)
        #expect(PandocExecutable.outdated(environment: ["PATH": new.path])?.path.hasPrefix(root.path) != true)
    }
}
