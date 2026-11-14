import AppKit
import DiagramStudioCore
import SwiftUI

/// A tab of the Settings window. The window remembers the last tab under
/// `key`, so ⌘, opens it again.
enum SettingsTab: String, CaseIterable, Identifiable {
    case general, diagrams, checks, assistant, reviews

    static let key = "settingsTab"

    var id: String { rawValue }

    var title: String {
        switch self {
        case .general: String(localized: "General")
        case .diagrams: String(localized: "Diagrams")
        case .checks: String(localized: "Checks")
        case .assistant: String(localized: "Assistant")
        case .reviews: String(localized: "Reviews")
        }
    }

    var symbol: String {
        switch self {
        case .general: "gearshape"
        case .diagrams: "point.3.connected.trianglepath.dotted"
        case .checks: "checklist"
        case .assistant: "sparkles"
        case .reviews: "text.bubble"
        }
    }

    /// The tab that the settings name, or General for a missing or unknown value.
    static func stored(in defaults: UserDefaults = .standard) -> SettingsTab {
        defaults.string(forKey: key).flatMap(SettingsTab.init(rawValue:)) ?? .general
    }
}

/// What the Checks tab selects when another part of the app opens it: a
/// style or a checker script, and a rule of the style.
struct ChecksSelection: Equatable {
    var source: ChecksTab.Source
    /// A rule's `Style.Rule`.
    var rule: ValeRule.ID?

    static func style(_ name: String) -> ChecksSelection { ChecksSelection(source: .style(name)) }
    static func script(_ url: URL) -> ChecksSelection { ChecksSelection(source: .script(url)) }

    /// The selection of a rule such as `DiagramStudio.LongSentences`, in its style.
    static func rule(_ id: ValeRule.ID) -> ChecksSelection? {
        guard let dot = id.firstIndex(of: "."), dot != id.startIndex, id.index(after: dot) != id.endIndex else { return nil }
        return ChecksSelection(source: .style(String(id[..<dot])), rule: id)
    }
}

/// Opens Settings at a tab. The findings panel, Edit > Writing Checks >
/// Checks Settings and the debug server open the Checks tab this way. The
/// tab is a setting, which the Settings view reads; a selection waits here
/// until the Checks tab takes it, so it works whether or not the window is
/// open.
@MainActor
final class SettingsNavigation: ObservableObject {
    static let shared = SettingsNavigation()

    private let defaults: UserDefaults
    @Published private(set) var checksRequest: ChecksSelection?

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    var tab: SettingsTab {
        get { SettingsTab.stored(in: defaults) }
        set { defaults.set(newValue.rawValue, forKey: SettingsTab.key) }
    }

    /// Chooses the Checks tab, with a selection to show, and then opens
    /// Settings with `open`, such as SwiftUI's `openSettings`.
    func showChecks(_ selection: ChecksSelection? = nil, open: () -> Void) {
        tab = .checks
        if let selection { checksRequest = selection }
        open()
    }

    /// Chooses the Assistant tab and opens Settings with `open`.
    func showAssistant(open: () -> Void) {
        tab = .assistant
        open()
    }

    /// The selection that waits for the Checks tab, once.
    func takeChecksRequest() -> ChecksSelection? {
        defer { checksRequest = nil }
        return checksRequest
    }
}

/// The Settings window: a tab for each area, as in Safari, Mail and Xcode.
/// Each tab has its own size, and the window takes it. General and
/// Diagrams fit their content; the Checks tab can be resized, and the
/// window remembers its size. See SettingsWindowSize.
struct SettingsView: View {
    @AppStorage(SettingsTab.key) private var tab = SettingsTab.general

    var body: some View {
        TabView(selection: $tab) {
            GeneralSettings()
                .settingsWindow(for: .general)
                .tabItem { Label(SettingsTab.general.title, systemImage: SettingsTab.general.symbol) }
                .tag(SettingsTab.general)
            DiagramsSettings()
                .settingsWindow(for: .diagrams)
                .tabItem { Label(SettingsTab.diagrams.title, systemImage: SettingsTab.diagrams.symbol) }
                .tag(SettingsTab.diagrams)
            ChecksTab()
                .settingsWindow(for: .checks)
                .tabItem { Label(SettingsTab.checks.title, systemImage: SettingsTab.checks.symbol) }
                .tag(SettingsTab.checks)
            AssistantSettings()
                .settingsWindow(for: .assistant)
                .tabItem { Label(SettingsTab.assistant.title, systemImage: SettingsTab.assistant.symbol) }
                .tag(SettingsTab.assistant)
            ReviewerSettings()
                .settingsWindow(for: .reviews)
                .tabItem { Label(SettingsTab.reviews.title, systemImage: SettingsTab.reviews.symbol) }
                .tag(SettingsTab.reviews)
        }
    }
}

/// The size of the Settings window for each tab. SwiftUI sizes the window
/// to the tab and sets its smallest and largest size from the tab's frame,
/// but does not let a Settings window resize. So for the Checks tab the
/// window gets the resizable style and the size that the user gave it last;
/// for the other tabs it loses that style again, and SwiftUI fits it to
/// their content. Settings windows do not zoom or go full screen.
enum SettingsWindowSize {
    /// The setting with the last size of the Checks tab, below the
    /// toolbar, as "{width, height}".
    static let checksKey = "settingsChecksSize"
    /// The smallest size of the Checks tab, below the toolbar.
    static let checksMinimum = CGSize(width: 760, height: 520)
    /// The size of the Checks tab at first, below the toolbar.
    static let checksDefault = CGSize(width: 900, height: 640)

    static func isResizable(_ tab: SettingsTab) -> Bool { tab == .checks }

    /// The style of the window for a tab.
    static func styleMask(_ mask: NSWindow.StyleMask, for tab: SettingsTab) -> NSWindow.StyleMask {
        var mask = mask
        if isResizable(tab) { mask.insert(.resizable) } else { mask.remove(.resizable) }
        return mask
    }

    /// The window's behaviour without full screen. A resizable window can
    /// go full screen unless it is an auxiliary window, which SwiftUI makes
    /// Settings when it shows it again, or has no full screen at all.
    static func collectionBehavior(_ behavior: NSWindow.CollectionBehavior) -> NSWindow.CollectionBehavior {
        var behavior = behavior
        behavior.remove(.fullScreenPrimary)
        if !behavior.contains(.fullScreenAuxiliary) { behavior.insert(.fullScreenNone) }
        return behavior
    }

    /// Whether a window with this style and behaviour can go full screen.
    static func allowsFullScreen(_ mask: NSWindow.StyleMask, _ behavior: NSWindow.CollectionBehavior) -> Bool {
        if behavior.contains(.fullScreenPrimary) { return true }
        return mask.contains(.resizable) && behavior.isDisjoint(with: [.fullScreenNone, .fullScreenAuxiliary])
    }

    /// The size that the Checks tab had last, or nil.
    static func storedChecksSize(in defaults: UserDefaults = .standard) -> CGSize? {
        guard let text = defaults.string(forKey: checksKey) else { return nil }
        let size = NSSizeFromString(text)
        guard size.width.isFinite, size.height.isFinite, size.width > 0, size.height > 0 else { return nil }
        return size
    }

    static func storeChecksSize(_ size: CGSize, in defaults: UserDefaults = .standard) {
        defaults.set(NSStringFromSize(size), forKey: checksKey)
    }

    /// The size that the Checks tab gets: the stored size or the default,
    /// at least the minimum and at most `limit`, the room on the screen.
    static func checksSize(stored: CGSize?, limit: CGSize?) -> CGSize {
        var size = stored ?? checksDefault
        if let limit {
            size.width = min(size.width, limit.width)
            size.height = min(size.height, limit.height)
        }
        return CGSize(width: max(size.width, checksMinimum.width), height: max(size.height, checksMinimum.height))
    }
}

extension View {
    /// Gives the Settings window the size behaviour of `tab` while this tab
    /// shows; see SettingsWindowSize.
    func settingsWindow(for tab: SettingsTab) -> some View {
        background(SettingsWindowConfigurator(tab: tab))
    }
}

/// Sets up the Settings window when the view of a tab enters it. SwiftUI
/// shows one tab's view at a time, so the view that enters the window is
/// the selected tab's. For the Checks tab it also saves the size after each
/// resize by the user.
private struct SettingsWindowConfigurator: NSViewRepresentable {
    let tab: SettingsTab

    func makeNSView(context: Context) -> ConfiguringView { ConfiguringView(tab: tab) }
    func updateNSView(_ view: ConfiguringView, context: Context) {}

    final class ConfiguringView: NSView {
        let tab: SettingsTab
        private var observers: [NSObjectProtocol] = []

        init(tab: SettingsTab) {
            self.tab = tab
            super.init(frame: .zero)
        }

        required init?(coder: NSCoder) { nil }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            observers.forEach(NotificationCenter.default.removeObserver)
            observers = []
            guard let window else { return }
            if SettingsWindowSize.isResizable(tab) {
                observers.append(NotificationCenter.default.addObserver(forName: NSWindow.didEndLiveResizeNotification, object: window, queue: .main) { [weak self] _ in
                    MainActor.assumeIsolated {
                        guard let size = self?.bounds.size, size.width > 0, size.height > 0 else { return }
                        SettingsWindowSize.storeChecksSize(size)
                    }
                })
            }
            // SwiftUI sizes the window for the new tab after the view enters it.
            DispatchQueue.main.async { [weak self] in self?.configure() }
        }

        /// The view is the background of the tab, so it has the tab's size.
        private func configure() {
            guard let window else { return }
            applyStyle(to: window)
            guard SettingsWindowSize.isResizable(tab), bounds.width > 0, bounds.height > 0 else { return }
            let content = window.contentRect(forFrameRect: window.frame)
            // The toolbar and the title bar are inside the content.
            let chrome = CGSize(width: content.width - bounds.width, height: content.height - bounds.height)
            let limit = window.screen.map { screen in
                let room = window.contentRect(forFrameRect: screen.visibleFrame).size
                return CGSize(width: room.width - chrome.width, height: room.height - chrome.height)
            }
            let size = SettingsWindowSize.checksSize(stored: SettingsWindowSize.storedChecksSize(), limit: limit)
            guard size != bounds.size else { return }
            let contentSize = CGSize(width: size.width + chrome.width, height: size.height + chrome.height)
            // The top left corner stays, as when the tab changes.
            let frame = window.frameRect(forContentRect: NSRect(x: content.minX, y: content.maxY - contentSize.height,
                                                                width: contentSize.width, height: contentSize.height))
            window.setFrame(frame, display: true, animate: window.isVisible)
        }

        private func applyStyle(to window: NSWindow) {
            let mask = SettingsWindowSize.styleMask(window.styleMask, for: tab)
            if mask != window.styleMask { window.styleMask = mask }
            let behavior = SettingsWindowSize.collectionBehavior(window.collectionBehavior)
            if behavior != window.collectionBehavior { window.collectionBehavior = behavior }
            if let zoom = window.standardWindowButton(.zoomButton), zoom.isEnabled { zoom.isEnabled = false }
        }

        deinit {
            observers.forEach(NotificationCenter.default.removeObserver)
        }
    }
}

/// Settings > General: the size of the editors' text and the render cache.
struct GeneralSettings: View {
    @AppStorage(EditorTextSize.key) private var editorTextSize = 1.0
    @State private var cacheSize = 0

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Picker("Editor text size:", selection: $editorTextSize) {
                ForEach(EditorTextSize.sizes, id: \.scale) { Text($0.name).tag($0.scale) }
            }
            .fixedSize()
            Text("Applies to the Markdown editor and the source editors.")
                .font(.caption).foregroundStyle(.secondary)
            Divider()
            HStack {
                Text("Rendered diagrams are cached on disk: \(ByteCountFormatter.string(fromByteCount: Int64(cacheSize), countStyle: .file))")
                    .foregroundStyle(.secondary)
                Button("Clear Cache") {
                    RenderCache.shared.clear()
                    cacheSize = RenderCache.shared.diskSize()
                }.disabled(cacheSize == 0)
            }
        }
        .settingsPane()
        .onAppear { cacheSize = RenderCache.shared.diskSize() }
    }
}

/// Settings > Diagrams: the theme, Increase Contrast, the appearance and
/// the PlantUML engine.
struct DiagramsSettings: View {
    @AppStorage(DiagramAppearanceSetting.key) private var appearance = DiagramAppearanceSetting.system
    @AppStorage(DiagramTheme.key) private var theme = DiagramTheme.standard
    @AppStorage(DiagramTheme.followsIncreaseContrastKey) private var followsIncreaseContrast = true
    @State private var systemIncreasesContrast = SystemContrast.isIncreased

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Picker("Diagram theme:", selection: $theme) {
                ForEach(DiagramTheme.allCases) { Text($0.displayName).tag($0) }
            }
            .fixedSize()
            .accessibilityLabel(Text("Diagram theme"))
            .accessibilityHint(Text("The colours, fonts and shapes of PlantUML and Mermaid diagrams. A diagram's own settings still apply."))
            Text("Applies to the preview, diagrams in Markdown documents, exports, copies and Quick Look. A diagram's own theme and styles still apply. Classic keeps the look of PlantUML and Mermaid.")
                .font(.caption).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Toggle("Use Increased Contrast when Increase Contrast is on in System Settings", isOn: $followsIncreaseContrast)
                .accessibilityHint(Text("Your chosen theme comes back when Increase Contrast is off."))
            // The picker shows the chosen theme, which stays in the settings;
            // this note names the theme that diagrams use instead.
            if DiagramTheme.effective(chosen: theme, followsIncreaseContrast: followsIncreaseContrast, systemIncreasesContrast: systemIncreasesContrast) != theme {
                Text("Diagrams use Increased Contrast now, because Increase Contrast is on in System Settings. They use \(theme.displayName) again when it is off.")
                    .font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Picker("Diagram appearance:", selection: $appearance) {
                ForEach(DiagramAppearanceSetting.allCases) { Text($0.displayName).tag($0) }
            }
            .fixedSize()
            .accessibilityLabel(Text("Diagram appearance"))
            Text("Applies to the preview and to diagrams in Markdown documents. Exports are always light.")
                .font(.caption).foregroundStyle(.secondary)
            if let native = PlantUMLNativeSupport.shared {
                Divider()
                PlantUMLEngineSettings(native: native)
            }
        }
        .settingsPane()
        .onReceive(NotificationCenter.default.publisher(for: SystemContrast.didChangeNotification)) { _ in
            systemIncreasesContrast = SystemContrast.isIncreased
        }
    }
}

extension View {
    /// The width and padding of a tab with a column of settings. Its height
    /// follows its content, so the window fits each tab.
    func settingsPane() -> some View {
        frame(width: 520, alignment: .leading)
            .fixedSize(horizontal: false, vertical: true)
            .padding(22)
    }
}

/// The PlantUML engine in Settings: the choice, the state of the download
/// of the native engine, and a button to remove it.
struct PlantUMLEngineSettings: View {
    @ObservedObject var native: PlantUMLNativeSupport
    @AppStorage(PlantUMLEngineSetting.key) private var engine = PlantUMLEngineSetting.standard
    @State private var installedSize: Int64 = 0

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Picker("PlantUML engine:", selection: $engine) {
                ForEach(PlantUMLEngineSetting.allCases) { Text($0.displayName).tag($0) }
            }
            .fixedSize()
            .disabled(native.status == .unsupported)
            .accessibilityLabel(Text("PlantUML engine"))
            .onChange(of: engine) { native.settingChanged() }
            Text(description)
                .font(.caption).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            HStack {
                Text(state).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                if case .downloading(let fraction) = native.status {
                    ProgressView(value: fraction ?? 0).frame(width: 120)
                        .accessibilityLabel(Text("Download progress"))
                }
                Spacer()
                if case .failed = native.status {
                    Button("Try Again") { native.startDownload() }
                } else if native.status == .notDownloaded, engine == .native {
                    Button("Download") { native.startDownload() }
                }
                if installedSize > 0 || native.status.isDownloading {
                    Button("Remove Download") {
                        native.remove()
                        engine = .builtIn
                        installedSize = native.installedSize
                    }
                    .accessibilityHint(Text("Removes the native engine and uses the built-in engine."))
                }
            }
            if let reason = native.lastFallback, native.status == .ready {
                Text("The last PlantUML diagram used the built-in engine: \(reason)")
                    .font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .onAppear { installedSize = native.installedSize }
        .onChange(of: native.status) { installedSize = native.installedSize }
    }

    private var description: String {
        guard native.status != .unsupported else { return String(localized: "The native engine needs a Mac with Apple Silicon. PlantUML diagrams use the built-in engine.") }
        let size = ByteCountFormatter.string(fromByteCount: PlantUMLNativeRelease.installedSize, countStyle: .file)
        return String(localized: "The native engine renders PlantUML diagrams much faster. Diagram Studio downloads it from PlantUML's GitHub page when a PlantUML diagram first renders (\(size)). Diagrams that read other files use the built-in engine.")
    }

    private var state: String {
        switch native.status {
        case .unsupported: return ""
        case .notDownloaded: return String(localized: "Not downloaded.")
        case .downloading(let fraction):
            guard let fraction else { return String(localized: "Downloading…") }
            return String(localized: "Downloading: \(fraction.formatted(.percent.precision(.fractionLength(0)))).")
        case .ready:
            return String(localized: "Ready. Uses \(ByteCountFormatter.string(fromByteCount: installedSize, countStyle: .file)).")
        case .failed(let reason):
            return String(localized: "PlantUML diagrams use the built-in engine. \(reason)")
        }
    }
}

extension PlantUMLNativeSupport.Status {
    var isDownloading: Bool {
        if case .downloading = self { return true }
        return false
    }
}
