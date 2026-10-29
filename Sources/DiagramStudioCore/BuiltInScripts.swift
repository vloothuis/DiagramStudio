import Foundation

/// The scripts that the app ships for its Scripts menu: zsh scripts with
/// awk programs, in the `Scripts` resource folder, and the template of a
/// checker script in its `Checkers` folder. See TextScripts.swift and
/// CheckerScripts.swift in the app.
package enum BuiltInScripts {
    /// The folder with the built-in scripts.
    package static var folder: URL? {
        Bundle.module.url(forResource: "Scripts", withExtension: nil)
    }

    /// The template that Scripts > Checks > New Script copies to the
    /// Checkers folder.
    package static var checkerTemplate: URL? {
        folder?.appendingPathComponent("Checkers/New Checker.zsh") // Not localised: file name
    }

    /// The shell that runs them. They run with it, so they need not be
    /// executable files in the app.
    package static let shell = URL(fileURLWithPath: "/bin/zsh")
}

/// The files that the app uses to run Vale, in the `Vale` resource folder:
/// the built-in style in `Styles/DiagramStudio`, the template for Vale's
/// output and the sandbox profile. The program itself is in the app's
/// Contents/Helpers. See ValeChecker.swift in the app.
package enum BuiltInVale {
    /// The Vale release that `Scripts/build-vale.sh` gets for the app bundle.
    package static let version = "3.25.1"

    /// The name of the built-in style, and of its folder.
    package static let styleName = "DiagramStudio"

    package static var folder: URL? {
        Bundle.module.url(forResource: "Vale", withExtension: nil)
    }

    /// The styles folder with the built-in style, which the app's Vale
    /// configuration names first in its StylesPath.
    package static var stylesFolder: URL? {
        folder?.appendingPathComponent("Styles", isDirectory: true) // Not localised: folder name
    }

    /// The folder of the built-in style.
    package static var styleFolder: URL? {
        stylesFolder?.appendingPathComponent(styleName, isDirectory: true)
    }

    /// The Go template that makes Vale print one finding per line, in the
    /// form that the checker output reader takes.
    package static var outputTemplate: URL? {
        folder?.appendingPathComponent("findings.tmpl")
    }

    /// The sandbox profile that Vale runs under.
    package static var profile: URL? {
        folder?.appendingPathComponent("vale.sb")
    }

    /// The bundled vale program in the app's Contents/Helpers, or nil in a
    /// build without it, such as `swift run` and the App Store build.
    package static var bundledProgram: URL? {
        let vale = Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/vale")
        return FileManager.default.isExecutableFile(atPath: vale.path) ? vale : nil
    }
}
