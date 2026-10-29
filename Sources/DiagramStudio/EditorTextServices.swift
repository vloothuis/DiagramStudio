import WebKit

/// The macOS text services that each editor offers. The Markdown editor holds
/// prose; the source editor and the inspector hold diagram code.
///
/// Spelling and substitutions follow the page: WebKit checks spelling and
/// replaces quotes, dashes and text only in elements whose `spellcheck` is on.
/// The Markdown page turns it on for text and off for code; CodeMirror turns
/// it off. Writing Tools (Apple Intelligence, macOS 15.1 and later) follows
/// the web view's configuration, which this type sets.
enum EditorTextServices {
    enum Text {
        case prose
        case code
    }

    /// WebKit checks spelling as you type in the Markdown editor until the
    /// user turns it off in Edit > Spelling and Grammar. Smart quotes, smart
    /// dashes and text replacement follow the system settings until the user
    /// changes them in Edit > Substitutions.
    static func registerDefaults() {
        UserDefaults.standard.register(defaults: ["WebContinuousSpellCheckingEnabled": true])
    }

    /// Sets the Writing Tools behaviour of a new editor web view.
    ///
    /// Prose gets the complete experience: Proofread and Rewrite change the
    /// text in place, with their animations, and ProseMirror reads the
    /// changed text as an edit that ⌘Z undoes. Code gets none: a rewrite or a
    /// proofread changes keywords and arrows and breaks the diagram, as the
    /// spelling checker would, so the editor does not offer Writing Tools.
    static func configure(_ configuration: WKWebViewConfiguration, for text: Text) {
        guard #available(macOS 15.0, *) else { return }
        configuration.writingToolsBehavior = writingToolsBehavior(for: text)
    }

    @available(macOS 15.0, *)
    static func writingToolsBehavior(for text: Text) -> NSWritingToolsBehavior {
        switch text {
        case .prose: .complete
        case .code: .none
        }
    }
}
