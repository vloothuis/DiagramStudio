// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "DiagramStudio",
    platforms: [.macOS(.v14)],
    products: [.executable(name: "DiagramStudio", targets: ["DiagramStudio"])],
    targets: [
        .executableTarget(name: "DiagramStudio", resources: [.copy("Resources/Milkdown"), .copy("Resources/Mermaid"), .copy("Resources/Document")]),
        .testTarget(name: "DiagramStudioTests", dependencies: ["DiagramStudio"])
    ]
)
