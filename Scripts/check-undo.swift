// Checks undo and redo in the editors. It loads the bundled editor page in a
// WKWebView, as the app does, types, sends ⌘Z and ⇧⌘Z and calls the page's
// undo and redo, as the Edit menu does. It reads the text back and the reports
// the app gets: the edited text, whether it was an undo or redo, and the state
// of the Edit menu's Undo and Redo items.
//
// Run it from the repository root with `swift Scripts/check-undo.swift`.
// It opens a window off the screen for a few seconds and does not take the
// keyboard focus from other apps.
import AppKit
import WebKit

setbuf(stdout, nil)
let page = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
    .appendingPathComponent("Sources/DiagramStudioCore/Resources/Milkdown/index.html")
guard FileManager.default.fileExists(atPath: page.path) else {
    print("Run this script from the repository root.")
    exit(1)
}

/// Keeps the last report of each kind that the page sent to the app.
final class Reports: NSObject, WKScriptMessageHandler {
    var last: [String: Any] = [:]

    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        last[message.name] = message.body
    }
}

let app = NSApplication.shared
app.setActivationPolicy(.accessory)
let reports = Reports()
let configuration = WKWebViewConfiguration()
for name in ["undoState", "markdownChanged", "diagramSourceChanged"] {
    configuration.userContentController.add(reports, name: name)
}
/// A borderless window that can still become key, so it gets the key events.
/// It sits far off the screen, so it never covers the user's apps.
final class OffscreenWindow: NSWindow {
    override var canBecomeKey: Bool { true }
}
let window = OffscreenWindow(contentRect: NSRect(x: -10_000, y: -10_000, width: 700, height: 500), styleMask: [.borderless], backing: .buffered, defer: false)
let webView = WKWebView(frame: window.contentView!.bounds, configuration: configuration)
window.contentView!.addSubview(webView)
// The app never activates, and the window is ordered in off the screen.
window.orderFrontRegardless()
window.makeKey()

func spin(_ seconds: Double) { RunLoop.main.run(until: Date().addingTimeInterval(seconds)) }

func js(_ script: String) -> Any? {
    var result: Any?
    var done = false
    webView.callAsyncJavaScript(script, arguments: [:], in: nil, in: .page) { outcome in
        if case .success(let value) = outcome { result = value } else { result = "\(outcome)" }
        done = true
    }
    while !done { spin(0.01) }
    return result
}

func json(_ value: String) -> String { String(data: try! JSONEncoder().encode(value), encoding: .utf8)! }

/// The diagram source editor ("code") or the Markdown editor ("markdown").
var mode = "code"

func load(_ editor: String) {
    mode = editor
    reports.last = [:]
    let url = editor == "code" ? URL(string: page.absoluteString + "?sourceEditor=1")! : page
    webView.loadFileURL(url, allowingReadAccessTo: page.deletingLastPathComponent())
    spin(0.3)
    for _ in 0..<300 where (js("return window.diagramStudio?.ready === true") as? Bool) != true { spin(0.05) }
    window.makeFirstResponder(webView)
}

/// Sends a key such as "a", "cmd+z" or "shift+cmd+z". A key with ⌘ goes
/// first to the page, as the app's window sends it.
func press(_ combination: String) {
    let parts = combination.split(separator: "+").map(String.init)
    var flags: NSEvent.ModifierFlags = []
    if parts.contains("cmd") { flags.insert(.command) }
    if parts.contains("shift") { flags.insert(.shift) }
    let key = parts.last!
    let keyCodes: [String: UInt16] = ["a": 0, "b": 11, "c": 8, "z": 6]
    for type in [NSEvent.EventType.keyDown, .keyUp] {
        let event = NSEvent.keyEvent(with: type, location: .zero, modifierFlags: flags, timestamp: ProcessInfo.processInfo.systemUptime,
                                     windowNumber: window.windowNumber, context: nil, characters: key,
                                     charactersIgnoringModifiers: key, isARepeat: false, keyCode: keyCodes[key] ?? 0)!
        if type == .keyDown, flags.contains(.command), window.performKeyEquivalent(with: event) { continue }
        window.sendEvent(event)
    }
    spin(0.1)
}

/// Loads text as the app does after opening, reverting or reloading a file,
/// and puts the cursor at its end.
func open(_ text: String) {
    reports.last["markdownChanged"] = ["markdown": text]
    if mode == "code" {
        _ = js("window.diagramStudio.setSourceEditor({index: 1, source: \(json(text)), language: 'plantuml'})")
        spin(0.2)
        _ = js("const view = document.querySelector('.cm-content').cmTile.root.view; view.focus(); view.dispatch({selection: {anchor: view.state.doc.length}})")
    } else {
        _ = js("window.diagramStudio.setMarkdown(\(json(text)), true)")
        spin(0.2)
        _ = js("const root = document.querySelector('.ProseMirror'); root.focus(); const text = root.querySelector('p').firstChild; getSelection().collapse(text, text.length)")
    }
    spin(0.3)
}

/// Selects characters of the first line or paragraph.
func select(_ from: Int, _ to: Int) {
    if mode == "code" {
        _ = js("const view = document.querySelector('.cm-content').cmTile.root.view; view.focus(); view.dispatch({selection: {anchor: \(from), head: \(to)}})")
    } else {
        _ = js("const root = document.querySelector('.ProseMirror'); root.focus(); const text = root.querySelector('p').firstChild; getSelection().setBaseAndExtent(text, \(from), text, \(to))")
    }
    spin(0.2)
}

/// Sends a paste or cut event with its own data to the editor, as WebKit
/// does for Edit > Paste and Edit > Cut, without the general pasteboard.
func clipboard(_ type: String, _ text: String = "") {
    let target = mode == "code" ? ".cm-content" : ".ProseMirror"
    _ = js("""
    const data = new DataTransfer(); data.setData('text/plain', \(json(text)));
    document.querySelector('\(target)').dispatchEvent(new ClipboardEvent('\(type)', { clipboardData: data, bubbles: true, cancelable: true }));
    """)
    spin(0.2)
}

/// The editor's text. The Markdown editor's text is what it last reported,
/// or the opened text. It reports changes after a short delay.
var text: String {
    if mode == "code" { return js("return document.querySelector('.cm-content').cmTile.root.view.state.doc.toString()") as? String ?? "?" }
    spin(0.4)
    return ((reports.last["markdownChanged"] as? [String: Any])?["markdown"] as? String ?? "?").trimmingCharacters(in: .whitespacesAndNewlines)
}

var wasUndoOrRedo: Bool {
    let change = reports.last[mode == "code" ? "diagramSourceChanged" : "markdownChanged"] as? [String: Any]
    return change?["isUndoOrRedo"] as? Bool ?? false
}

/// The Edit menu's Undo and Redo titles, or "-" for a disabled item.
var menu: String {
    let state = reports.last["undoState"] as? [String: Any] ?? [:]
    func title(_ verb: String, _ enabled: String, _ name: String) -> String {
        guard state[enabled] as? Bool == true else { return "-" }
        let name = state[name] as? String ?? ""
        return name.isEmpty ? verb : "\(verb) \(name)"
    }
    return "\(title("Undo", "canUndo", "undoName")) / \(title("Redo", "canRedo", "redoName"))"
}

var failures = 0
var count = 0
func check(_ name: String, _ actual: String, _ expected: String) {
    count += 1
    if actual != expected { failures += 1 }
    print("\(actual == expected ? "ok  " : "FAIL") \(mode) \(name)\(actual == expected ? "" : ": \(actual), expected \(expected)")")
}

for editor in ["code", "markdown"] {
    load(editor)
    open("hello")
    check("an opened file has no undo steps", menu, "- / -")
    press("cmd+z")
    check("⌘Z after opening keeps the text", text, "hello")

    press("a"); press("b"); spin(0.7); press("c")
    check("typing reaches the app", text, "helloabc")
    check("typing after a pause is a new step", menu, "Undo Typing / -")
    press("cmd+z")
    check("⌘Z undoes the last step", text, "helloab")
    check("an undo is reported as one", "\(wasUndoOrRedo)", "true")
    _ = js("window.diagramStudio.undo()")
    check("Edit > Undo undoes the step before", text, "hello")
    check("the menu follows the history", menu, "- / Redo Typing")
    press("shift+cmd+z")
    check("⇧⌘Z redoes", text, "helloab")
    _ = js("window.diagramStudio.redo()")
    check("Edit > Redo redoes", text, "helloabc")
    check("a redo is reported as an undo or redo", "\(wasUndoOrRedo)", "true")

    open("helloabc")
    check("opening the same text again starts a new history", menu, "- / -")
    press("cmd+z")
    check("⌘Z after reopening keeps the text", text, "helloabc")

    // Named steps. The paste and the cut come as DOM events with their own
    // data, so the check does not touch the user's clipboard.
    open("hello")
    press("a")
    clipboard("paste", "P")
    check("a paste right after typing is named Paste", menu, "Undo Paste / -")
    press("c")
    check("typing after a paste is named Typing", menu, "Undo Typing / -")
    press("cmd+z")
    check("⌘Z undoes only the typing after the paste", text, "helloaP")
    check("the paste is the step before", menu, "Undo Paste / Redo Typing")
    press("cmd+z")
    check("⌘Z then undoes the paste", text, "helloa")
    select(1, 3)
    clipboard("cut")
    check("a cut is named Cut", menu, "Undo Cut / -")
    select(0, 1)
    NSApp.sendAction(NSSelectorFromString("delete:"), to: webView, from: nil)
    spin(0.2)
    check("Edit > Delete is named Delete", text, "loa")
    check("Edit > Delete is named Delete", menu, "Undo Delete / -")
    if editor == "markdown" {
        select(0, 2)
        press("cmd+b")
        check("⌘B on a selection is named Bold", menu, "Undo Bold / -")
        _ = js("window.diagramStudio.command('italic')")
        spin(0.2)
        check("the toolbar's Italic is named Italic", menu, "Undo Italic / -")
    }
}

// Diagram inspector changes reach the Markdown editor one by one. A visit to
// a diagram is one step there.
open("intro\n\n```plantuml\nA\n```")
_ = js("window.diagramStudio.setDiagramSource(0, 'AB', 1)")
_ = js("window.diagramStudio.setDiagramSource(0, 'ABC', 1)")
spin(0.1)
_ = js("window.diagramStudio.setDiagramSource(0, 'ABCD', 1)")
check("a visit to a diagram is named", menu, "Undo Diagram Change / -")
_ = js("window.diagramStudio.setDiagramSource(0, 'X', 2)")
_ = js("window.diagramStudio.undo()")
check("undo returns to the end of the previous visit", text, "intro\n\n```plantuml\nABCD\n```")
_ = js("window.diagramStudio.undo()")
check("undo removes all changes of a visit", text, "intro\n\n```plantuml\nA\n```")

print(failures == 0 ? "All \(count) checks passed." : "\(failures) of \(count) checks failed.")
exit(failures == 0 ? 0 : 1)
