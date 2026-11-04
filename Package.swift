// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "DiagramStudio",
    platforms: [.macOS(.v14)],
    products: [.executable(name: "DiagramStudio", targets: ["DiagramStudio"])],
    targets: [
        // Code and web assets that the app and the Quick Look extension share.
        .target(name: "DiagramStudioCore", resources: [.copy("Resources/Milkdown"), .copy("Resources/Mermaid"), .copy("Resources/PlantUML"), .copy("Resources/Pandoc"), .copy("Resources/Document"), .copy("Resources/Preview"), .copy("Resources/Notices"), .copy("Resources/Themes"), .copy("Resources/Scripts"), .copy("Resources/Vale"), .copy("Resources/PlantUMLNative"), .copy("Resources/Assistant")]),
        .executableTarget(name: "DiagramStudio", dependencies: ["DiagramStudioCore"]),
        // The Quick Look preview extension. Its entry point is NSExtensionMain;
        // build-app.sh packages it as an .appex in the app.
        .executableTarget(name: "DiagramStudioQuickLook", dependencies: ["DiagramStudioCore"],
                          linkerSettings: [.unsafeFlags(["-Xlinker", "-e", "-Xlinker", "_NSExtensionMain"]), .linkedFramework("QuickLookUI")]),
        // The Spotlight import extension, packaged in the same way.
        .executableTarget(name: "DiagramStudioSpotlight", dependencies: ["DiagramStudioCore"],
                          linkerSettings: [.unsafeFlags(["-Xlinker", "-e", "-Xlinker", "_NSExtensionMain"]), .linkedFramework("CoreSpotlight")]),
        .testTarget(name: "DiagramStudioTests", dependencies: ["DiagramStudio", "DiagramStudioCore"], resources: [.copy("Fixtures")])
    ]
)
