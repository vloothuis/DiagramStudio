import Foundation

/// A third-party component of the app or the Quick Look extension, with its
/// licence. `WebEditor/notices/build.js` collects them from the shipped web
/// bundles and writes them to `Resources/Notices/notices.json`.
package struct ThirdPartyNotice: Decodable, Hashable, Identifiable, Sendable {
    package let name: String
    /// One version, or several separated by commas when bundles use different ones.
    package let version: String
    /// An SPDX licence expression, such as `MIT` or `MPL-2.0 OR Apache-2.0`.
    package let license: String
    /// The copyright lines, or an empty string when the licence names none.
    package let copyright: String
    package let url: String
    /// The parts of the app that use the component, such as "Mermaid diagrams".
    package let usedIn: [String]
    /// The resource folders that contain the component, such as "Mermaid".
    package let folders: [String]
    /// What a licence asks to state, such as where to get the source code.
    package let note: String?
    /// False for a program that the app downloads but does not include.
    package let bundled: Bool
    /// A program outside the resources, relative to the app's Contents
    /// folder, such as `Helpers/dot`.
    package let program: String?
    /// The name of the group that ships the component, such as "Mermaid".
    package let group: String
    package let licenseText: String

    package var id: String { name }

    /// The project's web page, for a link that opens in the browser.
    package var projectURL: URL? { webURL(url) }
}

/// Components that ship together, such as Mermaid and the packages in its
/// bundle. `components.json` defines the groups, and `build.js` checks that
/// each component is in one.
package struct ThirdPartyNoticeGroup: Decodable, Hashable, Identifiable, Sendable {
    /// A licence text that one or more components of the group use. Texts
    /// that differ only in their copyright lines count as one, and the text
    /// leaves the copyright lines out.
    package struct License: Decodable, Hashable, Sendable {
        /// The SPDX names of the components that use the text, such as `MIT`.
        package let license: String
        package let components: [String]
        package let text: String
    }

    package let name: String
    package let summary: String
    /// The component that names the group, such as `mermaid`; its version
    /// and web page are the group's.
    package let main: String?
    package let url: String
    package let components: [String]
    package let licenses: [License]

    package var id: String { name }

    package var projectURL: URL? { webURL(url) }
}

private func webURL(_ string: String) -> URL? {
    guard let url = URL(string: string), url.scheme == "https" || url.scheme == "http" else { return nil }
    return url
}

/// The notices of the bundled components, with their groups.
package struct ThirdPartyCatalog: Sendable {
    package let groups: [ThirdPartyNoticeGroup]
    package let notices: [ThirdPartyNotice]
    private let byName: [String: ThirdPartyNotice]

    package init(groups: [ThirdPartyNoticeGroup], notices: [ThirdPartyNotice]) {
        self.notices = notices
        byName = Dictionary(notices.map { ($0.name, $0) }, uniquingKeysWith: { first, _ in first })
        // A group and a licence text keep only the components that are here.
        self.groups = groups.compactMap { [byName] group in
            let components = group.components.filter { byName[$0] != nil }
            guard !components.isEmpty else { return nil }
            let licenses = group.licenses.compactMap { license -> ThirdPartyNoticeGroup.License? in
                let components = license.components.filter { byName[$0] != nil }
                return components.isEmpty ? nil : .init(license: license.license, components: components, text: license.text)
            }
            return ThirdPartyNoticeGroup(name: group.name, summary: group.summary, main: group.main.flatMap { byName[$0]?.name },
                                         url: group.url, components: components, licenses: licenses)
        }
    }

    package func notice(named name: String) -> ThirdPartyNotice? { byName[name] }

    package func notices(in group: ThirdPartyNoticeGroup) -> [ThirdPartyNotice] {
        group.components.compactMap { byName[$0] }
    }

    /// The version of the group's main component, or an empty string.
    package func version(of group: ThirdPartyNoticeGroup) -> String {
        group.main.flatMap { byName[$0]?.version } ?? ""
    }

    /// The group's licences by SPDX name, most used first, such as
    /// "MIT, ISC, Apache-2.0".
    package func licenses(of group: ThirdPartyNoticeGroup) -> [String] {
        var counts: [String: Int] = [:]
        for notice in notices(in: group) { counts[notice.license, default: 0] += 1 }
        return counts.sorted { $0.value != $1.value ? $0.value > $1.value : $0.key < $1.key }.map(\.key)
    }

    /// The different copyright lines of the components, in their order.
    package func copyright(of components: [String]) -> [String] {
        var seen = Set<String>()
        return components.flatMap { byName[$0]?.copyright.split(separator: "\n").map(String.init) ?? [] }
            .filter { !$0.isEmpty && seen.insert($0).inserted }
    }

    /// The groups whose name matches `query`, with all their components, and
    /// the groups with components that match, with those components. An
    /// empty query matches all.
    package func filtered(_ query: String) -> [(group: ThirdPartyNoticeGroup, notices: [ThirdPartyNotice])] {
        let query = query.trimmingCharacters(in: .whitespaces)
        return groups.compactMap { group in
            let all = notices(in: group)
            if query.isEmpty || ThirdPartyNotices.matches(group.name, query) { return (group, all) }
            let shown = ThirdPartyNotices.filter(all, query: query)
            return shown.isEmpty ? nil : (group, shown)
        }
    }
}

package enum ThirdPartyNotices {
    private struct File: Decodable {
        let groups: [ThirdPartyNoticeGroup]
        let components: [ThirdPartyNotice]
    }

    package static let defaultURL = Bundle.module.url(forResource: "notices", withExtension: "json", subdirectory: "Notices")

    /// The bundled notices in the order of the file, which sorts them by name.
    /// A notice whose folders are all missing from `resources` is left out,
    /// such as pandoc in the App Store build.
    package static func load(from url: URL? = defaultURL, resources: URL? = Bundle.module.resourceURL,
                             contents: URL? = Bundle.main.bundleURL.appendingPathComponent("Contents")) throws -> [ThirdPartyNotice] { // Not localised: a folder of the bundle
        try catalog(from: url, resources: resources, contents: contents).notices
    }

    /// The notices with their groups. Notices, groups and licence texts
    /// without a component in `resources` are left out. So is a program
    /// that is not in `contents`, the app's Contents folder, such as `dot`
    /// on an Intel Mac or in the App Store build.
    package static func catalog(from url: URL? = defaultURL, resources: URL? = Bundle.module.resourceURL,
                                contents: URL? = Bundle.main.bundleURL.appendingPathComponent("Contents")) throws -> ThirdPartyCatalog { // Not localised: a folder of the bundle
        guard let url else { throw CocoaError(.fileNoSuchFile) }
        let file = try JSONDecoder().decode(File.self, from: Data(contentsOf: url))
        let notices = file.components.filter { notice in
            if let program = notice.program {
                guard let contents else { return true }
                return FileManager.default.fileExists(atPath: contents.appendingPathComponent(program).path)
            }
            guard let resources else { return true }
            return notice.folders.isEmpty || notice.folders.contains { FileManager.default.fileExists(atPath: resources.appendingPathComponent($0).path) }
        }
        return ThirdPartyCatalog(groups: file.groups, notices: notices)
    }

    /// The notices whose name, licence or use contain `query`, ignoring case
    /// and diacritics. An empty query matches all.
    package static func filter(_ notices: [ThirdPartyNotice], query: String) -> [ThirdPartyNotice] {
        let query = query.trimmingCharacters(in: .whitespaces)
        guard !query.isEmpty else { return notices }
        return notices.filter { matches($0.name, query) || matches($0.license, query) || $0.usedIn.contains { matches($0, query) } }
    }

    static func matches(_ text: String, _ query: String) -> Bool {
        text.range(of: query, options: [.caseInsensitive, .diacriticInsensitive]) != nil
    }
}

/// A licence text as paragraphs that flow. Licence files break their lines
/// at about 80 characters; shown in a window of another width, those breaks
/// make ragged lines. This joins the lines of a paragraph again, and keeps
/// the breaks that mean something: blank lines, list items, short lines
/// such as titles and addresses, and blocks laid out with spaces.
package enum LicenseText {
    package struct Paragraph: Equatable, Sendable {
        package enum Kind: Equatable, Sendable {
            /// Text that flows. Its lines are the breaks to keep.
            case text
            /// A list item; its first line starts with the marker.
            case listItem
            /// A centred title.
            case title
            /// Lines laid out with spaces, such as a table, shown as they are.
            case preformatted
        }

        package var kind: Kind
        /// The spaces before the paragraph, with a tab as four.
        package var indent: Int
        package var lines: [String]
        /// True when the paragraph follows a blank line, or starts the text.
        package var startsBlock: Bool
    }

    /// The width of a line that counts as full: a shorter line ends where
    /// its author wanted, unless the block's lines are all short.
    static let fullLine = 0.6

    package static func paragraphs(_ text: String) -> [Paragraph] {
        var paragraphs: [Paragraph] = []
        // Licences written in Markdown escape some marks, as in "a\)".
        let plain = text.replacingOccurrences(of: #"\\([()\[\]*_#.!-])"#, with: "$1", options: .regularExpression)
        let lines = plain.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\t", with: "    ").components(separatedBy: "\n")
        var block: [String] = []
        func flush() {
            if !block.isEmpty { paragraphs += blockParagraphs(block) }
            block = []
        }
        for line in lines {
            if line.trimmingCharacters(in: .whitespaces).isEmpty { flush() } else { block.append(line) }
        }
        flush()
        return paragraphs
    }

    private static func blockParagraphs(_ block: [String]) -> [Paragraph] {
        let indents = block.map { $0.prefix { $0 == " " }.count }
        if isPreformatted(block) {
            let common = indents.min() ?? 0
            return [Paragraph(kind: .preformatted, indent: common, lines: block.map { String($0.dropFirst(common)).trimmingTrailingWhitespace() }, startsBlock: true)]
        }
        let widest = block.map { $0.trimmingTrailingWhitespace().count }.max() ?? 0
        var result: [Paragraph] = []
        var previousWidth = 0
        for (line, indent) in zip(block, indents) {
            let text = line.trimmingCharacters(in: .whitespaces)
            let width = line.trimmingTrailingWhitespace().count
            defer { previousWidth = width }
            // A line indented far from the others is a centred title, as
            // in the GPL.
            // A Markdown heading, as in "## 1. DEFINITIONS", is one too.
            let heading = text.range(of: #"^#{1,6}\s+"#, options: .regularExpression)
            if indent >= 10 && text.count < 60 || heading != nil {
                result.append(Paragraph(kind: .title, indent: 0, lines: [String(text[(heading?.upperBound ?? text.startIndex)...])], startsBlock: result.isEmpty))
                continue
            }
            if isListItem(text) || result.isEmpty || result.last?.kind == .title {
                result.append(Paragraph(kind: isListItem(text) ? .listItem : .text, indent: indent, lines: [text], startsBlock: result.isEmpty))
                continue
            }
            let previousFull = widest >= 40 && Double(previousWidth) >= fullLine * Double(widest)
            if previousFull, var last = result.popLast(), let end = last.lines.popLast() {
                last.lines.append(joined(end, text))
                result.append(last)
            } else {
                result[result.count - 1].lines.append(text)
            }
        }
        return result
    }

    /// Two lines of a paragraph as one. A word broken with a hyphen at the
    /// end of a line, such as "non-" and "exclusive", keeps the hyphen.
    private static func joined(_ first: String, _ second: String) -> String {
        if first.hasSuffix("-"), first.dropLast().last?.isLetter == true, second.first?.isLetter == true {
            return first + second
        }
        return first + " " + second
    }

    /// A line that starts a list item, such as "- item", "a) item",
    /// "(iv) item" or "2. item".
    private static func isListItem(_ text: String) -> Bool {
        matches(listMarker, text)
    }

    /// A block laid out with spaces: lines with gaps of three or more spaces
    /// inside them, or lines of a drawn table or rule.
    private static func isPreformatted(_ block: [String]) -> Bool {
        guard block.count > 1 else { return false }
        let lines = block.map { $0.trimmingCharacters(in: .whitespaces) }
        // The spaces after a list marker, as in "-   item", are no gap.
        let gaps = lines.filter { line in
            let marker = listMarker.firstMatch(in: line, range: NSRange(line.startIndex..., in: line)).flatMap { Range($0.range, in: line) }
            return matches(gap, String(line[(marker?.upperBound ?? line.startIndex)...]))
        }
        return gaps.count >= 2 || lines.contains { matches(rule, $0) }
    }

    // NSRegularExpression is many times faster than Swift Regex here, and
    // the text of a large group has thousands of lines.
    private nonisolated(unsafe) static let listMarker = try! NSRegularExpression(pattern: #"^(?:[-*•+]|\(?(?:\d{1,3}|[a-zA-Z]|[ivxIVX]{1,5})[.)])\s+"#)
    private nonisolated(unsafe) static let gap = try! NSRegularExpression(pattern: #"\S {3,}\S"#)
    private nonisolated(unsafe) static let rule = try! NSRegularExpression(pattern: #"^(?:[-=+|_*#~]{4,}|[|+].*[|+]$)"#)

    private static func matches(_ expression: NSRegularExpression, _ text: String) -> Bool {
        expression.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) != nil
    }
}

private extension String {
    func trimmingTrailingWhitespace() -> String {
        var text = self
        while text.last?.isWhitespace == true { text.removeLast() }
        return text
    }
}
