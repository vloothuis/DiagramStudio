import Foundation
import CryptoKit

/// The PlantUML engine that the user chose in Settings. Native is the
/// standard where the native image runs: on Apple Silicon, outside the App
/// Store build.
package enum PlantUMLEngineSetting: String, CaseIterable, Identifiable, Sendable {
    case native, builtIn

    package static let key = "plantUMLEngine"

    package var id: String { rawValue }

    package var displayName: String {
        switch self {
        case .native: return String(localized: "Native (faster)")
        case .builtIn: return String(localized: "Built-in")
        }
    }

    package static var standard: PlantUMLEngineSetting { PlantUMLNativeRelease.isSupported ? .native : .builtIn }

    package static func chosen(defaults: UserDefaults? = .standard) -> PlantUMLEngineSetting {
        guard PlantUMLNativeRelease.isSupported else { return .builtIn }
        return defaults?.string(forKey: key).flatMap(PlantUMLEngineSetting.init(rawValue:)) ?? standard
    }
}

/// Which engine renders a source.
package enum PlantUMLEngineKind: String, Sendable {
    case native, browser

    /// The native engine renders when the user chose it and it is ready.
    /// Diagrams that read local files need `PlantUMLFileLoader`, which only
    /// the browser engine has, so they always render there.
    package static func choose(setting: PlantUMLEngineSetting, nativeReady: Bool, source: String) -> PlantUMLEngineKind {
        setting == .native && nativeReady && !PlantUMLEngine.readsFiles(source) ? .native : .browser
    }
}

/// PlantUML's official native image for macOS on Apple Silicon, which the
/// app downloads from PlantUML's GitHub release on first use. It is under
/// the GPL and is not part of the app. The version and both digests are
/// pinned here, so the app never takes whatever release is newest: a new
/// version needs a new build of the app.
package enum PlantUMLNativeRelease {
    package static let version = "1.2026.9"
    package static let url = URL(string: "https://github.com/plantuml/plantuml/releases/download/v1.2026.9/native-plantuml-macos-arm64-1.2026.9.zip")!
    /// The SHA-256 digest of the zip file, as GitHub publishes it.
    package static let archiveDigest = "3315869dbfee61971f63af79afff0857308f29ea0f6bfca4c322d3d6a211d770"
    /// The SHA-256 digest of the `plantuml` program in the zip file.
    package static let programDigest = "3a8f504286aad32bad800c403a6889086babce173f816e0a59913d4a023c3b0a"
    package static let downloadSize: Int64 = 55_113_407
    package static let installedSize: Int64 = 142_023_032

    /// The native image exists for Apple Silicon only. The App Store build
    /// cannot start programs under `sandbox-exec`, so it keeps the browser
    /// engine.
    package static var isSupported: Bool {
        #if arch(arm64) && !APP_STORE
        return true
        #else
        return false
        #endif
    }

    /// The folder for downloaded engines: `PlantUML` in the app's folder in
    /// Application Support.
    package static func root(applicationSupport: URL, bundleIdentifier: String) -> URL {
        applicationSupport.appendingPathComponent(bundleIdentifier, isDirectory: true).appendingPathComponent("PlantUML", isDirectory: true)
    }

    /// The installed program of the pinned version in `root`, or nil.
    package static func installedProgram(in root: URL) -> URL? {
        let program = root.appendingPathComponent(version, isDirectory: true).appendingPathComponent("plantuml")
        return FileManager.default.isExecutableFile(atPath: program.path) ? program : nil
    }

    package enum InstallError: LocalizedError, Equatable {
        case digestMismatch
        case unpackFailed(String)
        case programMismatch

        package var errorDescription: String? {
            switch self {
            case .digestMismatch: return String(localized: "The downloaded file did not pass its SHA-256 check.")
            case .unpackFailed(let detail): return String(localized: "The download could not be unpacked. \(detail)")
            case .programMismatch: return String(localized: "The unpacked program did not pass its SHA-256 check.")
            }
        }
    }

    /// Checks a downloaded zip file against `archiveDigest`, unpacks it,
    /// checks the program against `programDigest`, and moves it into
    /// `root`. Older versions in `root` are removed. Returns the program.
    package static func install(archive: URL, into root: URL, archiveDigest: String = archiveDigest, programDigest: String = programDigest) throws -> URL {
        guard try sha256(of: archive) == archiveDigest else { throw InstallError.digestMismatch }
        let fileManager = FileManager.default
        try fileManager.createDirectory(at: root, withIntermediateDirectories: true)
        let staging = root.appendingPathComponent(".staging-\(UUID().uuidString)", isDirectory: true)
        defer { try? fileManager.removeItem(at: staging) }
        try fileManager.createDirectory(at: staging, withIntermediateDirectories: false)

        let ditto = Process()
        ditto.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
        ditto.arguments = ["-x", "-k", archive.path, staging.path]
        let errors = Pipe()
        ditto.standardError = errors
        ditto.standardOutput = FileHandle.nullDevice
        try ditto.run()
        let message = String(decoding: errors.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        ditto.waitUntilExit()
        let program = staging.appendingPathComponent("plantuml")
        guard ditto.terminationStatus == 0, fileManager.fileExists(atPath: program.path) else { throw InstallError.unpackFailed(message) }
        guard try sha256(of: program) == programDigest else { throw InstallError.programMismatch }
        try fileManager.setAttributes([.posixPermissions: 0o755], ofItemAtPath: program.path)

        let target = root.appendingPathComponent(version, isDirectory: true)
        try? fileManager.removeItem(at: target)
        try fileManager.createDirectory(at: target, withIntermediateDirectories: true)
        try fileManager.moveItem(at: program, to: target.appendingPathComponent("plantuml"))
        for old in (try? fileManager.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)) ?? [] where old.lastPathComponent != version && !old.lastPathComponent.hasPrefix(".staging-") {
            try? fileManager.removeItem(at: old)
        }
        return target.appendingPathComponent("plantuml")
    }

    /// The size of the downloaded engines in `root`, in bytes.
    package static func size(of root: URL) -> Int64 {
        guard let files = FileManager.default.enumerator(at: root, includingPropertiesForKeys: [.fileSizeKey]) else { return 0 }
        var total: Int64 = 0
        for case let file as URL in files { total += Int64((try? file.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0) }
        return total
    }

    /// The SHA-256 digest of a file in lower-case hex, read in parts.
    package static func sha256(of file: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: file)
        defer { try? handle.close() }
        var hash = SHA256()
        while let chunk = try handle.read(upToCount: 1 << 20), !chunk.isEmpty { hash.update(data: chunk) }
        return hash.finalize().map { String(format: "%02x", $0) }.joined()
    }
}
