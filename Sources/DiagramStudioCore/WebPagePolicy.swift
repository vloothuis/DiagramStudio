import AppKit
import WebKit

/// Keeps each of the app's web views on the page the app loaded in it. The
/// pages show content from documents that other people send, so a link or a
/// script must not replace the page with another one. A link that the user
/// clicks to a web page or mail address opens in the default app instead;
/// every other navigation is cancelled, also a file dropped on the view.
/// Each page also has a content security policy that allows only its own
/// bundled scripts and loads nothing from the network.
package enum WebPagePolicy {
    package enum Decision: Equatable {
        case allow
        case cancel
        case openInDefaultApp(URL)
    }

    package static let externalSchemes: Set = ["http", "https", "mailto"]

    /// Decides a navigation to `url` in a web view that shows `page`. The page
    /// may load and move to its own fragments, such as a heading.
    package static func decision(for url: URL?, page: URL?, isLinkClick: Bool) -> Decision {
        guard let url else { return .cancel }
        if let page, withoutFragment(url) == withoutFragment(page) { return .allow }
        if isLinkClick, let scheme = url.scheme?.lowercased(), externalSchemes.contains(scheme) { return .openInDefaultApp(url) }
        return .cancel
    }

    /// Applies the decision for a navigation action, and opens a clicked link
    /// in the default app.
    @MainActor
    package static func decide(_ action: WKNavigationAction, page: URL?, decisionHandler: (WKNavigationActionPolicy) -> Void) {
        switch decision(for: action.request.url, page: page, isLinkClick: action.navigationType == .linkActivated) {
        case .allow:
            decisionHandler(.allow)
        case .cancel:
            decisionHandler(.cancel)
        case .openInDefaultApp(let url):
            decisionHandler(.cancel)
            NSWorkspace.shared.open(url)
        }
    }

    /// The bundled page in a resource folder, such as `Milkdown`.
    package static func bundledPage(_ folder: String) -> URL? {
        Bundle.module.url(forResource: "index", withExtension: "html", subdirectory: folder)
    }

    /// The URL without its fragment, with a file path in its standard form.
    private static func withoutFragment(_ url: URL) -> String? {
        let url = url.isFileURL ? URL(fileURLWithPath: url.standardizedFileURL.path).withQuery(of: url) : url
        var components = URLComponents(url: url, resolvingAgainstBaseURL: true)
        components?.fragment = nil
        return components?.string
    }
}

private extension URL {
    func withQuery(of other: URL) -> URL {
        guard let query = URLComponents(url: other, resolvingAgainstBaseURL: true)?.percentEncodedQuery,
              var components = URLComponents(url: self, resolvingAgainstBaseURL: true) else { return self }
        components.percentEncodedQuery = query
        return components.url ?? self
    }
}
