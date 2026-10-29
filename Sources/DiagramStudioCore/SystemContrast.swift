import AppKit
import os

/// Whether macOS increases contrast, from System Settings > Accessibility >
/// Display > Increase contrast. Renders read it from any thread, so it keeps
/// the value behind a lock. It reads the value again when the system posts
/// `accessibilityDisplayOptionsDidChangeNotification`, and then posts
/// `didChangeNotification` on the main thread, so open documents can
/// render again.
package enum SystemContrast {
    /// Posted on `NotificationCenter.default` after the value changed.
    package static let didChangeNotification = Notification.Name("DiagramStudioSystemContrastDidChange")

    private struct State {
        var system = false
        /// A value that the debug control server sets in place of the system's.
        var override: Bool?
    }

    private static let state = OSAllocatedUnfairLock(initialState: State())

    /// Reads the value and starts to observe the system's changes, once.
    private static let started: Bool = {
        let increased = NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast
        state.withLock { $0.system = increased }
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification, object: nil, queue: .main) { _ in
            update { $0.system = NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast }
        }
        return true
    }()

    /// Starts to observe the system setting. The app calls it at launch on
    /// the main thread; the first read of `isIncreased` calls it otherwise.
    package static func start() { _ = started }

    /// Whether the system increases contrast, or the debug override.
    package static var isIncreased: Bool {
        start()
        return state.withLock { $0.override ?? $0.system }
    }

    /// Replaces the system's value for this process, or with nil follows the
    /// system again. It does not change the system setting. For the debug
    /// control server.
    package static func setOverride(_ value: Bool?) {
        start()
        update { $0.override = value }
    }

    private static func update(_ change: (inout State) -> Void) {
        let (old, new) = state.withLock { state -> (Bool, Bool) in
            let old = state.override ?? state.system
            change(&state)
            return (old, state.override ?? state.system)
        }
        guard old != new else { return }
        if Thread.isMainThread {
            NotificationCenter.default.post(name: didChangeNotification, object: nil)
        } else {
            DispatchQueue.main.async { NotificationCenter.default.post(name: didChangeNotification, object: nil) }
        }
    }
}
