// Spike: draws the SVGs of two or more engines side by side into PNGs, with
// an offscreen WKWebView. No window is shown. A column shows the text of
// <name>.txt, the render error, when its folder has no <name>.svg.
// Usage: swiftc -O compare.swift -o compare && ./compare <out dir> <title>=<dir>... -- name...
import AppKit
import WebKit

final class LoadWaiter: NSObject, WKNavigationDelegate {
    var done: CheckedContinuation<Void, Never>?
    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) { done?.resume(); done = nil }
}

func escaped(_ text: String) -> String {
    text.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;").replacingOccurrences(of: ">", with: "&gt;")
}

@MainActor
func snapshot(_ columns: [(title: String, svg: String?, error: String?)], to file: URL) async {
    let width = 700
    let view = WKWebView(frame: CGRect(x: 0, y: 0, width: columns.count * (width + 12) + 24, height: 900))
    func cell(_ column: (title: String, svg: String?, error: String?)) -> String {
        let body = column.svg.map { "<img style='max-width:\(width)px' src='data:image/svg+xml;base64,\(Data($0.utf8).base64EncodedString())'>" }
            ?? "<pre style='color:#b00;white-space:pre-wrap'>\(escaped(column.error ?? "missing"))</pre>"
        return "<td style='vertical-align:top;width:\(width + 10)px'><h3>\(escaped(column.title))</h3>\(body)</td>"
    }
    let html = "<html><body style='margin:8px;font:13px -apple-system;background:white'><table><tr>\(columns.map(cell).joined())</tr></table></body></html>"
    let waiter = LoadWaiter()
    view.navigationDelegate = waiter
    await withCheckedContinuation { waiter.done = $0; view.loadHTMLString(html, baseURL: nil) }
    try? await Task.sleep(for: .milliseconds(300))
    let height = (try? await view.evaluateJavaScript("document.body.scrollHeight")) as? Double ?? 900
    view.frame.size.height = min(max(height + 16, 200), 4000)
    try? await Task.sleep(for: .milliseconds(100))
    if let image = try? await view.takeSnapshot(configuration: WKSnapshotConfiguration()),
       let tiff = image.tiffRepresentation, let png = NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:]) {
        try? png.write(to: file)
    }
}

let app = NSApplication.shared
app.setActivationPolicy(.prohibited)
Task { @MainActor in
    let a = Array(CommandLine.arguments.dropFirst())
    guard let split = a.firstIndex(of: "--"), split >= 2 else {
        print("usage: compare <out dir> <title>=<dir>... -- name..."); exit(2)
    }
    let out = URL(fileURLWithPath: a[0])
    let engines = a[1..<split].map { pair -> (String, URL) in
        let parts = pair.split(separator: "=", maxSplits: 1).map(String.init)
        return (parts[0], URL(fileURLWithPath: parts.count > 1 ? parts[1] : parts[0]))
    }
    try? FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
    for name in a[(split + 1)...] {
        let columns = engines.map { title, dir in
            (title: title,
             svg: try? String(contentsOf: dir.appendingPathComponent("\(name).svg"), encoding: .utf8),
             error: try? String(contentsOf: dir.appendingPathComponent("\(name).txt"), encoding: .utf8))
        }
        await snapshot(columns, to: out.appendingPathComponent("\(name).png"))
        print("wrote \(name).png")
    }
    exit(0)
}
app.run()
