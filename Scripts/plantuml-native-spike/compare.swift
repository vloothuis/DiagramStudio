// Spike: draws the SVGs of two engines side by side into PNGs, with an
// offscreen WKWebView. No window is shown.
// Usage: swiftc -O compare.swift -o compare && ./compare <left dir> <right dir> <out dir> <left title> <right title> name...
import AppKit
import WebKit

final class LoadWaiter: NSObject, WKNavigationDelegate {
    var done: CheckedContinuation<Void, Never>?
    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) { done?.resume(); done = nil }
}

@MainActor
func snapshot(_ left: String?, _ right: String?, titles: (String, String), to file: URL) async {
    let view = WKWebView(frame: CGRect(x: 0, y: 0, width: 1400, height: 900))
    func cell(_ svg: String?, _ title: String) -> String {
        let image = svg.map { "<img style='max-width:680px' src='data:image/svg+xml;base64,\(Data($0.utf8).base64EncodedString())'>" } ?? "<p>missing</p>"
        return "<td style='vertical-align:top;width:690px'><h3>\(title)</h3>\(image)</td>"
    }
    let html = "<html><body style='margin:8px;font:13px -apple-system;background:white'><table><tr>\(cell(left, titles.0))\(cell(right, titles.1))</tr></table></body></html>"
    let waiter = LoadWaiter()
    view.navigationDelegate = waiter
    await withCheckedContinuation { waiter.done = $0; view.loadHTMLString(html, baseURL: nil) }
    try? await Task.sleep(for: .milliseconds(300))
    let height = (try? await view.evaluateJavaScript("document.body.scrollHeight")) as? Double ?? 900
    view.frame.size.height = min(max(height + 16, 200), 3000)
    try? await Task.sleep(for: .milliseconds(100))
    if let image = try? await view.takeSnapshot(configuration: WKSnapshotConfiguration()),
       let tiff = image.tiffRepresentation, let png = NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:]) {
        try? png.write(to: file)
    }
}

let app = NSApplication.shared
app.setActivationPolicy(.prohibited)
Task { @MainActor in
    let a = CommandLine.arguments
    let left = URL(fileURLWithPath: a[1]), right = URL(fileURLWithPath: a[2]), out = URL(fileURLWithPath: a[3])
    try? FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
    for name in a.dropFirst(6) {
        let l = try? String(contentsOf: left.appendingPathComponent("\(name).svg"), encoding: .utf8)
        let r = try? String(contentsOf: right.appendingPathComponent("\(name).svg"), encoding: .utf8)
        await snapshot(l, r, titles: (a[4], a[5]), to: out.appendingPathComponent("\(name).png"))
        print("wrote \(name).png")
    }
    exit(0)
}
app.run()
