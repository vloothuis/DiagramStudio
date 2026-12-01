// swift-tools-version: 5.9
import Foundation
import PackageDescription

// Share Live View needs the Tin Can Swift SDK. Set TINCAN_SWIFT_PACKAGE to the
// `swift` directory of a Tin Can checkout (after `just xcframework` there) to
// build it in; without it the app builds without the command.
let tinCanPath = ProcessInfo.processInfo.environment["TINCAN_SWIFT_PACKAGE"].flatMap { $0.isEmpty ? nil : $0 }
let tinCanDependencies: [Package.Dependency] = tinCanPath.map { [.package(path: $0)] } ?? []
let tinCanProducts: [Target.Dependency] = tinCanPath.map {
    [.product(name: "TinCan", package: URL(fileURLWithPath: $0).lastPathComponent)]
} ?? []

// The native Buttermilk editor, behind the "UseButtermilkEditor" default. Set
// BUTTERMILK_PACKAGE to a Buttermilk checkout to build it in; without it the
// app builds with the Milkdown editor only.
let buttermilkPath = ProcessInfo.processInfo.environment["BUTTERMILK_PACKAGE"].flatMap { $0.isEmpty ? nil : $0 }
let buttermilkDependencies: [Package.Dependency] = buttermilkPath.map { [.package(path: $0)] } ?? []
let buttermilkProducts: [Target.Dependency] = buttermilkPath.map { path in
    let package = URL(fileURLWithPath: path).lastPathComponent
    return ["ButtermilkCore", "ButtermilkView", "ButtermilkMarkdown"].map { .product(name: $0, package: package) }
} ?? []

let package = Package(
    name: "DiagramStudio",
    platforms: [.macOS(.v14)],
    products: [.executable(name: "DiagramStudio", targets: ["DiagramStudio"]), .executable(name: "DiagramStudioCLI", targets: ["DiagramStudioCLI"])],
    dependencies: [
        // Anchors that tie review comments to text; see docs/review-design.md.
        .package(url: "https://github.com/vloothuis/swift-textanchor.git", from: "0.1.0"),
    ] + tinCanDependencies + buttermilkDependencies,
    targets: [
        // Code and web assets that the app and the Quick Look extension share.
        .target(name: "DiagramStudioCore", dependencies: [.product(name: "TextAnchor", package: "swift-textanchor")], resources: [.copy("Resources/Milkdown"), .copy("Resources/Mermaid"), .copy("Resources/PlantUML"), .copy("Resources/Pandoc"), .copy("Resources/Document"), .copy("Resources/Preview"), .copy("Resources/Notices"), .copy("Resources/Themes"), .copy("Resources/Scripts"), .copy("Resources/Vale"), .copy("Resources/PlantUMLNative"), .copy("Resources/Assistant"), .copy("Resources/Reviewers")]),
        // The socket protocol of the `diagramstudio` tool; see docs/agent-handoff-design.md.
        .target(name: "DiagramStudioHandoff"),
        // The `diagramstudio` tool. build-app.sh puts it in Contents/Helpers.
        .executableTarget(name: "DiagramStudioCLI", dependencies: ["DiagramStudioHandoff"]),
        .executableTarget(name: "DiagramStudio", dependencies: ["DiagramStudioCore", "DiagramStudioHandoff"] + tinCanProducts + buttermilkProducts),
        // The Quick Look preview extension. Its entry point is NSExtensionMain;
        // build-app.sh packages it as an .appex in the app.
        .executableTarget(name: "DiagramStudioQuickLook", dependencies: ["DiagramStudioCore"],
                          linkerSettings: [.unsafeFlags(["-Xlinker", "-e", "-Xlinker", "_NSExtensionMain"]), .linkedFramework("QuickLookUI")]),
        // The Spotlight import extension, packaged in the same way.
        .executableTarget(name: "DiagramStudioSpotlight", dependencies: ["DiagramStudioCore"],
                          linkerSettings: [.unsafeFlags(["-Xlinker", "-e", "-Xlinker", "_NSExtensionMain"]), .linkedFramework("CoreSpotlight")]),
        .testTarget(name: "DiagramStudioTests", dependencies: ["DiagramStudio", "DiagramStudioCore", "DiagramStudioHandoff", .product(name: "TextAnchor", package: "swift-textanchor")] + buttermilkProducts, resources: [.copy("Fixtures")])
    ]
)
