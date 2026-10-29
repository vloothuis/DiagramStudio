import Foundation

/// The scripts that the app ships for its Scripts menu: zsh scripts with
/// awk programs, in the `Scripts` resource folder. See TextScripts.swift in
/// the app.
package enum BuiltInScripts {
    /// The folder with the built-in scripts.
    package static var folder: URL? {
        Bundle.module.url(forResource: "Scripts", withExtension: nil)
    }

    /// The shell that runs them. They run with it, so they need not be
    /// executable files in the app.
    package static let shell = URL(fileURLWithPath: "/bin/zsh")
}
