import CryptoKit
import Foundation

/// A reviewer of review mode: a Markdown file with front matter that says
/// who the reader is and what the review is for, and sections with what to
/// look for. See docs/review-design.md.
///
/// ```markdown
/// ---
/// name: Security Reviewer
/// audience: The CISO of a customer
/// goal: Decide whether the design is safe to approve
/// strictness: strict
/// model: strong
/// ---
/// ## focus
/// - Which data leaves the system
///
/// ## reference
/// Our policy says …
/// ```
package struct Reviewer: Identifiable, Equatable, Sendable {
    package enum Strictness: String, CaseIterable, Sendable {
        case gentle, normal, strict
    }

    package enum Model: String, CaseIterable, Sendable {
        case any, strong
    }

    /// Where a reviewer comes from. A project reviewer wins over the user's
    /// with the same name, and the user's over a starter.
    package enum Source: Int, Comparable, Sendable {
        case starter, user, project

        package static func < (a: Source, b: Source) -> Bool { a.rawValue < b.rawValue }
    }

    /// The most characters of a reviewer's reference text.
    package static let referenceLimit = 20_000

    package var name: String
    package var audience: String
    package var goal: String
    package var strictness = Strictness.normal
    package var model = Model.any
    /// What the reviewer looks for: the lines of the `focus` section.
    package var focus: String
    /// Text that the reviewer may use, such as a glossary.
    package var reference: String
    package var source = Source.user
    /// The file, or nil for a reviewer that is not saved yet.
    package var url: URL?

    package var id: String { "\(source.rawValue):\(url?.path ?? name)" }

    package init(name: String, audience: String = "", goal: String = "", strictness: Strictness = .normal, model: Model = .any,
                 focus: String = "", reference: String = "", source: Source = .user, url: URL? = nil) {
        self.name = name
        self.audience = audience
        self.goal = goal
        self.strictness = strictness
        self.model = model
        self.focus = focus
        self.reference = reference
        self.source = source
        self.url = url
    }

    /// Reads a reviewer file. Nil when it has no front matter with a name.
    package init?(text: String, source: Source, url: URL? = nil) {
        guard let frontMatter = MarkdownFrontMatter(text), frontMatter.kind == .yaml else { return nil }
        let fields = Self.fields(frontMatter.content)
        guard let name = fields["name"], !name.isEmpty else { return nil }
        let sections = AssistantPromptFiles.parse(String((text as NSString).substring(from: NSMaxRange(frontMatter.range))))
        self.init(name: name, audience: fields["audience"] ?? "", goal: fields["goal"] ?? "",
                  strictness: fields["strictness"].flatMap { Strictness(rawValue: $0.lowercased()) } ?? .normal,
                  model: fields["model"].flatMap { Model(rawValue: $0.lowercased()) } ?? .any,
                  focus: sections["focus"] ?? "", reference: String((sections["reference"] ?? "").prefix(Self.referenceLimit)),
                  source: source, url: url)
    }

    /// The `key: value` lines of simple YAML. Quotes around a value go.
    static func fields(_ yaml: String) -> [String: String] {
        var result: [String: String] = [:]
        for line in yaml.split(separator: "\n") {
            guard let colon = line.firstIndex(of: ":") else { continue }
            let key = line[..<colon].trimmingCharacters(in: .whitespaces).lowercased()
            var value = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
            if value.count >= 2, let first = value.first, first == value.last, first == "\"" || first == "'" {
                value = String(value.dropFirst().dropLast())
            }
            if !key.isEmpty, result[key] == nil { result[key] = value }
        }
        return result
    }

    /// The file's text.
    package var text: String {
        func line(_ key: String, _ value: String) -> String {
            let clean = value.replacingOccurrences(of: "\n", with: " ")
            return "\(key): \(clean.contains(":") || clean.hasPrefix("#") ? "\"\(clean.replacingOccurrences(of: "\"", with: "'"))\"" : clean)\n"
        }
        var text = "---\n" + line("name", name) + line("audience", audience) + line("goal", goal)
            + "strictness: \(strictness.rawValue)\nmodel: \(model.rawValue)\n---\n"
        text += "## focus\n\(focus.trimmingCharacters(in: .whitespacesAndNewlines))\n"
        let reference = reference.trimmingCharacters(in: .whitespacesAndNewlines)
        if !reference.isEmpty { text += "\n## reference\n\(reference)\n" }
        return text
    }

    /// A hash of the file's text, so a stored round can tell that the
    /// reviewer changed since.
    package var hash: String {
        SHA256.hash(data: Data(text.utf8)).prefix(8).map { String(format: "%02x", $0) }.joined() // Not localised: hash format
    }

    /// A file name for a reviewer's name.
    package static func fileName(for name: String) -> String {
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: " -_"))
        let base = String(name.unicodeScalars.filter { allowed.contains($0) }).trimmingCharacters(in: .whitespaces)
        return (base.isEmpty ? "Reviewer" : base) + ".md" // Not localised: file name
    }
}

/// Finds reviewers: the starters in the app, the user's in Application
/// Support, and a project's in `.diagramstudio/reviewers/`.
package enum ReviewerLibrary {
    package static let startersFolder = Bundle.module.url(forResource: "Reviewers", withExtension: nil)

    /// The folder of the user's reviewers.
    package static var userFolder: URL {
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return support.appendingPathComponent("Diagram Studio", isDirectory: true).appendingPathComponent("Reviewers", isDirectory: true) // Not localised: file name
    }

    /// The reviewers in a folder, by name.
    package static func reviewers(in folder: URL?, source: Reviewer.Source) -> [Reviewer] {
        guard let folder, let files = try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil) else { return [] }
        return files.filter { $0.pathExtension.lowercased() == "md" }.compactMap { url in
            guard let text = try? String(contentsOf: url, encoding: .utf8) else { return nil }
            return Reviewer(text: text, source: source, url: url)
        }.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    /// The project folder of a document: the nearest folder upward that
    /// holds `.diagramstudio`, `.vale.ini` or `.git`. Nil outside a project.
    package static func projectFolder(for document: URL?) -> URL? {
        guard var folder = document?.deletingLastPathComponent().standardizedFileURL else { return nil }
        let fileManager = FileManager.default
        while folder.path != "/" {
            for marker in [".diagramstudio", ".vale.ini", ".git"] where fileManager.fileExists(atPath: folder.appendingPathComponent(marker).path) {
                return folder
            }
            folder.deleteLastPathComponent()
        }
        return nil
    }

    package static func projectReviewersFolder(_ project: URL) -> URL {
        project.appendingPathComponent(".diagramstudio/reviewers", isDirectory: true)
    }

    /// The reviewers for a document. With the same name, a project
    /// reviewer replaces the user's, and the user's replaces a starter.
    package static func all(for document: URL?, userFolder: URL = userFolder, startersFolder: URL? = startersFolder) -> [Reviewer] {
        let project = projectFolder(for: document).map(projectReviewersFolder)
        return merge(reviewers(in: startersFolder, source: .starter) + reviewers(in: userFolder, source: .user)
            + reviewers(in: project, source: .project))
    }

    /// Keeps the reviewer from the strongest source for each name, sorted
    /// by source, the strongest first, and then by name.
    package static func merge(_ reviewers: [Reviewer]) -> [Reviewer] {
        var byName: [String: Reviewer] = [:]
        for reviewer in reviewers {
            let key = reviewer.name.lowercased()
            if let known = byName[key], known.source > reviewer.source { continue }
            byName[key] = reviewer
        }
        return byName.values.sorted {
            $0.source != $1.source ? $0.source > $1.source : $0.name.localizedStandardCompare($1.name) == .orderedAscending
        }
    }
}
