import DiagramStudioCore
import Foundation

/// The sample text of the rule form: runs Vale with only the rule that the
/// form makes, under the same sandbox profile as for documents. The rule
/// goes to a folder of its own that is removed after the run.
enum ValeRulePreview {
    enum Outcome: Equatable {
        case findings([CheckerFinding])
        /// Vale refused the rule, with its message.
        case invalid(String)
        /// Vale could not run, such as in a build without it.
        case unavailable
    }

    /// The name of the style that holds the rule in the preview.
    static let styleName = "Preview" // Not localised: a style name

    static func run(yaml: String, ruleName: String, sample: String, program: URL? = BuiltInVale.bundledProgram,
                    profile: URL? = BuiltInVale.profile, timeout: Duration = .seconds(5)) async -> Outcome {
        guard let program, let profile, ValeStyle.isValidName(ruleName) else { return .unavailable }
        let manager = FileManager.default
        let folder = manager.temporaryDirectory.appendingPathComponent("DiagramStudioRulePreview-\(UUID().uuidString)", isDirectory: true)
        defer { try? manager.removeItem(at: folder) }
        let style = folder.appendingPathComponent("Styles/\(styleName)", isDirectory: true) // Not localised: a folder
        do {
            try manager.createDirectory(at: style, withIntermediateDirectories: true)
            try Data(yaml.utf8).write(to: style.appendingPathComponent(ruleName + ".yml"))
            let configuration = [
                "StylesPath = \(folder.appendingPathComponent("Styles").path)", // Not localised: Vale configuration
                "MinAlertLevel = suggestion", "IgnoredScopes = \(ValeConfiguration.ignoredScopes)", "", "[*]",
                "BasedOnStyles = \(styleName)",
            ].joined(separator: "\n") + "\n"
            guard ValeConfiguration.isSafe(folder.path) else { return .unavailable }
            try Data(configuration.utf8).write(to: folder.appendingPathComponent("vale.ini"))
        } catch {
            return .unavailable
        }
        let invocation = ValeInvocation(program: program, profile: profile, configuration: folder.appendingPathComponent("vale.ini"),
                                        isProject: false, directory: folder, environment: ["HOME": folder.path, "PATH": "/usr/bin:/bin"])
        let run = await CheckerSession.run(invocation.executable, arguments: invocation.arguments, input: sample,
                                           environment: invocation.environment, directory: folder, timeout: timeout)
        guard case .finished(let result) = run else { return .unavailable }
        switch ValeOutput.read(result.output, error: result.error) {
        case .findings(let findings): return .findings(findings)
        case .failure(let failure): return .invalid(failure.text)
        case .unreadable:
            let error = String(decoding: result.error, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
            return .invalid(error.isEmpty ? String(decoding: result.output.prefix(500), as: UTF8.self) : error)
        }
    }
}
