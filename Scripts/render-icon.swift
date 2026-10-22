// Renders an SVG into PNG files of the given sizes, for the app icon.
// WebKit draws the SVG offscreen, so every size comes from the vector
// source. The app never activates and shows no window.
//
// Usage: render-icon <svg> <png> <size> [<png> <size> ...]
// build-app.sh compiles it with swiftc and runs it.
import AppKit
import WebKit

setbuf(stdout, nil)
let arguments = Array(CommandLine.arguments.dropFirst())
guard arguments.count >= 3, arguments.count % 2 == 1 else {
    print("Usage: render-icon <svg> <png> <size> [<png> <size> ...]")
    exit(1)
}
let svg = URL(fileURLWithPath: arguments[0])
guard let source = try? String(contentsOf: svg, encoding: .utf8) else {
    print("Cannot read \(svg.path).")
    exit(1)
}

let app = NSApplication.shared
app.setActivationPolicy(.prohibited)

/// Waits for the page to load.
final class LoadWaiter: NSObject, WKNavigationDelegate {
    var finished = false
    var failure: Error?
    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) { finished = true }
    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) { failure = error }
    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) { failure = error }
}

func spin(until condition: () -> Bool) {
    let deadline = Date().addingTimeInterval(30)
    while !condition() {
        guard Date() < deadline else {
            print("WebKit did not respond in time.")
            exit(1)
        }
        RunLoop.main.run(until: Date().addingTimeInterval(0.01))
    }
}

// The SVG's own width and height set the page size, in CSS pixels.
let canvas: CGFloat = 1024
let webView = WKWebView(frame: NSRect(x: 0, y: 0, width: canvas, height: canvas))
webView.setValue(false, forKey: "drawsBackground")
let waiter = LoadWaiter()
webView.navigationDelegate = waiter
let page = """
    <!doctype html><html><head><style>
    html, body { margin: 0; background: transparent; overflow: hidden; }
    svg { display: block; width: \(Int(canvas))px; height: \(Int(canvas))px; }
    </style></head><body>\(source)</body></html>
    """
webView.loadHTMLString(page, baseURL: svg.deletingLastPathComponent())
spin { waiter.finished || waiter.failure != nil }
if let failure = waiter.failure {
    print("Cannot load \(svg.path): \(failure.localizedDescription)")
    exit(1)
}

let sRGB = CGColorSpace(name: CGColorSpace.sRGB)!
for index in stride(from: 1, to: arguments.count, by: 2) {
    let output = URL(fileURLWithPath: arguments[index])
    guard let size = Int(arguments[index + 1]), size > 0 else {
        print("Invalid size \(arguments[index + 1]).")
        exit(1)
    }
    // WebKit draws the snapshot at the requested width times the screen's
    // scale, so ask for a width in points that gives at least `size` pixels.
    let configuration = WKSnapshotConfiguration()
    configuration.rect = webView.bounds
    configuration.snapshotWidth = NSNumber(value: Double(size))
    var snapshot: NSImage?
    var snapshotError: Error?
    webView.takeSnapshot(with: configuration) { image, error in
        snapshot = image
        snapshotError = error
    }
    spin { snapshot != nil || snapshotError != nil }
    guard let image = snapshot?.cgImage(forProposedRect: nil, context: nil, hints: nil) else {
        print("WebKit could not draw \(svg.lastPathComponent) at \(size) px.")
        exit(1)
    }
    // Scale the snapshot to the exact size, in sRGB with alpha.
    let context = CGContext(data: nil, width: size, height: size, bitsPerComponent: 8, bytesPerRow: 0,
                            space: sRGB, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    context.interpolationQuality = .high
    context.draw(image, in: CGRect(x: 0, y: 0, width: size, height: size))
    let rep = NSBitmapImageRep(cgImage: context.makeImage()!)
    guard let data = rep.representation(using: .png, properties: [:]) else {
        print("Cannot encode \(output.path).")
        exit(1)
    }
    do {
        try data.write(to: output)
    } catch {
        print("Cannot write \(output.path): \(error.localizedDescription)")
        exit(1)
    }
}
