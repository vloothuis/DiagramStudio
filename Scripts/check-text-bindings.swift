// Checks that the editors handle text like Cocoa text views. It loads the
// bundled editor page in a WKWebView, as the app does, sends key events and
// reads the text and cursor back. It covers the Emacs-style keys, the Option
// and Command arrow and delete keys, and smart quotes and dashes, which must
// apply in Markdown text but not in code or the diagram source editor. It
// also checks the typing style of ⌘B and ⌘I, Use Selection for Find (⌘E),
// that the Services menu gets the selected text, and that Check Spelling
// While Typing is on.
//
// Run it from the repository root with `swift Scripts/check-text-bindings.swift`.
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

// Smart quotes and dashes follow the system setting. Turn them on for this
// process only, so the check does not depend on the setting.
UserDefaults.standard.setVolatileDomain([
    "WebAutomaticQuoteSubstitutionEnabled": true,
    "WebAutomaticDashSubstitutionEnabled": true,
], forName: UserDefaults.argumentDomain)
// As the app does, turn on Check Spelling While Typing unless the user turned
// it off. WebKit reads this key and shows it in Edit > Spelling and Grammar.
UserDefaults.standard.register(defaults: ["WebContinuousSpellCheckingEnabled": true])

let app = NSApplication.shared
app.setActivationPolicy(.accessory)
/// A borderless window that can still become key, so it gets the key events.
/// It sits far off the screen, so it never covers the user's apps.
final class OffscreenWindow: NSWindow {
    override var canBecomeKey: Bool { true }
}
let window = OffscreenWindow(contentRect: NSRect(x: -10_000, y: -10_000, width: 700, height: 500), styleMask: [.borderless], backing: .buffered, defer: false)
let webView = WKWebView(frame: window.contentView!.bounds, configuration: WKWebViewConfiguration())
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
    let url = editor == "code" ? URL(string: page.absoluteString + "?sourceEditor=1")! : page
    webView.loadFileURL(url, allowingReadAccessTo: page.deletingLastPathComponent())
    spin(0.3)
    for _ in 0..<300 where (js("return window.diagramStudio?.ready === true") as? Bool) != true { spin(0.05) }
    window.makeFirstResponder(webView)
}

var keyCodes: [String: UInt16] = ["a": 0, "b": 11, "d": 2, "e": 14, "f": 3, "h": 4, "k": 40, "n": 45, "o": 31, "p": 35, "t": 17, "y": 16,
                                  "left": 123, "right": 124, "down": 125, "up": 126, "backspace": 51, "delete": 117]
let functionKeys: [String: Int] = ["left": NSLeftArrowFunctionKey, "right": NSRightArrowFunctionKey, "down": NSDownArrowFunctionKey,
                                   "up": NSUpArrowFunctionKey, "delete": NSDeleteFunctionKey]

/// Sends a key such as "x", "ctrl+k", "alt+left" or "cmd+backspace".
func press(_ combination: String) {
    let parts = combination.count > 1 ? combination.split(separator: "+").map(String.init) : [combination]
    var flags: NSEvent.ModifierFlags = []
    for part in parts.dropLast() {
        switch part {
        case "ctrl": flags.insert(.control)
        case "alt": flags.insert(.option)
        case "cmd": flags.insert(.command)
        default: break
        }
    }
    let key = parts.last!
    var characters = key
    if let function = functionKeys[key] {
        characters = String(UnicodeScalar(UInt16(function))!)
        flags.insert(key == "delete" ? .function : [.function, .numericPad])
    } else if key == "backspace" {
        characters = "\u{7f}"
    }
    let typed = flags.contains(.control) ? String(UnicodeScalar(key.unicodeScalars.first!.value - 96)!) : characters
    for type in [NSEvent.EventType.keyDown, .keyUp] {
        window.sendEvent(NSEvent.keyEvent(with: type, location: .zero, modifierFlags: flags, timestamp: ProcessInfo.processInfo.systemUptime,
                                          windowNumber: window.windowNumber, context: nil, characters: typed,
                                          charactersIgnoringModifiers: characters, isARepeat: false, keyCode: keyCodes[key] ?? 0)!)
    }
    spin(0.1)
}

/// Fills the editor and puts the cursor at an offset in a line. Markdown
/// lines are blocks; `selector` picks the elements that count as lines.
func setUp(_ lines: [String], line: Int, offset: Int, selector: String = "p") {
    if mode == "code" {
        _ = js("window.diagramStudio.setSourceEditor({index: \(Int.random(in: 1...1_000_000)), source: \(json(lines.joined(separator: "\n"))), language: 'plantuml'})")
        spin(0.2)
        _ = js("const view = document.querySelector('.cm-content').cmTile.root.view; view.focus(); view.dispatch({selection: {anchor: view.state.doc.line(\(line + 1)).from + \(offset)}})")
    } else {
        _ = js("window.diagramStudio.setMarkdown(\(json(lines.joined(separator: "\n\n"))))")
        spin(0.2)
        _ = js("""
        const root = document.querySelector('.ProseMirror'); root.focus();
        const element = root.querySelectorAll('\(selector)')[\(line)];
        const walker = document.createTreeWalker(element, NodeFilter.SHOW_TEXT); let node, left = \(offset);
        while ((node = walker.nextNode())) { if (left <= node.length) break; left -= node.length }
        if (node) getSelection().collapse(node, left); else getSelection().collapse(element, 0);
        """)
    }
    // New text gets a new editor state, which needs a moment before it takes keys.
    spin(0.3)
}

/// The lines joined with " / ", with | at the cursor.
func snapshot(selector: String = "p") -> String {
    if mode == "code" {
        return js("const view = document.querySelector('.cm-content').cmTile.root.view; const head = view.state.selection.main.head; const doc = view.state.doc.toString(); return (doc.slice(0, head) + '|' + doc.slice(head)).split('\\n').join(' / ')") as? String ?? "?"
    }
    return js("""
    const selection = getSelection();
    const text = node => {
      if (node.nodeType === Node.TEXT_NODE) return node === selection.focusNode ? node.data.slice(0, selection.focusOffset) + '|' + node.data.slice(selection.focusOffset) : node.data;
      const children = [...node.childNodes].map(text);
      if (node === selection.focusNode) children.splice(selection.focusOffset, 0, '|');
      return children.join('');
    };
    return [...document.querySelectorAll('.ProseMirror \(selector)')].map(text).join(' / ');
    """) as? String ?? "?"
}

struct Check {
    let name: String
    let lines: [String]
    var line = 0
    let offset: Int
    let keys: [String]
    let expected: String
    var selector = "p"
    var editors = ["code", "markdown"]
}

let typedQuotes = #""hi" a--b"#.map(String.init)
let checks = [
    Check(name: "⌃A moves to the line start", lines: ["hello world", "second"], offset: 5, keys: ["ctrl+a"], expected: "|hello world / second"),
    Check(name: "⌃E moves to the line end", lines: ["hello world", "second"], offset: 5, keys: ["ctrl+e"], expected: "hello world| / second"),
    Check(name: "⌃B moves back", lines: ["hello"], offset: 3, keys: ["ctrl+b"], expected: "he|llo"),
    Check(name: "⌃F moves forward", lines: ["hello"], offset: 3, keys: ["ctrl+f"], expected: "hell|o"),
    Check(name: "⌃N moves down", lines: ["hello", "hello"], offset: 2, keys: ["ctrl+n"], expected: "hello / he|llo"),
    Check(name: "⌃P moves up", lines: ["hello", "hello"], line: 1, offset: 2, keys: ["ctrl+p"], expected: "he|llo / hello"),
    Check(name: "⌃K kills to the line end", lines: ["hello world", "second"], offset: 5, keys: ["ctrl+k"], expected: "hello| / second"),
    Check(name: "⌃Y yanks", lines: ["hello world", "second"], offset: 5, keys: ["ctrl+k", "ctrl+a", "ctrl+y"], expected: " world|hello / second"),
    Check(name: "⌃K in a row and ⌃Y", lines: ["ab cd", "ef"], offset: 2, keys: ["ctrl+k", "ctrl+k", "ctrl+k", "ctrl+y"], expected: "ab cd / ef|"),
    Check(name: "⌃D deletes forward", lines: ["hello"], offset: 2, keys: ["ctrl+d"], expected: "he|lo"),
    Check(name: "⌃H deletes back", lines: ["hello"], offset: 2, keys: ["ctrl+h"], expected: "h|llo"),
    Check(name: "⌃T transposes", lines: ["hello"], offset: 2, keys: ["ctrl+t"], expected: "hle|lo"),
    Check(name: "⌃O opens a line", lines: ["hello"], offset: 2, keys: ["ctrl+o"], expected: "he| / llo"),
    Check(name: "⌥← moves a word left", lines: ["one two three"], offset: 9, keys: ["alt+left"], expected: "one two |three"),
    Check(name: "⌥→ moves a word right", lines: ["one two three"], offset: 5, keys: ["alt+right"], expected: "one two| three"),
    Check(name: "⌘← moves to the line start", lines: ["one two three"], offset: 5, keys: ["cmd+left"], expected: "|one two three"),
    Check(name: "⌘→ moves to the line end", lines: ["one two three"], offset: 5, keys: ["cmd+right"], expected: "one two three|"),
    Check(name: "⌘↑ moves to the start", lines: ["one", "two"], line: 1, offset: 2, keys: ["cmd+up"], expected: "|one / two"),
    Check(name: "⌘↓ moves to the end", lines: ["one", "two"], offset: 2, keys: ["cmd+down"], expected: "one / two|"),
    Check(name: "⌥⌫ deletes a word back", lines: ["one two three"], offset: 7, keys: ["alt+backspace"], expected: "one | three"),
    Check(name: "⌥⌦ deletes a word forward", lines: ["one two three"], offset: 4, keys: ["alt+delete"], expected: "one | three"),
    Check(name: "⌘⌫ deletes to the line start", lines: ["one two three"], offset: 7, keys: ["cmd+backspace"], expected: "| three"),
    Check(name: "Smart quotes and dashes in text", lines: ["x y"], offset: 2, keys: typedQuotes, expected: "x “hi” a—b|y", editors: ["markdown"]),
    Check(name: "No smart quotes in code", lines: ["x"], offset: 1, keys: typedQuotes, expected: #"x"hi" a--b|"#, editors: ["code"]),
    Check(name: "No smart quotes in a code block", lines: ["```\nxy\n```"], offset: 1, keys: typedQuotes, expected: #"x"hi" a--b|y"#, selector: "pre", editors: ["markdown"]),
    Check(name: "No smart quotes in inline code", lines: ["a `xy` b"], offset: 1, keys: typedQuotes, expected: #"x"hi" a--b|y"#, selector: "code", editors: ["markdown"]),
]

var failures = 0
var count = 0
for editor in ["code", "markdown"] {
    load(editor)
    for check in checks where check.editors.contains(editor) {
        setUp(check.lines, line: check.line, offset: check.offset, selector: check.selector)
        check.keys.forEach(press)
        spin(0.2)
        let result = snapshot(selector: check.selector)
        count += 1
        if result != check.expected { failures += 1 }
        print("\(result == check.expected ? "ok  " : "FAIL") \(editor) \(check.name)\(result == check.expected ? "" : ": \(result), expected \(check.expected)")")
    }
}

/// Typing style: ⌘B and ⌘I with no selection format the text typed next,
/// as in TextEdit and Pages, and not the word around the cursor. The
/// formatting state that the toolbar shows must match.
func markup() -> String {
    js("return document.querySelector('.ProseMirror p').innerHTML") as? String ?? "?"
}
let styleChecks: [(name: String, keys: [String], expected: String)] = [
    ("⌘B with no selection makes the typed text bold", ["cmd+b", "X", "Y"], "hel<strong>XY</strong>lo world"),
    ("⌘B twice turns bold off again", ["cmd+b", "X", "cmd+b", "Y"], "hel<strong>X</strong>Ylo world"),
    ("⌘I with no selection makes the typed text italic", ["cmd+i", "X"], "hel<em>X</em>lo world"),
]
load("markdown")
keyCodes.merge(["i": 34, "X": 7, "Y": 16], uniquingKeysWith: { $1 })
for check in styleChecks {
    setUp(["hello world"], line: 0, offset: 3)
    check.keys.forEach(press)
    spin(0.2)
    let result = markup()
    count += 1
    if result != check.expected { failures += 1 }
    print("\(result == check.expected ? "ok  " : "FAIL") markdown \(check.name)\(result == check.expected ? "" : ": \(result), expected \(check.expected)")")
}

/// ⌘E is Use Selection for Find. The page handles it itself, so it works
/// without the app's menu, as here: the find field gets the selection.
func useSelectionForFind(_ editor: String) -> String {
    load(editor)
    if editor == "code" {
        _ = js("window.diagramStudio.setSourceEditor({index: 1, source: 'hello world', language: 'plantuml'})")
        spin(0.2)
        _ = js("const view = document.querySelector('.cm-content').cmTile.root.view; view.focus(); view.dispatch({selection: {anchor: 6, head: 11}})")
    } else {
        _ = js("window.diagramStudio.setMarkdown('hello world')")
        spin(0.2)
        _ = js("""
        const root = document.querySelector('.ProseMirror'); root.focus();
        const text = root.querySelector('p').firstChild; getSelection().setBaseAndExtent(text, 6, text, 11);
        """)
    }
    spin(0.3)
    _ = js("window.diagramStudio.find('show')")
    spin(0.2)
    _ = js(editor == "code" ? "document.querySelector('.cm-content').focus()" : "document.querySelector('.ProseMirror').focus()")
    press("cmd+e")
    spin(0.2)
    return js("return document.querySelector('.find-bar input')?.value ?? 'no find bar'") as? String ?? "?"
}
for editor in ["code", "markdown"] {
    let result = useSelectionForFind(editor)
    count += 1
    if result != "world" { failures += 1 }
    print("\(result == "world" ? "ok  " : "FAIL") \(editor) ⌘E puts the selection in the find field\(result == "world" ? "" : ": \(result)")")
}

/// The Services menu asks the view with the keyboard focus for the selected
/// text, as AppKit does for each service that takes text, and reads it from
/// a private pasteboard. Look Up and Speech read the selection in the same way.
func selectionForServices(_ editor: String) -> String {
    load(editor)
    if editor == "code" {
        _ = js("window.diagramStudio.setSourceEditor({index: 1, source: 'hello world', language: 'plantuml'})")
        spin(0.2)
        _ = js("const view = document.querySelector('.cm-content').cmTile.root.view; view.focus(); view.dispatch({selection: {anchor: 6, head: 11}})")
    } else {
        _ = js("window.diagramStudio.setMarkdown('hello world')")
        spin(0.2)
        _ = js("""
        const root = document.querySelector('.ProseMirror'); root.focus();
        const text = root.querySelector('p').firstChild; getSelection().setBaseAndExtent(text, 6, text, 11);
        """)
    }
    spin(0.3)
    // WebKit offers text under the older name of the plain text type, which
    // AppKit matches with services that take `public.utf8-plain-text`.
    let text = NSPasteboard.PasteboardType("NSStringPboardType")
    // WebKit learns of the selection from the page a moment later.
    var found: Any?
    for _ in 0..<40 {
        found = webView.validRequestor(forSendType: text, returnType: text)
        if found != nil { break }
        spin(0.05)
    }
    // WKWebView has the requestor's methods without declaring the protocol.
    guard let requestor = found as AnyObject? else { return "no requestor" }
    let pasteboard = NSPasteboard(name: NSPasteboard.Name("DiagramStudio.check-text-bindings.services"))
    defer { pasteboard.releaseGlobally() }
    pasteboard.clearContents()
    guard requestor.writeSelection?(to: pasteboard, types: [text]) == true else { return "nothing written" }
    return pasteboard.string(forType: .string) ?? "no text"
}
for editor in ["code", "markdown"] {
    let result = selectionForServices(editor)
    count += 1
    if result != "world" { failures += 1 }
    print("\(result == "world" ? "ok  " : "FAIL") \(editor) Services get the selection\(result == "world" ? "" : ": \(result)")")
}

let spellingItem = NSMenuItem(title: "", action: NSSelectorFromString("toggleContinuousSpellChecking:"), keyEquivalent: "")
let spellingAvailable = webView.validateUserInterfaceItem(spellingItem)
count += 1
if !spellingAvailable || spellingItem.state != .on { failures += 1 }
print("\(spellingAvailable && spellingItem.state == .on ? "ok  " : "FAIL") Check Spelling While Typing is on")

print(failures == 0 ? "All \(count) checks passed." : "\(failures) of \(count) checks failed.")
exit(failures == 0 ? 0 : 1)
