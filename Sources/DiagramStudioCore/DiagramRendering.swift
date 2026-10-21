import Foundation

/// The look of a rendered diagram. Exports are always light, because
/// documents usually go on white paper.
package enum DiagramAppearance: String, Sendable {
    case light, dark
}

package enum RendererError: LocalizedError {
    case jarMissing
    case jarNotFound(String)
    case engineNotFound(String)
    case javaMissing
    case serverStopped(Int32)
    case renderFailed(String)
    case mermaidUnavailable(String)

    package var errorDescription: String? {
        switch self {
        case .jarMissing: return "No PlantUML renderer is set up. Open Settings to download PlantUML or choose a JAR."
        case .jarNotFound(let path): return "The PlantUML JAR was not found at \(path). Choose another JAR in Settings."
        case .engineNotFound(let path): return "The PlantUML engine at \(path) is missing or cannot run. Open Settings and click Update PlantUML."
        case .javaMissing: return "Java was not found. Install a Java runtime, then restart Diagram Studio."
        case .serverStopped(let status): return "PlantUML stopped while starting (exit status \(status)). Check the renderer in Settings."
        case .renderFailed(let message): return message.isEmpty ? "PlantUML could not render this source." : message
        case .mermaidUnavailable(let message): return message
        }
    }
}

package enum PlantUMLDiagnostics {
    private static let fallback = "The diagram source could not be rendered. Check the highlighted source."
    private static let advice = " Check the highlighted diagram source."

    package static func summary(from data: Data) -> String {
        guard let decoded = String(data: data, encoding: .utf8) else { return fallback }

        // PlantUML's error image repeats the source and writes the error in red
        // below the failing line. That red text is the most precise message.
        let errorText = decoded.matches(of: #/(?is)<text\b[^>]*\bfill="#(?:f00|ff0000)"[^>]*>(.*?)</text>/#)
            .map { plainText(String($0.output.1)) }.filter { !$0.isEmpty }.joined(separator: " ")
        let text = plainText(decoded)
        guard !text.isEmpty else { return fallback }
        let line = (text.firstMatch(of: #/\(line (\d+)\)/#).flatMap { Int($0.output.1) } ?? lineNumber(in: text)).map { "Line \($0): " } ?? ""

        // PlantUML prepends marketing and welcome text to its error responses.
        // Prefer the actionable diagnostic and keep service metadata out of the UI.
        let detail = errorText.isEmpty ? text : errorText
        if let range = detail.range(of: #"(?i)cannot include\s+(.+)$"#, options: .regularExpression) {
            let file = String(detail[range]).replacingOccurrences(of: #"(?i)^cannot include\s+"#, with: "", options: .regularExpression)
            return "\(line)Could not include ‘\(file)’. Check that the file exists and is accessible."
        }
        if !errorText.isEmpty { return "\(line)\(sentence(errorText))\(advice)" }
        if let match = text.range(of: #"(?i)(syntax error[^.]*)(?:\.|$)"#, options: .regularExpression) {
            return "\(line)\(sentence(String(text[match])))\(advice)"
        }
        return fallback
    }

    /// The part of a summary that the source editor shows at the failing line,
    /// without the line number and the advice to check the highlighted line.
    package static func editorMessage(for summary: String) -> String {
        var message = summary.replacingOccurrences(of: #"^Line \d+: "#, with: "", options: .regularExpression)
        if message.hasSuffix(advice) { message.removeLast(advice.count) }
        return message
    }

    package static func lineNumber(in message: String) -> Int? {
        guard let match = message.range(of: #"(?i)\bline\s+(\d+)"#, options: .regularExpression),
              let number = Int(message[match].split(whereSeparator: { !$0.isNumber }).last ?? "") else { return nil }
        return number
    }

    /// Text without tags, scripts and styles, with entities decoded and whitespace collapsed.
    private static func plainText(_ markup: String) -> String {
        var text = markup
        for pattern in [#"(?is)<(script|style)\b[^>]*>.*?</\1>"#, #"(?s)<[^>]+>"#] {
            if let regex = try? NSRegularExpression(pattern: pattern) {
                text = regex.stringByReplacingMatches(in: text, range: NSRange(text.startIndex..., in: text), withTemplate: " ")
            }
        }
        let entities = ["&nbsp;": " ", "&quot;": "\"", "&#39;": "'", "&apos;": "'", "&lt;": "<", "&gt;": ">", "&amp;": "&"]
        for (entity, replacement) in entities { text = text.replacingOccurrences(of: entity, with: replacement) }
        return text.components(separatedBy: .whitespacesAndNewlines).filter { !$0.isEmpty }.joined(separator: " ")
    }

    /// Ends the text with a period unless it already ends a sentence.
    private static func sentence(_ text: String) -> String {
        text.last.map { ".!?".contains($0) } == true ? text : text + "."
    }
}

/// The program that runs PlantUML: the native engine, or Java with a JAR.
package enum PlantUMLEngine: Equatable {
    case native(String)
    case jar(java: String, jar: String)

    package static let nativePathKey = "plantumlNativePath"
    package static let jarPathKey = "plantumlJarPath"
    package static let javaCandidates = ["/opt/homebrew/bin/java", "/usr/local/bin/java", "/usr/bin/java"]

    /// The native engine when it can run, otherwise a configured JAR. Throws
    /// an error that names the missing file when neither is usable.
    package static func current(defaults: UserDefaults = .standard, javaCandidates: [String] = javaCandidates) throws -> PlantUMLEngine {
        let files = FileManager.default
        let nativePath = defaults.string(forKey: nativePathKey).flatMap { $0.isEmpty ? nil : $0 }
        if let nativePath, files.isExecutableFile(atPath: nativePath) { return .native(nativePath) }
        if let jarPath = defaults.string(forKey: jarPathKey), !jarPath.isEmpty {
            guard files.fileExists(atPath: jarPath) else { throw RendererError.jarNotFound(jarPath) }
            guard let java = javaCandidates.first(where: { files.isExecutableFile(atPath: $0) }) else { throw RendererError.javaMissing }
            return .jar(java: java, jar: jarPath)
        }
        if let nativePath { throw RendererError.engineNotFound(nativePath) }
        throw RendererError.jarMissing
    }

    /// Identifies the engine build by its file path, modification date and
    /// size. Installing or choosing another engine changes it, so renders
    /// cached for the previous engine are not used.
    package var identity: String {
        let (kind, path) = switch self {
        case .native(let path): ("native", path)
        case .jar(let java, let jar): ("jar:\(java)", jar)
        }
        let attributes = try? FileManager.default.attributesOfItem(atPath: path)
        let date = (attributes?[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0
        let size = (attributes?[.size] as? NSNumber)?.intValue ?? 0
        return "\(kind):\(path):\(date):\(size)"
    }

    /// The key of a render with this engine in `RenderCache`. The Quick Look
    /// preview reads the app's results with it.
    package func cacheKey(_ source: String, format: String, appearance: DiagramAppearance) -> RenderCache.Key {
        RenderCache.Key(renderer: "plantuml", format: format, engine: identity, appearance: appearance, source: source)
    }
}
