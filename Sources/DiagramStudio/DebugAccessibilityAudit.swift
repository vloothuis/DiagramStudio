#if DEBUG
import AppKit
import WebKit

/// Checks a window for problems that VoiceOver users would meet, as
/// Accessibility Inspector's audit does. The debug server's
/// `accessibility-audit` command runs it; see README.md.
///
/// The native part walks the window's accessibility tree in the app. It
/// reports elements without a role, controls without a label and images
/// without a description. SwiftUI builds its part of the tree only after an
/// assistive app such as VoiceOver has asked for it, so `prepare` first
/// makes the app behave as if one had. A web view's
/// content lives in its web content process, so the walk stops there, and a
/// script checks each page instead.
@MainActor
enum DebugAccessibilityAudit {
    /// The roles of elements that need a label, or a title, to be usable.
    private static let labelledRoles: Set<String> = [
        "AXButton", "AXCheckBox", "AXRadioButton", "AXPopUpButton", "AXMenuButton", "AXLink", "AXSlider", "AXTextField",
        "AXTextArea", "AXComboBox", "AXDisclosureTriangle", "AXImage", "AXIncrementor", "AXColorWell", "AXTabGroup",
    ]
    /// How deep the walk goes, so a loop in the tree cannot hang the app.
    private static let maximumDepth = 60

    struct Report {
        var elements = 0
        var problems: [[String: Any]] = []
        /// One line per element, indented by depth: role, label and value.
        var tree: [String] = []
        /// Whether each line of `tree` ends in the element's frame on screen.
        var frames = false
    }

    /// Makes AppKit and SwiftUI build the whole accessibility tree, as
    /// they do once VoiceOver has asked for it. AppKit keeps that fact in a
    /// private flag that `NSAccessibilityReceivedRequests()` returns, so
    /// this reads the flag's address from that function's first two
    /// instructions and sets it. Returns a note when that is not possible,
    /// in which case the audit sees only AppKit's part of the tree.
    static func prepare() async -> String? {
        NSApp.perform(NSSelectorFromString("accessibilitySetValue:forAttribute:"), with: NSNumber(value: true), with: "AXEnhancedUserInterface")
        #if arch(arm64)
        guard let function = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "NSAccessibilityReceivedRequests") else {
            return "NSAccessibilityReceivedRequests is missing; SwiftUI's elements are not checked."
        }
        // ADRP x8, page; ADD x8, x8, offset.
        let instructions = function.assumingMemoryBound(to: UInt32.self)
        let adrp = instructions[0], add = instructions[1]
        guard adrp & 0x9F00_0000 == 0x9000_0000, add & 0xFFC0_0000 == 0x9100_0000 else {
            return "NSAccessibilityReceivedRequests has changed; SwiftUI's elements are not checked."
        }
        var pages = Int(((adrp >> 5) & 0x7FFFF) << 2 | ((adrp >> 29) & 3))
        if pages & (1 << 20) != 0 { pages -= 1 << 21 }
        let address = (Int(bitPattern: function) & ~0xFFF) + pages << 12 + Int((add >> 10) & 0xFFF)
        guard let flag = UnsafeMutablePointer<UInt8>(bitPattern: address) else { return "The flag's address is invalid." }
        if flag.pointee == 0 {
            flag.pointee = 1
            // SwiftUI builds its elements on the next update.
            try? await Task.sleep(for: .milliseconds(500))
        }
        return nil
        #else
        return "The audit checks SwiftUI's elements only on Apple silicon."
        #endif
    }

    /// Walks the window's accessibility tree.
    static func native(_ window: NSWindow, frames: Bool = false) -> Report {
        var report = Report()
        report.frames = frames
        var visited = Set<ObjectIdentifier>()
        walk(window, path: [], report: &report, visited: &visited)
        return report
    }

    /// The NSAccessibility method that answers each attribute.
    private static let getters = [
        "AXRole": "accessibilityRole", "AXSubrole": "accessibilitySubrole", "AXRoleDescription": "accessibilityRoleDescription",
        "AXDescription": "accessibilityLabel", "AXTitle": "accessibilityTitle", "AXValue": "accessibilityValue",
        "AXHelp": "accessibilityHelp", "AXPlaceholderValue": "accessibilityPlaceholderValue",
        "AXTitleUIElement": "accessibilityTitleUIElement", "AXChildren": "accessibilityChildren",
    ]

    /// An attribute of an element, as VoiceOver reads it. SwiftUI's
    /// elements answer only the NSAccessibility methods, and some of
    /// AppKit's only `accessibilityAttributeValue(_:)`. That method is
    /// deprecated for implementing accessibility, not for reading it.
    private static func attribute(_ element: NSObject, _ name: String) -> Any? {
        for selector in [getters[name].map(NSSelectorFromString), NSSelectorFromString("accessibilityAttributeValue:")] {
            guard let selector, element.responds(to: selector) else { continue }
            let value = selector == NSSelectorFromString("accessibilityAttributeValue:")
                ? element.perform(selector, with: name)?.takeUnretainedValue()
                : element.perform(selector)?.takeUnretainedValue()
            if let text = value as? String, text.isEmpty { continue }
            if let list = value as? [Any], list.isEmpty { continue }
            if value != nil { return value }
        }
        return nil
    }

    private static func string(_ element: NSObject, _ name: String) -> String {
        (attribute(element, name) as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    }

    private static func walk(_ object: Any, path: [String], report: inout Report, visited: inout Set<ObjectIdentifier>) {
        guard path.count < maximumDepth, let element = object as? NSObject, visited.insert(ObjectIdentifier(element)).inserted else { return }
        // System parts such as the full screen button's menu live in another
        // process, which answers VoiceOver itself.
        if NSStringFromClass(type(of: element)) == "NSAccessibilityRemoteUIElement" { return }
        let role = string(element, "AXRole")
        let name = label(of: element)
        report.elements += 1
        let summary = describe(element, role: role, name: name) + (role == "AXRow" && isSelected(element) ? " (selected)" : "")
        var line = String(repeating: "  ", count: path.count) + summary
        if report.frames, let frame = frame(of: element) {
            line += " @ \(Int(frame.minX)),\(Int(frame.minY)) \(Int(frame.width))x\(Int(frame.height))"
        }
        report.tree.append(line)
        if let problem = problem(element, role: role, name: name) {
            var entry: [String: Any] = ["problem": problem, "role": role, "path": path.joined(separator: " > ")]
            let help = string(element, "AXHelp")
            if !help.isEmpty { entry["help"] = help }
            if let frame = (element as? NSAccessibilityProtocol)?.accessibilityFrame() {
                entry["frame"] = [frame.minX, frame.minY, frame.width, frame.height].map { Int($0) }
            }
            report.problems.append(entry)
        }
        // The page's own tree is in the web content process; see `web`.
        if element is WKWebView { return }
        for child in attribute(element, "AXChildren") as? [Any] ?? [] {
            walk(child, path: path + [summary], report: &report, visited: &visited)
        }
    }

    /// The element's frame on screen. Some of AppKit's elements, such as
    /// table columns and rows, answer only the position and size attributes.
    private static func frame(of element: NSObject) -> CGRect? {
        if let element = element as? NSAccessibilityProtocol, element.responds(to: NSSelectorFromString("accessibilityFrame")) {
            return element.accessibilityFrame()
        }
        guard let position = (attribute(element, "AXPosition") as? NSValue)?.pointValue,
              let size = (attribute(element, "AXSize") as? NSValue)?.sizeValue else { return nil }
        return CGRect(origin: position, size: size)
    }

    /// Whether a row of a list, outline or table is selected.
    private static func isSelected(_ element: NSObject) -> Bool {
        if let element = element as? NSAccessibilityProtocol, element.responds(to: #selector(NSAccessibilityProtocol.isAccessibilitySelected)) {
            return element.isAccessibilitySelected()
        }
        return (attribute(element, "AXSelected") as? NSNumber)?.boolValue ?? false
    }

    /// What VoiceOver reads as the element's name: its description, its
    /// title, or the title of the element that labels it.
    private static func label(of element: NSObject) -> String {
        for name in ["AXDescription", "AXTitle"] {
            let text = string(element, name)
            if !text.isEmpty { return text }
        }
        if let titleElement = attribute(element, "AXTitleUIElement") as? NSObject, titleElement !== element {
            return string(titleElement, "AXValue").isEmpty ? string(titleElement, "AXTitle") : string(titleElement, "AXValue")
        }
        return ""
    }

    private static func describe(_ element: NSObject, role: String, name: String) -> String {
        var summary = role.isEmpty ? "(no role)" : role
        let subrole = string(element, "AXSubrole")
        if !subrole.isEmpty { summary += "/" + subrole }
        if !name.isEmpty { summary += " \"\(name)\"" }
        let value = string(element, "AXValue")
        if !value.isEmpty, value != name { summary += " = \"\(value.prefix(60))\"" }
        return summary
    }

    private static func problem(_ element: NSObject, role: String, name: String) -> String? {
        guard !role.isEmpty, role != "AXUnknown" else { return "The element has no role." }
        guard labelledRoles.contains(role), name.isEmpty else { return nil }
        // A text field may be named by its placeholder, as a search field is.
        if ["AXTextField", "AXTextArea", "AXComboBox"].contains(role), !string(element, "AXPlaceholderValue").isEmpty { return nil }
        // The window's buttons, such as the close button, are named by their subrole.
        let roleDescription = string(element, "AXRoleDescription")
        if !string(element, "AXSubrole").isEmpty, !roleDescription.isEmpty, roleDescription != NSAccessibility.Role(rawValue: role).description(with: nil) { return nil }
        return role == "AXImage" ? "The image has no description." : "The \(role) has no label."
    }

    // MARK: Web pages

    /// Checks the page in a web view: images without a text alternative,
    /// controls and editors without a name, controls inside other controls,
    /// focusable elements that VoiceOver cannot see, and unknown roles.
    /// Returns the problems, each with the element's tag, role and text.
    static let webScript = #"""
    const roles = new Set(['alert', 'application', 'article', 'banner', 'button', 'cell', 'checkbox', 'columnheader', 'combobox',
      'complementary', 'contentinfo', 'dialog', 'document', 'feed', 'figure', 'form', 'grid', 'gridcell', 'group', 'heading',
      'img', 'image', 'link', 'list', 'listbox', 'listitem', 'log', 'main', 'marquee', 'math', 'menu', 'menubar', 'menuitem',
      'menuitemcheckbox', 'menuitemradio', 'navigation', 'none', 'note', 'option', 'presentation', 'progressbar', 'radio',
      'radiogroup', 'region', 'row', 'rowgroup', 'rowheader', 'scrollbar', 'search', 'searchbox', 'separator', 'slider',
      'spinbutton', 'status', 'switch', 'tab', 'table', 'tablist', 'tabpanel', 'term', 'textbox', 'timer', 'toolbar',
      'tooltip', 'tree', 'treegrid', 'treeitem'])
    const interactive = 'a[href], button, input:not([type=hidden]), select, textarea, [contenteditable=""], [contenteditable=true], [role=button], [role=link], [role=checkbox], [role=textbox], [role=searchbox], [role=switch], [role=tab], [role=menuitem], [tabindex]'
    const problems = []
    // Hidden elements are not in the accessibility tree.
    const hidden = element => element.closest('[hidden], [aria-hidden=true]') !== null || !element.checkVisibility({ visibilityProperty: true })
    const text = element => (element.textContent || '').replace(/\s+/g, ' ').trim()
    const report = (element, problem) => problems.push({ problem, tag: element.tagName.toLowerCase(), role: element.getAttribute('role'), className: String(element.className || ''), text: text(element).slice(0, 60) })
    const labelledBy = element => (element.getAttribute('aria-labelledby') || '').split(/\s+/).map(id => id && document.getElementById(id)).filter(Boolean).map(text).join(' ').trim()
    // The accessible name of a control, roughly as WebKit computes it.
    const name = (element) => {
      const label = labelledBy(element) || (element.getAttribute('aria-label') || '').trim()
      if (label) return label
      if (element.tagName === 'INPUT' || element.tagName === 'TEXTAREA' || element.tagName === 'SELECT') {
        const wrapping = element.closest('label')
        const forLabel = element.id ? document.querySelector(`label[for="${CSS.escape(element.id)}"]`) : null
        return text(wrapping || forLabel || document.createElement('i')) || element.getAttribute('placeholder') || element.getAttribute('title') || (['button', 'submit', 'reset'].includes(element.type) ? element.value : '')
      }
      if (element.isContentEditable || ['textbox', 'searchbox'].includes(element.getAttribute('role'))) return element.getAttribute('title') || ''
      if (element.tagName === 'IMG') return element.getAttribute('alt') ?? ''
      return text(element) || [...element.querySelectorAll('img[alt]')].map(image => image.alt).join(' ') || element.getAttribute('title') || ''
    }
    if (!document.documentElement.lang) report(document.documentElement, 'The page has no language.')
    if (!document.title.trim()) report(document.documentElement, 'The page has no title.')
    for (const image of document.querySelectorAll('img')) {
      if (hidden(image) || image.getAttribute('role') === 'presentation') continue
      if (!image.hasAttribute('alt')) report(image, 'The image has no alt text.')
      else if (!image.alt.trim() && !image.closest('[role=button], button, a')) report(image, 'The image has an empty alt text but is not marked as decoration.')
    }
    // Contenteditable children of the editor are the document, not controls.
    const controls = [...document.querySelectorAll(interactive)].filter(element => !element.parentElement?.closest('[contenteditable=true], [contenteditable=""]') || element.matches('[role=button], button, input'))
    for (const element of controls) {
      if (element.closest('[aria-hidden=true]') && element.tabIndex >= 0 && !element.closest('[hidden]') && !element.disabled) report(element, 'A focusable element is hidden from VoiceOver.')
      if (hidden(element)) continue
      if (element.tabIndex > 0) report(element, 'The element has a positive tabindex, which changes the focus order.')
      if (!name(element).trim()) report(element, 'The control has no accessible name.')
      const outer = element.parentElement?.closest('button, a[href], [role=button], [role=link]')
      if (outer && !hidden(outer)) report(element, 'The control is inside another control.')
    }
    for (const element of document.querySelectorAll('[role]')) {
      for (const role of element.getAttribute('role').split(/\s+/)) if (role && !roles.has(role)) report(element, `Unknown role ${role}.`)
    }
    for (const element of document.querySelectorAll('[aria-labelledby], [aria-describedby]')) {
      for (const attribute of ['aria-labelledby', 'aria-describedby']) {
        for (const id of (element.getAttribute(attribute) || '').split(/\s+/)) if (id && !document.getElementById(id)) report(element, `${attribute} names a missing element, ${id}.`)
      }
    }
    return { title: document.title, controls: controls.filter(element => !hidden(element)).length, images: document.querySelectorAll('img').length, problems }
    """#

    /// Runs `webScript` in each web view of the window.
    static func web(_ window: NSWindow, webViews: [WKWebView], name: (WKWebView) -> String) async -> [[String: Any]] {
        var results: [[String: Any]] = []
        for view in webViews {
            var result: [String: Any] = ["editor": name(view), "label": view.accessibilityLabel() ?? NSNull()]
            do {
                if let value = try await view.callAsyncJavaScript(webScript, contentWorld: .page) as? [String: Any] {
                    result.merge(value) { current, _ in current }
                }
            } catch {
                result["error"] = "\(error)"
            }
            results.append(result)
        }
        return results
    }
}
#endif
