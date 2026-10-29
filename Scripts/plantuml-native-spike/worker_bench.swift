// Spike: times the app's current PlantUML engine (PlantUMLEngine.swift: the
// @plantuml/core worker in a hidden WKWebView) on the same cases as
// native_spike.py. It is compiled together with the app's own engine
// sources by worker-bench.sh; the app itself is not involved. The process
// never shows a window and never becomes the active app.
//
// Usage: worker-bench <cases.txt> <examples.md> <outdir>
//        worker-bench --render <cases.txt> <outdir> [theme]
// --render renders each case once, light, with a DiagramTheme raw value
// (default classic), into <outdir>/<name>.svg or <name>.txt with the error.
import AppKit
import WebKit

/// SwiftPM generates Bundle.module for the package; this build points it at
/// a folder that holds a copy of the bundled `PlantUML` resources.
extension Bundle {
    static let module: Bundle = {
        guard let path = ProcessInfo.processInfo.environment["PLANTUML_RESOURCES"], let bundle = Bundle(path: path) else {
            fatalError("Set PLANTUML_RESOURCES to a folder that contains PlantUML/index.html")
        }
        return bundle
    }()
}

func parseCases(_ text: String) -> [(String, String)] {
    var cases: [(String, String)] = []
    var name: String?
    var lines: [String] = []
    for line in text.components(separatedBy: "\n") {
        if line.hasPrefix("### ") {
            if let name { cases.append((name, lines.joined(separator: "\n"))) }
            name = String(line.dropFirst(4)); lines = []
        } else { lines.append(line) }
    }
    if let name { cases.append((name, lines.joined(separator: "\n"))) }
    return cases
}

func markdownFences(_ text: String, prefix: String) -> [(String, String)] {
    var cases: [(String, String)] = []
    var inside = false
    var lines: [String] = []
    for line in text.components(separatedBy: "\n") {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        if !inside, trimmed.lowercased().hasPrefix("```plantuml") { inside = true; lines = []; continue }
        if inside, trimmed == "```" { inside = false; cases.append(("\(prefix)-\(cases.count + 1)", lines.joined(separator: "\n"))); continue }
        if inside { lines.append(line) }
    }
    return cases
}

func footprintMB(_ pid: pid_t) -> Double {
    var info = rusage_info_v4()
    let status = withUnsafeMutablePointer(to: &info) {
        $0.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(pid, RUSAGE_INFO_V4, $0) }
    }
    return status == 0 ? Double(info.ri_phys_footprint) / 1_048_576 : -1
}

func ms(since start: ContinuousClock.Instant) -> Double {
    let d = ContinuousClock.now - start
    return Double(d.components.seconds) * 1000 + Double(d.components.attoseconds) / 1e15
}

func load() -> String {
    var averages = [Double](repeating: 0, count: 3)
    getloadavg(&averages, 3)
    return String(format: "load %.0f", averages[0])
}

/// The web content process of the engine's page, found through its private
/// web view property. Memory of the worker counts in this process.
@MainActor
func contentPID(_ engine: PlantUMLEngine) -> pid_t {
    for child in Mirror(reflecting: engine).children where child.label == "webView" {
        if let view = child.value as? WKWebView, let pid = view.value(forKey: "_webProcessIdentifier") as? NSNumber { return pid.int32Value }
    }
    return 0
}

@MainActor
func render(_ engine: PlantUMLEngine, _ source: String) async -> (String, String, Double) {
    let start = ContinuousClock.now
    do {
        let svg = try await engine.svg(for: source, appearance: .light, folder: nil)
        return ("svg", svg, ms(since: start))
    } catch {
        return ("error", "\(error)", ms(since: start))
    }
}

@MainActor
func renderOnce(_ args: [String]) async throws {
    let out = URL(fileURLWithPath: args[3])
    try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
    let theme = args.count > 4 ? DiagramTheme(rawValue: args[4]) ?? .classic : .classic
    let engine = PlantUMLEngine()
    for (name, source) in parseCases(try String(contentsOfFile: args[2], encoding: .utf8)) {
        let start = ContinuousClock.now
        var kind = "svg", text: String
        do { text = try await engine.svg(for: source, appearance: .light, theme: theme, folder: nil) } catch { kind = "txt"; text = "\(error)" }
        try text.write(to: out.appendingPathComponent("\(name).\(kind)"), atomically: true, encoding: .utf8)
        print(String(format: "%@: %@ %.0f ms", name, kind == "svg" ? "svg" : "error", ms(since: start))); fflush(stdout)
    }
}

@MainActor
func run() async throws {
    let args = CommandLine.arguments
    if args[1] == "--render" { try await renderOnce(args); return }
    let out = URL(fileURLWithPath: args[3])
    try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
    var cases = markdownFences(try String(contentsOfFile: args[2], encoding: .utf8), prefix: "getting-started")
    cases += parseCases(try String(contentsOfFile: args[1], encoding: .utf8)).filter { !$0.0.hasPrefix("sec-") }
    var report = ""
    func log(_ line: String) { print(line); fflush(stdout); report += line + "\n" }

    log("engine: PlantUMLEngine (app defaults: timeout 20 s, new worker after 50 renders once idle for 2 s, or after 100 renders, page closes after 90 s idle)")
    // Cold: a new engine, page load and worker start to the first SVG.
    for i in 1...3 {
        let engine = PlantUMLEngine()
        let start = ContinuousClock.now
        let (kind, _, _) = await render(engine, cases[0].1)
        let cold = ms(since: start)
        log(String(format: "cold start %d: new engine to first SVG (%@) %.0f ms, %@, web content footprint %.0f MB, %@", i, cases[0].0, cold, kind, footprintMB(contentPID(engine)), load()))
        try await Task.sleep(for: .seconds(1))
    }

    let engine = PlantUMLEngine()
    let start = ContinuousClock.now
    _ = await render(engine, "@startuml\nA -> B\n@enduml")
    let pid = contentPID(engine)
    log(String(format: "engine for the cases: ready after %.0f ms, web content footprint %.0f MB, %@", ms(since: start), footprintMB(pid), load()))
    log("")
    log("| case | result | first ms | second ms | bytes | footprint MB | load |")
    log("|---|---|---|---|---|---|---|")
    var totals = (0.0, 0.0)
    for (name, source) in cases {
        let (kind, text, first) = await render(engine, source)
        let (_, _, second) = await render(engine, source)
        totals.0 += first; totals.1 += second
        try text.write(to: out.appendingPathComponent("\(name).\(kind == "svg" ? "svg" : "txt")"), atomically: true, encoding: .utf8)
        let note = kind == "svg" ? "svg" : "error: " + text.split(whereSeparator: \.isWhitespace).joined(separator: " ").prefix(80)
        log(String(format: "| %@ | %@ | %.0f | %.0f | %d | %.0f | %@ |", name, String(note), first, second, text.utf8.count, footprintMB(contentPID(engine)), String(load().dropFirst(5))))
    }
    log(String(format: "| total | | %.0f | %.0f | | | |", totals.0, totals.1))
    log("")
    var samples: [Int] = []
    var slowest = (0.0, 0)
    let loopStart = ContinuousClock.now
    for i in 0..<100 {
        let (_, _, time) = await render(engine, cases[i % cases.count].1)
        if time > slowest.0 { slowest = (time, i + 1) }
        if (i + 1) % 10 == 0 { samples.append(Int(footprintMB(contentPID(engine)))) }
    }
    let loop = ms(since: loopStart)
    log(String(format: "100 more renders (cycling through the cases): %.0f ms total, %.1f ms average, slowest %.0f ms (render %d), %@", loop, loop / 100, slowest.0, slowest.1, load()))
    log("web content footprint after every 10 renders (MB): \(samples)")
    let warmStart = ContinuousClock.now
    for _ in 0..<50 { _ = await render(engine, cases[0].1) }
    log(String(format: "50 warm renders of %@: %.1f ms average, %@", cases[0].0, ms(since: warmStart) / 50, load()))
    try report.write(to: out.appendingPathComponent("report.md"), atomically: true, encoding: .utf8)
}

let app = NSApplication.shared
app.setActivationPolicy(.prohibited)
Task { @MainActor in
    do { try await run(); exit(0) } catch { print("worker bench failed: \(error)"); exit(1) }
}
app.run()
