// Renders diagrams with the app's bundled PlantUML and Mermaid pages in
// hidden web views, as the app does. Not part of the app.
//
// Usage: render <Resources folder> <jobs.json> <output folder>
// jobs.json is an array of { "file", "renderer", "source", "dark" }.
// Prints one line per job: "ok <file>" or "error <file>: <message>".
import AppKit
import WebKit

struct Job: Decodable { let file: String; let renderer: String; let source: String; let dark: Bool; let config: String? }

/// Serves the files of the PlantUML folder on the scheme the page expects.
final class FolderSchemeHandler: NSObject, WKURLSchemeHandler {
    static let scheme = "diagramstudio-plantuml"
    static let policy = "default-src 'none'; script-src 'self' 'wasm-unsafe-eval'; worker-src 'self'; style-src 'unsafe-inline'; img-src data:; font-src data:; connect-src 'none'; base-uri 'none'; form-action 'none'"
    let folder: URL
    init(folder: URL) { self.folder = folder }

    func webView(_ webView: WKWebView, start task: any WKURLSchemeTask) {
        let url = task.request.url!
        let name = url.lastPathComponent
        guard url.host == "app", !name.hasPrefix("."), let data = try? Data(contentsOf: folder.appendingPathComponent(name)) else {
            task.didFailWithError(URLError(.fileDoesNotExist)); return
        }
        let type = name.hasSuffix(".html") ? "text/html; charset=utf-8" : "text/javascript; charset=utf-8"
        task.didReceive(HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: ["Content-Type": type, "Content-Length": "\(data.count)", "Content-Security-Policy": Self.policy])!)
        task.didReceive(data)
        task.didFinish()
    }
    func webView(_ webView: WKWebView, stop task: any WKURLSchemeTask) {}
}

/// Answers the PlantUML page: it reports when it is ready, and gets no files.
final class Messages: NSObject, WKScriptMessageHandler, WKScriptMessageHandlerWithReply {
    var ready: CheckedContinuation<Void, Never>?
    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
        if message.name == "plantumlReady" { ready?.resume(); ready = nil }
    }
    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage, replyHandler: @escaping (Any?, String?) -> Void) {
        replyHandler(nil, "Includes are not available here.")
    }
}

final class Loader: NSObject, WKNavigationDelegate {
    var done: CheckedContinuation<Void, Never>?
    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) { done?.resume(); done = nil }
}

let themedRenderer = """
window.renderThemed = (source, config) => {
  const result = queue.then(async () => {
    const id = `mermaid-${crypto.randomUUID()}`
    mermaid.initialize({ ...config, startOnLoad: false, securityLevel: 'strict', suppressErrorRendering: true })
    try {
      const { svg } = await mermaid.render(id, source)
      return { svg: standalone(svg) }
    } catch (error) {
      return { error: String(error?.message || error || '') }
    } finally {
      for (const leftover of [id, `d${id}`, `i${id}`]) document.getElementById(leftover)?.remove()
    }
  })
  queue = result.catch(() => {})
  return result
}
true
"""

@MainActor
func run() async {
    let args = CommandLine.arguments
    guard args.count == 4 else { print("usage: render <Resources> <jobs.json> <out>"); exit(2) }
    let resources = URL(fileURLWithPath: args[1])
    let jobs = try! JSONDecoder().decode([Job].self, from: Data(contentsOf: URL(fileURLWithPath: args[2])))
    let out = URL(fileURLWithPath: args[3])
    try? FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)

    // The PlantUML page, as PlantUMLEngine loads it.
    let pConfig = WKWebViewConfiguration()
    pConfig.preferences.inactiveSchedulingPolicy = .none
    pConfig.setURLSchemeHandler(FolderSchemeHandler(folder: resources.appendingPathComponent("PlantUML")), forURLScheme: FolderSchemeHandler.scheme)
    let messages = Messages()
    pConfig.userContentController.add(messages, name: "plantumlReady")
    pConfig.userContentController.addScriptMessageHandler(messages, contentWorld: .page, name: "plantumlFile")
    let plantuml = WKWebView(frame: CGRect(x: 0, y: 0, width: 1024, height: 768), configuration: pConfig)
    await withCheckedContinuation { c in
        messages.ready = c
        plantuml.load(URLRequest(url: URL(string: "\(FolderSchemeHandler.scheme)://app/index.html")!))
    }

    // The Mermaid page, as MermaidEngine loads it.
    let mConfig = WKWebViewConfiguration()
    mConfig.preferences.inactiveSchedulingPolicy = .none
    let mermaid = WKWebView(frame: CGRect(x: 0, y: 0, width: 1024, height: 768), configuration: mConfig)
    let loader = Loader()
    mermaid.navigationDelegate = loader
    let page = resources.appendingPathComponent("Mermaid/index.html")
    await withCheckedContinuation { c in
        loader.done = c
        mermaid.loadFileURL(page, allowingReadAccessTo: page.deletingLastPathComponent())
    }
    // The page's render(), with a whole configuration instead of a theme name.
    _ = try? await mermaid.evaluateJavaScript(themedRenderer)

    for job in jobs {
        do {
            let value: Any?
            if job.renderer == "snapshot" {
                // A PNG of a local HTML page, for reviewing the gallery.
                try await snapshot(page: URL(fileURLWithPath: job.source), dark: job.dark, to: out.appendingPathComponent(job.file))
                print("ok \(job.file)")
                continue
            } else if job.renderer == "plantuml" {
                value = try await plantuml.callAsyncJavaScript("return await renderDiagram(source, dark, 60000)", arguments: ["source": job.source, "dark": job.dark], contentWorld: .page)
            } else if job.renderer == "eval" {
                value = ["svg": String(describing: try await mermaid.callAsyncJavaScript(job.source, arguments: [:], contentWorld: .page) ?? "nil")]
            } else if let config = job.config {
                // A default theme as the app would set it: through
                // mermaid.initialize, so no directive sanitising applies.
                value = try await mermaid.callAsyncJavaScript("return await renderThemed(source, JSON.parse(config))", arguments: ["source": job.source, "config": config], contentWorld: .page)
            } else {
                // The app passes "dark" or "default"; an init directive in the source overrides it.
                value = try await mermaid.callAsyncJavaScript("return await renderDiagram(source, theme)", arguments: ["source": job.source, "theme": job.dark ? "dark" : "default"], contentWorld: .page)
            }
            let result = value as? [String: Any] ?? [:]
            if let svg = result["svg"] as? String {
                try svg.write(to: out.appendingPathComponent(job.file), atomically: true, encoding: .utf8)
                let failed = svg.contains("Syntax Error?") || svg.contains("Cannot include")
                print(failed ? "error \(job.file): PlantUML error image" : "ok \(job.file)")
            } else {
                print("error \(job.file): \(result["error"] ?? (result["timedOut"] != nil ? "timed out" : "no result"))")
            }
        } catch {
            print("error \(job.file): \(error.localizedDescription)")
        }
        fflush(stdout)
    }
    exit(0)
}

@MainActor
func snapshot(page: URL, dark: Bool, to file: URL) async throws {
    let webView = WKWebView(frame: CGRect(x: 0, y: 0, width: 1500, height: 1000))
    webView.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
    let loader = Loader()
    webView.navigationDelegate = loader
    await withCheckedContinuation { c in
        loader.done = c
        webView.loadFileURL(page, allowingReadAccessTo: page.deletingLastPathComponent())
    }
    try await Task.sleep(for: .milliseconds(500))
    let height = try await webView.evaluateJavaScript("document.documentElement.scrollHeight") as? Double ?? 1000
    webView.frame = CGRect(x: 0, y: 0, width: 1500, height: min(height, 30000))
    try await Task.sleep(for: .milliseconds(500))
    let configuration = WKSnapshotConfiguration()
    configuration.snapshotWidth = 1500
    let image = try await webView.takeSnapshot(configuration: configuration)
    guard let tiff = image.tiffRepresentation, let png = NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:]) else { return }
    try png.write(to: file)
}

let app = NSApplication.shared
app.setActivationPolicy(.prohibited)
Task { @MainActor in await run() }
app.run()
