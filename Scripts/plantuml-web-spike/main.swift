// Spike driver: renders PlantUML sources with @plantuml/core in a hidden
// WKWebView and with the native PlantUML server the app uses, then compares.
// Not part of the app. Run it through run.sh, which compiles it together with
// the app's SVGSanitizer.
//
// Usage: spike <webDir> <cases.txt> <examples.md> <outDir> <nativePlantUML>
import AppKit
import WebKit
import zlib

struct Case { let name: String; let source: String }

struct Result {
    var ok = false
    var error = ""
    var coldMs = 0.0
    var warmMs = 0.0
    var bytes = 0
    var violations: [String] = []
    var sanitized = "-"
    var memMB = 0.0
}

func parseCases(_ text: String) -> [Case] {
    var cases: [Case] = []
    var name: String?
    var lines: [String] = []
    for line in text.components(separatedBy: "\n") {
        if line.hasPrefix("### ") {
            if let name { cases.append(Case(name: name, source: lines.joined(separator: "\n"))) }
            name = String(line.dropFirst(4)); lines = []
        } else { lines.append(line) }
    }
    if let name { cases.append(Case(name: name, source: lines.joined(separator: "\n"))) }
    return cases
}

func markdownFences(_ text: String, prefix: String) -> [Case] {
    var cases: [Case] = []
    var inside = false
    var lines: [String] = []
    for line in text.components(separatedBy: "\n") {
        if !inside, line.trimmingCharacters(in: .whitespaces).lowercased().hasPrefix("```plantuml") { inside = true; lines = []; continue }
        if inside, line.trimmingCharacters(in: .whitespaces) == "```" {
            inside = false
            cases.append(Case(name: "\(prefix)-\(cases.count + 1)", source: lines.joined(separator: "\n")))
            continue
        }
        if inside { lines.append(line) }
    }
    return cases
}

/// Physical footprint in MB, as Activity Monitor's Memory column shows it.
func footprintMB(_ pid: pid_t) -> Double {
    var info = rusage_info_v4()
    let status = withUnsafeMutablePointer(to: &info) {
        $0.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(pid, RUSAGE_INFO_V4, $0) }
    }
    return status == 0 ? Double(info.ri_phys_footprint) / 1_048_576 : -1
}

func ms(since start: ContinuousClock.Instant) -> Double {
    let d = ContinuousClock.now - start
    return Double(d.components.seconds) * 1000 + Double(d.components.attoseconds) / 1e15
}

// MARK: Browser engine

/// Serves the page's files from one folder. ES modules do not load from
/// file URLs, whose origin is null, so the page needs its own scheme. Every
/// request is logged, so the spike sees what the engine tries to load.
final class FolderSchemeHandler: NSObject, WKURLSchemeHandler {
    static let scheme = "diagramstudio-plantuml"
    let folder: URL
    var requests: [String] = []
    init(folder: URL) { self.folder = folder }

    func webView(_ webView: WKWebView, start task: WKURLSchemeTask) {
        let url = task.request.url!
        requests.append(url.path)
        let name = url.lastPathComponent
        let file = folder.appendingPathComponent(name)
        guard url.host == "app", !name.isEmpty, !name.hasPrefix("."), let data = try? Data(contentsOf: file) else {
            task.didFailWithError(URLError(.fileDoesNotExist)); return
        }
        let type = name.hasSuffix(".html") ? "text/html" : name.hasSuffix(".js") ? "text/javascript" : "application/octet-stream"
        task.didReceive(HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: ["Content-Type": type, "Content-Length": "\(data.count)"])!)
        task.didReceive(data)
        task.didFinish()
    }
    func webView(_ webView: WKWebView, stop task: WKURLSchemeTask) {}
}

@MainActor
final class BrowserEngine: NSObject, WKNavigationDelegate {
    let handler: FolderSchemeHandler
    let webView: WKWebView
    var loaded: CheckedContinuation<Void, Error>?
    var blockedNavigations: [String] = []

    init(folder: URL) {
        handler = FolderSchemeHandler(folder: folder)
        let configuration = WKWebViewConfiguration()
        configuration.setURLSchemeHandler(handler, forURLScheme: FolderSchemeHandler.scheme)
        webView = WKWebView(frame: CGRect(x: 0, y: 0, width: 1024, height: 768), configuration: configuration)
    }

    func load() async throws {
        webView.navigationDelegate = self
        try await withCheckedThrowingContinuation { continuation in
            loaded = continuation
            webView.load(URLRequest(url: URL(string: "\(FolderSchemeHandler.scheme)://app/index.html")!))
        }
        // The module script runs after the load event in some cases.
        for _ in 0..<200 {
            if (try? await webView.evaluateJavaScript("window.spikeReady === true")) as? Bool == true { return }
            try await Task.sleep(for: .milliseconds(10))
        }
        let errors = (try? await webView.evaluateJavaScript("JSON.stringify(window.spikeErrors.concat(window.spikeViolations))")) as? String ?? "?"
        throw NSError(domain: "spike", code: 1, userInfo: [NSLocalizedDescriptionKey: "renderer.js did not load: \(errors)"])
    }

    func render(_ source: String, dark: Bool = false) async throws -> (svg: String?, error: String?, ms: Double, violations: [String]) {
        let value = try await webView.callAsyncJavaScript("return await renderDiagram(source, dark)", arguments: ["source": source, "dark": dark], contentWorld: .page)
        let dict = value as? [String: Any] ?? [:]
        return (dict["svg"] as? String, dict["error"] as? String, dict["ms"] as? Double ?? -1, dict["violations"] as? [String] ?? [])
    }

    var contentPID: pid_t { (webView.value(forKey: "_webProcessIdentifier") as? NSNumber)?.int32Value ?? 0 }

    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction, decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        // Same rule as WebPagePolicy: only the page itself may load.
        if action.request.url?.lastPathComponent == "index.html" { decisionHandler(.allow) } else {
            blockedNavigations.append(action.request.url?.absoluteString ?? "?")
            decisionHandler(.cancel)
        }
    }
    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) { loaded?.resume(); loaded = nil }
    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) { loaded?.resume(throwing: error); loaded = nil }
    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) { loaded?.resume(throwing: error); loaded = nil }
}

// MARK: Native engine (same flags and protocol as PlantUMLServer in the app)

final class NativeEngine {
    let process = Process()
    var base: URL!

    func start(executable: String) async throws {
        let socket = socket(AF_INET, SOCK_STREAM, 0)
        var address = sockaddr_in(sin_len: UInt8(MemoryLayout<sockaddr_in>.size), sin_family: sa_family_t(AF_INET), sin_port: 0, sin_addr: in_addr(s_addr: inet_addr("127.0.0.1")), sin_zero: (0, 0, 0, 0, 0, 0, 0, 0))
        var length = socklen_t(MemoryLayout<sockaddr_in>.size)
        _ = withUnsafeMutablePointer(to: &address) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(socket, $0, length) } }
        _ = withUnsafeMutablePointer(to: &address) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { getsockname(socket, $0, &length) } }
        let port = Int(UInt16(bigEndian: address.sin_port))
        close(socket)
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = ["--http-server:\(port):127.0.0.1"]
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()
        base = URL(string: "http://127.0.0.1:\(port)/")!
        for _ in 0..<400 {
            if let (_, response) = try? await URLSession.shared.data(from: url("svg", "@startuml\nA -> B\n@enduml")), (response as? HTTPURLResponse)?.statusCode == 200 { return }
            try await Task.sleep(for: .milliseconds(25))
        }
        throw NSError(domain: "spike", code: 2, userInfo: [NSLocalizedDescriptionKey: "native server did not start"])
    }

    func url(_ format: String, _ source: String) -> URL { URL(string: "plantuml/\(format)/\(Self.encode(source))", relativeTo: base)!.absoluteURL }

    func render(_ source: String) async throws -> (svg: String?, error: String?) {
        let (data, response) = try await URLSession.shared.data(from: url("svg", source))
        let text = String(decoding: data, as: UTF8.self)
        let status = (response as? HTTPURLResponse)?.statusCode ?? -1
        if status != 200 { return (text, "HTTP \(status)") }
        // The server answers 200 with an error image for syntax errors.
        if text.contains("Syntax Error?") || text.contains(">Cannot include") { return (text, "error image") }
        return (text, nil)
    }

    func stop() { if process.isRunning { process.terminate(); process.waitUntilExit() } }

    static func encode(_ source: String) -> String {
        let input = Array(source.utf8)
        var compressed = [UInt8](repeating: 0, count: Int(compressBound(uLong(input.count))))
        var length = uLong(compressed.count)
        _ = input.withUnsafeBytes { i in compressed.withUnsafeMutableBytes { o in
            compress2(o.bindMemory(to: Bytef.self).baseAddress, &length, i.bindMemory(to: Bytef.self).baseAddress, uLong(input.count), Z_BEST_COMPRESSION) } }
        let deflate = Array(compressed[2..<Int(length - 4)])
        let alphabet = Array("0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz-_")
        var out = ""
        var i = 0
        while i < deflate.count {
            let remaining = deflate.count - i
            let a = Int(deflate[i]), b = remaining > 1 ? Int(deflate[i + 1]) : 0, c = remaining > 2 ? Int(deflate[i + 2]) : 0
            i += 3
            for v in [a >> 2, ((a & 3) << 4) | (b >> 4), ((b & 15) << 2) | (c >> 6), c & 63].prefix(remaining + 1) { out.append(alphabet[v]) }
        }
        return out
    }
}

// MARK: Side-by-side PNG

@MainActor
func snapshot(left: String?, right: String?, to file: URL) async {
    let view = WKWebView(frame: CGRect(x: 0, y: 0, width: 1400, height: 900))
    func cell(_ svg: String?, _ title: String) -> String {
        let image = svg.map { "<img style='max-width:680px' src='data:image/svg+xml;base64,\(Data($0.utf8).base64EncodedString())'>" } ?? "<p>failed</p>"
        return "<td style='vertical-align:top;width:690px'><h3>\(title)</h3>\(image)</td>"
    }
    let html = "<html><body style='margin:8px;font:13px -apple-system;background:white'><table><tr>\(cell(left, "browser @plantuml/core"))\(cell(right, "native"))</tr></table></body></html>"
    let delegate = LoadWaiter()
    view.navigationDelegate = delegate
    await withCheckedContinuation { c in delegate.done = c; view.loadHTMLString(html, baseURL: nil) }
    try? await Task.sleep(for: .milliseconds(200))
    let height = (try? await view.evaluateJavaScript("document.body.scrollHeight")) as? Double ?? 900
    view.frame.size.height = min(max(height + 16, 200), 4000)
    try? await Task.sleep(for: .milliseconds(100))
    let configuration = WKSnapshotConfiguration()
    if let image = try? await view.takeSnapshot(configuration: configuration),
       let tiff = image.tiffRepresentation, let png = NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:]) {
        try? png.write(to: file)
    }
}

final class LoadWaiter: NSObject, WKNavigationDelegate {
    var done: CheckedContinuation<Void, Never>?
    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) { done?.resume(); done = nil }
}

func sanitizerVerdict(_ svg: String?) -> String {
    guard let svg else { return "-" }
    do {
        let clean = try SVGSanitizer.sanitize(svg)
        return "pass (\(clean.utf8.count * 100 / max(svg.utf8.count, 1))%)"
    } catch {
        return "FAIL: \(error.localizedDescription)"
    }
}

// MARK: Main

@MainActor
func run() async throws {
    let args = CommandLine.arguments
    let webDir = URL(fileURLWithPath: args[1]), casesFile = args[2], examples = args[3]
    let out = URL(fileURLWithPath: args[4]), native = args[5]
    for sub in ["browser", "native", "compare"] { try FileManager.default.createDirectory(at: out.appendingPathComponent(sub), withIntermediateDirectories: true) }
    var cases = markdownFences(try String(contentsOfFile: examples, encoding: .utf8), prefix: "example-md")
    cases += parseCases(try String(contentsOfFile: casesFile, encoding: .utf8))

    var report = ""
    func log(_ line: String) { print(line); report += line + "\n" }

    // Browser: cold = page load to first SVG; warm = second render of the same source.
    let engine = BrowserEngine(folder: webDir)
    let pageStart = ContinuousClock.now
    try await engine.load()
    let pageMs = ms(since: pageStart)
    let pid = engine.contentPID
    let memAfterLoad = footprintMB(pid)
    var browser: [String: Result] = [:]
    var browserSVG: [String: String] = [:]
    var firstRenderMs = 0.0
    for (index, c) in cases.enumerated() {
        var r = Result()
        let requestsBefore = engine.handler.requests.count
        let first = try await engine.render(c.source)
        r.coldMs = first.ms
        if index == 0 { firstRenderMs = first.ms }
        let second = try await engine.render(c.source)
        r.warmMs = second.ms
        r.violations = Array(Set(first.violations + second.violations)).sorted() + engine.handler.requests.dropFirst(requestsBefore).map { "loaded \($0)" }
        if let svg = first.svg {
            r.ok = true; r.bytes = svg.utf8.count; browserSVG[c.name] = svg
            try svg.write(to: out.appendingPathComponent("browser/\(c.name).svg"), atomically: true, encoding: .utf8)
            r.sanitized = sanitizerVerdict(svg)
        }
        r.error = first.error ?? ""
        // The browser build delivers errors as an ordinary SVG error image
        // through the success callback. Its only marker is this text.
        if let svg = first.svg, let marker = svg.range(of: "[From textarea (line ") {
            r.ok = false
            let text = svg[marker.lowerBound...].replacingOccurrences(of: "<[^>]*>", with: " ", options: .regularExpression)
                .components(separatedBy: .whitespacesAndNewlines).filter { !$0.isEmpty }.joined(separator: " ")
            r.error = "error image: " + text.prefix(110)
        }
        r.memMB = footprintMB(pid)
        browser[c.name] = r
    }
    let dark = try await engine.render(cases[0].source, dark: true)
    if let svg = dark.svg { try svg.write(to: out.appendingPathComponent("browser/\(cases[0].name)-dark.svg"), atomically: true, encoding: .utf8) }
    let memAfterAll = footprintMB(pid)
    // A tight loop of warm renders, to see whether memory grows.
    let loopStart = ContinuousClock.now
    for _ in 0..<50 { _ = try await engine.render(cases[0].source) }
    let loopMs = ms(since: loopStart) / 50
    let memAfterLoop = footprintMB(pid)
    let blocked = engine.blockedNavigations

    // Native: cold = process start to first SVG; then the same per-diagram cold/warm pair.
    let server = NativeEngine()
    let nativeStart = ContinuousClock.now
    try await server.start(executable: native)
    let nativeStartMs = ms(since: nativeStart)
    var nativeResults: [String: Result] = [:]
    var nativeSVG: [String: String] = [:]
    for c in cases {
        var r = Result()
        let t0 = ContinuousClock.now
        let first = try await server.render(c.source)
        r.coldMs = ms(since: t0)
        let t1 = ContinuousClock.now
        _ = try await server.render(c.source)
        r.warmMs = ms(since: t1)
        if let svg = first.svg, first.error == nil {
            r.ok = true; r.bytes = svg.utf8.count; nativeSVG[c.name] = svg
        }
        if let svg = first.svg { try svg.write(to: out.appendingPathComponent("native/\(c.name).svg"), atomically: true, encoding: .utf8) }
        r.error = first.error ?? ""
        r.sanitized = sanitizerVerdict(first.error == nil ? first.svg : nil)
        nativeResults[c.name] = r
    }
    let nativeMem = footprintMB(server.process.processIdentifier)
    server.stop()

    for c in cases {
        await snapshot(left: browserSVG[c.name], right: nativeSVG[c.name], to: out.appendingPathComponent("compare/\(c.name).png"))
    }

    log("page load to module ready: \(Int(pageMs)) ms; first render after load: \(Int(firstRenderMs)) ms")
    log("web content pid \(pid): footprint after load \(Int(memAfterLoad)) MB, after all cases \(Int(memAfterAll)) MB, after 50 more renders \(Int(memAfterLoop)) MB; warm loop avg \(String(format: "%.1f", loopMs)) ms")
    log("native server start to ready: \(Int(nativeStartMs)) ms; footprint after all cases \(Int(nativeMem)) MB")
    log("blocked navigations: \(blocked)")
    log("scheme requests: \(engine.handler.requests)")
    log("dark render ok: \(dark.svg != nil)")
    log("")
    log("| case | browser | b cold ms | b warm ms | b sanitizer | b mem MB | native | n cold ms | n warm ms | n sanitizer | browser error / CSP |")
    log("|---|---|---|---|---|---|---|---|---|---|---|")
    for c in cases {
        let b = browser[c.name]!, n = nativeResults[c.name]!
        let note = ([b.error.prefix(120).replacingOccurrences(of: "\n", with: " ").replacingOccurrences(of: "|", with: "/")] + b.violations).filter { !$0.isEmpty }.joined(separator: "; ")
        log("| \(c.name) | \(b.ok ? "ok" : "fail") | \(Int(b.coldMs)) | \(Int(b.warmMs)) | \(b.sanitized) | \(Int(b.memMB)) | \(n.ok ? "ok" : "fail: \(n.error.prefix(60).replacingOccurrences(of: "\n", with: " "))") | \(Int(n.coldMs)) | \(Int(n.warmMs)) | \(n.sanitized) | \(note) |")
    }
    try report.write(to: out.appendingPathComponent("report.md"), atomically: true, encoding: .utf8)
}

let app = NSApplication.shared
app.setActivationPolicy(.prohibited)
Task { @MainActor in
    do { try await run(); exit(0) } catch { print("spike failed: \(error)"); exit(1) }
}
app.run()
