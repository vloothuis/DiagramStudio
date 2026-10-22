// Writes the layers of the Icon Composer icon from the app icon's SVG.
// Each group of AppIcon.svg with one of the names below becomes an SVG file
// in the icon's Assets folder, with the gradients it uses and without its
// shadow filter: macOS draws the shadows, the glass and the icon's shape.
// The layer's canvas is the icon's body, the 824 px rounded square at
// 100 px from each side, scaled to 1024 px, as Icon Composer expects.
//
// Usage: make-icon-layers <AppIcon.svg> <AppIcon.icon>
// build-app.sh runs it on a copy of Resources/AppIcon.icon before actool
// compiles that copy. Run it on Resources/AppIcon.icon itself to open the
// icon in Icon Composer; the Assets folder is not in git.
import Foundation

let arguments = Array(CommandLine.arguments.dropFirst())
guard arguments.count == 2 else {
    print("Usage: make-icon-layers <AppIcon.svg> <AppIcon.icon>")
    exit(1)
}
let layers = ["connectors", "shapes"]
let source = URL(fileURLWithPath: arguments[0])
let assets = URL(fileURLWithPath: arguments[1]).appendingPathComponent("Assets")

do {
    let document = try XMLDocument(contentsOf: source, options: [])
    guard let root = document.rootElement() else { throw CocoaError(.fileReadCorruptFile) }
    let gradients = try root.nodes(forXPath: "//*[local-name()='linearGradient' or local-name()='radialGradient']")
    try FileManager.default.createDirectory(at: assets, withIntermediateDirectories: true)
    for name in layers {
        guard let group = try root.nodes(forXPath: "//*[local-name()='g'][@id='\(name)']").first?.copy() as? XMLElement else {
            print("\(source.path) has no group with the id \(name).")
            exit(1)
        }
        for attribute in ["id", "filter", "clip-path"] { group.removeAttribute(forName: attribute) }
        let svg = XMLElement(name: "svg")
        svg.addNamespace(XMLNode.namespace(withName: "", stringValue: "http://www.w3.org/2000/svg") as! XMLNode)
        for (key, value) in [("width", "1024"), ("height", "1024"), ("viewBox", "100 100 824 824")] {
            svg.addAttribute(XMLNode.attribute(withName: key, stringValue: value) as! XMLNode)
        }
        let defs = XMLElement(name: "defs")
        for case let gradient as XMLElement in gradients { defs.addChild(gradient.copy() as! XMLNode) }
        svg.addChild(defs)
        svg.addChild(group)
        let layer = XMLDocument(rootElement: svg)
        layer.characterEncoding = "UTF-8"
        try layer.xmlData(options: [.nodePrettyPrint]).write(to: assets.appendingPathComponent("\(name).svg"))
    }
} catch {
    print("Cannot write the icon layers: \(error.localizedDescription)")
    exit(1)
}
