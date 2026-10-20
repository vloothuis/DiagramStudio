// Makes an app the default editor for content types.
// Usage: swift set-default-editor.swift <app path> <content type>...
import AppKit
import UniformTypeIdentifiers

let arguments = Array(CommandLine.arguments.dropFirst())
guard arguments.count > 1 else {
    FileHandle.standardError.write("Usage: set-default-editor.swift <app path> <content type>...\n".data(using: .utf8)!)
    exit(2)
}
let appURL = URL(fileURLWithPath: arguments[0])
var failed = false
for identifier in arguments.dropFirst() {
    guard let type = UTType(identifier) else {
        FileHandle.standardError.write("Unknown content type \(identifier)\n".data(using: .utf8)!)
        failed = true
        continue
    }
    let done = DispatchSemaphore(value: 0)
    NSWorkspace.shared.setDefaultApplication(at: appURL, toOpen: type) { error in
        if let error {
            FileHandle.standardError.write("Could not set default for \(identifier): \(error.localizedDescription)\n".data(using: .utf8)!)
            failed = true
        } else {
            print("Default editor for \(identifier): \(appURL.lastPathComponent)")
        }
        done.signal()
    }
    done.wait()
}
exit(failed ? 1 : 0)
