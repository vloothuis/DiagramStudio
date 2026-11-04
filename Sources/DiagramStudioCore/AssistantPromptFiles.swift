import Foundation

/// The prompts of the app's assistant, in `Resources/Assistant`. Each file
/// is Markdown with a section per message, such as `## system` and
/// `## user`. A section holds placeholders such as `{{source}}`, which
/// `AssistantPromptFiles.fill` replaces. The files are text for the
/// model, so they are not localised.
package enum AssistantPromptFiles {
    package static let folder = Bundle.module.url(forResource: "Assistant", withExtension: nil)

    /// The sections of a prompt file, by name, or nil when it is missing.
    package static func sections(_ name: String, in folder: URL? = folder) -> [String: String]? {
        guard let url = folder?.appendingPathComponent(name).appendingPathExtension("md"),
              let text = try? String(contentsOf: url, encoding: .utf8) else { return nil }
        return parse(text)
    }

    /// Splits a prompt file at its `## name` lines. Text before the first
    /// heading is left out.
    package static func parse(_ text: String) -> [String: String] {
        var sections: [String: String] = [:]
        var name: String?
        var lines: [Substring] = []
        func finish() {
            if let name { sections[name] = lines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines) }
        }
        for line in text.split(separator: "\n", omittingEmptySubsequences: false) {
            if line.hasPrefix("## "), !line.dropFirst(3).contains(" ") {
                finish()
                name = String(line.dropFirst(3)).trimmingCharacters(in: .whitespaces)
                lines = []
            } else {
                lines.append(line)
            }
        }
        finish()
        return sections
    }

    /// Replaces each `{{name}}` with its value. Values are put in once, so
    /// a value that holds `{{…}}`, as document text can, stays as it is.
    package static func fill(_ template: String, _ values: [String: String]) -> String {
        var result = ""
        var rest = Substring(template)
        while let open = rest.range(of: "{{") {
            result += rest[..<open.lowerBound]
            let after = rest[open.upperBound...]
            guard let close = after.range(of: "}}") else {
                result += rest[open.lowerBound...]
                return result
            }
            let name = String(after[..<close.lowerBound])
            result += values[name] ?? "{{\(name)}}"
            rest = after[close.upperBound...]
        }
        return result + rest
    }
}
