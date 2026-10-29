import Foundation
import CryptoKit

/// The look that Diagram Studio gives diagrams, chosen in Settings. Each
/// theme except Classic has a PlantUML text and a Mermaid configuration in
/// the bundled `Themes` folder, which `Scripts/theme-mockups/build.mjs app`
/// writes from `Scripts/theme-mockups/themes.mjs`. Classic adds nothing, so
/// diagrams keep the engines' own look.
///
/// A diagram's own settings win over the theme. PlantUML reads the theme
/// before the diagram's `!theme`, `skinparam` and `<style>`, and Mermaid
/// applies a diagram's `%%{init}%%` directive and front matter over it.
package enum DiagramTheme: String, CaseIterable, Identifiable, Sendable {
    case softPastel, graphite, notes, glass, code, increasedContrast, playground, classic

    /// The key of the choice in the app's settings. The Quick Look
    /// extension reads it from the app's settings.
    package static let key = "diagramTheme"
    /// The theme of a new installation, and of the Quick Look extension
    /// when it cannot read the app's settings.
    package static let standard = DiagramTheme.softPastel

    package var id: String { rawValue }

    package var displayName: String {
        switch self {
        case .softPastel: return String(localized: "Soft Pastel")
        case .graphite: return String(localized: "Graphite")
        case .notes: return String(localized: "Notes")
        case .glass: return String(localized: "Glass")
        case .code: return String(localized: "Code")
        case .increasedContrast: return String(localized: "Increased Contrast")
        case .playground: return String(localized: "Playground")
        case .classic: return String(localized: "Classic")
        }
    }

    /// The theme that the user chose in the settings, or the standard theme
    /// when they have none or an unknown one.
    package static func chosen(defaults: UserDefaults? = .standard) -> DiagramTheme {
        defaults?.string(forKey: key).flatMap(DiagramTheme.init(rawValue:)) ?? standard
    }

    // MARK: Increase Contrast

    /// The key of the setting "Use Increased Contrast when the system
    /// increases contrast". It is on when the settings do not have it.
    package static let followsIncreaseContrastKey = "diagramThemeFollowsIncreaseContrast"

    /// Whether the diagrams use Increased Contrast while Increase Contrast
    /// is on in System Settings > Accessibility > Display.
    package static func followsIncreaseContrast(defaults: UserDefaults?) -> Bool {
        defaults?.object(forKey: followsIncreaseContrastKey) as? Bool ?? true
    }

    /// The theme that diagrams render in. It is Increased Contrast while the
    /// system increases contrast, unless the user turned that off; otherwise
    /// it is the chosen theme. The chosen theme stays in the settings, so it
    /// comes back when the system stops increasing contrast.
    package static func effective(chosen: DiagramTheme, followsIncreaseContrast: Bool, systemIncreasesContrast: Bool) -> DiagramTheme {
        followsIncreaseContrast && systemIncreasesContrast ? .increasedContrast : chosen
    }

    /// The theme that diagrams render in, from the settings and the
    /// system's Increase Contrast setting.
    package static func effective(defaults: UserDefaults?, systemIncreasesContrast: Bool) -> DiagramTheme {
        effective(chosen: chosen(defaults: defaults), followsIncreaseContrast: followsIncreaseContrast(defaults: defaults), systemIncreasesContrast: systemIncreasesContrast)
    }

    /// The theme that the app's diagrams render in now: the effective theme
    /// of the standard settings and `SystemContrast.isIncreased`.
    package static func current() -> DiagramTheme {
        effective(defaults: .standard, systemIncreasesContrast: SystemContrast.isIncreased)
    }

    // MARK: Files

    private struct Files {
        let plantUML: String
        let plantUMLStyle: String
        let mermaid: [DiagramAppearance: String]
        let identity: String
    }

    /// The bundled files of each theme. A theme whose files are missing or
    /// broken renders as Classic.
    private static let files: [DiagramTheme: Files] = {
        var result: [DiagramTheme: Files] = [:]
        for theme in allCases where theme != .classic {
            guard let plantUMLURL = Bundle.module.url(forResource: theme.rawValue, withExtension: "puml", subdirectory: "Themes"),
                  let mermaidURL = Bundle.module.url(forResource: theme.rawValue, withExtension: "mermaid.json", subdirectory: "Themes"),
                  let plantUMLData = try? Data(contentsOf: plantUMLURL), let mermaidData = try? Data(contentsOf: mermaidURL),
                  let configs = (try? JSONSerialization.jsonObject(with: mermaidData)) as? [String: Any] else { continue }
            let plantUML = String(decoding: plantUMLData, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
            var mermaid: [DiagramAppearance: String] = [:]
            for appearance in [DiagramAppearance.light, .dark] {
                guard let config = configs[appearance.rawValue],
                      let json = try? JSONSerialization.data(withJSONObject: config, options: [.sortedKeys]) else { continue }
                mermaid[appearance] = String(decoding: json, as: UTF8.self)
            }
            var hash = SHA256()
            hash.update(data: plantUMLData)
            hash.update(data: mermaidData)
            let digest = hash.finalize().prefix(8).map { String(format: "%02x", $0) }.joined()
            result[theme] = Files(plantUML: plantUML, plantUMLStyle: style(in: plantUML), mermaid: mermaid, identity: "\(theme.rawValue):\(digest)")
        }
        return result
    }()

    /// The `<style>` block of a PlantUML theme text.
    private static func style(in text: String) -> String {
        guard let start = text.range(of: "<style>"), let end = text.range(of: "</style>", range: start.upperBound..<text.endIndex) else { return "" }
        return String(text[start.lowerBound..<end.upperBound])
    }

    /// Identifies the theme and the content of its files, for the key of a
    /// cached render. A theme that changes in a new version of the app does
    /// not use old results.
    package var identity: String { Self.files[self]?.identity ?? Self.classic.rawValue }

    /// The text that PlantUML reads after `@startuml`, or nil for Classic.
    package var plantUMLText: String? { Self.files[self]?.plantUML }

    /// The JSON configuration for `mermaid.initialize` in an appearance, or
    /// nil for Classic.
    package func mermaidConfiguration(_ appearance: DiagramAppearance) -> String? { Self.files[self]?.mermaid[appearance] }

    // MARK: PlantUML

    /// `@start` blocks that get only the theme's `<style>` block. Their
    /// diagrams follow the style, and `skinparam` and the C4 variables
    /// mean nothing to them. Other blocks, such as `@startdot`,
    /// `@startditaa`, `@startmath` and `@startcreole`, get nothing: they do
    /// not read a style, and `@startcreole` would show the theme as text.
    package static let plantUMLStyleOnlyKinds: Set<String> = ["mindmap", "wbs", "gantt", "json", "yaml", "ebnf", "regex"]

    /// The source with the theme after each `@startuml`, or the style after
    /// the `@start` lines in `plantUMLStyleOnlyKinds`. A source without any
    /// `@start` line gets the theme at the top, because PlantUML adds
    /// `@startuml` itself. The diagram's own lines follow the theme, so its
    /// settings win.
    package func applied(toPlantUML source: String) -> ThemedPlantUMLSource {
        guard let files = Self.files[self] else { return ThemedPlantUMLSource(text: source, insertions: []) }
        // A Windows line end is one Character, so the lines are split on
        // UTF-16 units, which leaves its carriage return in the line.
        var lines = source.components(separatedBy: "\n")
        var insertions: [ThemedPlantUMLSource.Insertion] = []
        var output: [String] = []
        output.reserveCapacity(lines.count + 400)
        var sawStart = false
        for (index, line) in lines.enumerated() {
            output.append(line)
            guard let kind = Self.startKind(of: line) else { continue }
            sawStart = true
            let text = kind == "uml" ? files.plantUML : Self.plantUMLStyleOnlyKinds.contains(kind) ? files.plantUMLStyle : ""
            guard !text.isEmpty else { continue }
            let added = text.components(separatedBy: "\n")
            output.append(contentsOf: added)
            insertions.append(.init(after: index + 1, count: added.count))
        }
        if !sawStart {
            let added = files.plantUML.components(separatedBy: "\n")
            lines.insert(contentsOf: added, at: 0)
            return ThemedPlantUMLSource(text: lines.joined(separator: "\n"), insertions: [.init(after: 0, count: added.count)])
        }
        return ThemedPlantUMLSource(text: output.joined(separator: "\n"), insertions: insertions)
    }

    /// The kind of a `@start` line in lower case, such as `uml` for
    /// `@startuml` or `@startuml(id=a)`, or nil for other lines.
    static func startKind(of line: String) -> String? {
        let trimmed = line.drop { $0 == " " || $0 == "\t" }
        guard trimmed.count > 6, trimmed.prefix(6).lowercased() == "@start" else { return nil }
        let kind = trimmed.dropFirst(6).prefix { $0.isASCII && ($0.isLetter || $0.isNumber) }
        return kind.isEmpty ? nil : kind.lowercased()
    }
}

/// PlantUML source with a theme added, and where it was added, so the line
/// of an error can be given in the diagram's own source.
package struct ThemedPlantUMLSource: Equatable, Sendable {
    package struct Insertion: Equatable, Sendable {
        /// The line of the original source that the theme follows, counted
        /// from 1, or 0 when the theme comes first.
        package let after: Int
        package let count: Int
    }

    package let text: String
    package let insertions: [Insertion]

    /// The line of the original source for a line of `text`. A line in the
    /// theme itself gives the `@start` line that the theme follows.
    package func sourceLine(_ line: Int) -> Int {
        var shift = 0
        for insertion in insertions {
            let first = insertion.after + shift + 1
            if line < first { return line - shift }
            if line < first + insertion.count { return max(insertion.after, 1) }
            shift += insertion.count
        }
        return line - shift
    }
}
