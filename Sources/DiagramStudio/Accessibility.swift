import AppKit
import SwiftUI

/// Asks VoiceOver to read a message that appears without the focus moving
/// to it, such as a render error or the result of a copy. Each subject, such
/// as one diagram, reads a message once until it changes or is cleared, so
/// a diagram that keeps failing while you type is not read again and again.
@MainActor
enum AccessibilityAnnouncer {
    private static var lastMessages: [String: String] = [:]
    #if DEBUG
    /// The latest announcements, for the debug server.
    private(set) static var history: [String] = []
    #endif

    static func announce(_ message: String, about subject: String, in window: NSWindow? = nil) {
        guard lastMessages[subject] != message else { return }
        lastMessages[subject] = message
        #if DEBUG
        history = Array((history + [message]).suffix(50))
        #endif
        let userInfo: [NSAccessibility.NotificationUserInfoKey: Any] = [
            .announcement: message, .priority: NSAccessibilityPriorityLevel.medium.rawValue,
        ]
        NSAccessibility.post(element: window ?? NSApp.mainWindow ?? NSApp as Any, notification: .announcementRequested, userInfo: userInfo)
    }

    /// Lets the subject's next message be read, also when it is the same.
    static func clear(_ subject: String) {
        lastMessages[subject] = nil
    }
}

/// Settings > Editor text size: the size of the text in the Markdown editor
/// and the source editors, for people who need larger text. macOS has no
/// Dynamic Type for Mac apps, so the app has its own setting. It zooms the
/// editor pages, as ⌘+ does in Safari.
enum EditorTextSize {
    static let key = "editorTextSize"
    static let sizes: [(name: LocalizedStringResource, scale: Double)] = [("Default", 1), ("Large", 1.25), ("Larger", 1.5), ("Largest", 2)]
}
