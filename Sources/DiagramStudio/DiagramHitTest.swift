import DiagramStudioCore
import WebKit

/// Finds the diagram element under a click, so the app can show its source.
///
/// The preview and the Markdown cards show a diagram as an image, which
/// tells the page nothing about its parts. On a click the page reports the
/// point as a fraction of the image. The app then lays out a copy of the
/// same sanitised SVG, inline and invisible, in a closed shadow root at the
/// same size, asks WebKit which elements are under the point, and removes
/// the copy again in the same script, so it is never drawn and VoiceOver
/// never sees it. The copy has no images and no links, so it loads
/// nothing. The page's Content Security Policy blocks scripts and event
/// handlers, which `SVGSanitizer` has removed already.
///
/// The script runs in a content world of its own, so the page's scripts
/// cannot change what it reports.
enum DiagramHitTest {
    static let world = WKContentWorld.world(name: "DiagramHitTest")

    /// The elements under the point (`x`, `y`), as fractions of the
    /// diagram's width and height, from the topmost down. Each is a chain
    /// from the element up to the root `svg`. Nil when the SVG cannot be read.
    @MainActor
    static func hits(in webView: WKWebView, svg: String, x: Double, y: Double) async -> [[DiagramHitElement]]? {
        guard x.isFinite, y.isFinite else { return nil }
        guard x >= 0, x <= 1, y >= 0, y <= 1 else { return nil }
        let value = try? await webView.callAsyncJavaScript(script, arguments: ["svg": svg, "x": x, "y": y], in: nil, contentWorld: world)
        guard let chains = value as? [[[String: Any]]] else { return nil }
        return chains.map { $0.map(DiagramHitElement.init(json:)) }
    }

    /// Lays out the copy with the point at the middle of the page's window,
    /// where `elementsFromPoint` can see it. A copy larger than the window
    /// does not matter: only the point must be inside.
    static let script = """
        const parsed = new DOMParser().parseFromString(svg, 'image/svg+xml')
        const root = parsed.documentElement
        if (!root || root.localName !== 'svg' || parsed.getElementsByTagName('parsererror').length) return null
        for (const element of [...root.querySelectorAll('script, image, img, feImage, iframe, object, embed, video, audio, link, style[src]')]) element.remove()
        for (const element of [...root.querySelectorAll('*')]) {
          for (const attribute of [...element.attributes]) {
            const name = attribute.localName.toLowerCase()
            if (name.startsWith('on') || ((name === 'href' || name === 'src') && !attribute.value.trim().startsWith('#'))) element.removeAttributeNode(attribute)
          }
        }
        const box = root.viewBox?.baseVal
        const width = box?.width || parseFloat(root.getAttribute('width')) || 0
        const height = box?.height || parseFloat(root.getAttribute('height')) || 0
        if (!(width > 0) || !(height > 0)) return null
        const cx = Math.floor(window.innerWidth / 2)
        const cy = Math.floor(window.innerHeight / 2)
        const host = document.createElement('div')
        host.setAttribute('aria-hidden', 'true')
        host.style.cssText = `all: initial; position: fixed; left: ${cx - x * width}px; top: ${cy - y * height}px; width: ${width}px; height: ${height}px; opacity: 0; pointer-events: auto; z-index: 2147483647; contain: strict; overflow: visible`
        const shadow = host.attachShadow({ mode: 'closed' })
        const copy = document.importNode(root, true)
        copy.setAttribute('width', String(width))
        copy.setAttribute('height', String(height))
        copy.style.display = 'block'
        shadow.append(copy)
        document.documentElement.append(host)
        // The engines name the ends of a link by the ids of other elements.
        const nameOf = (value) => {
          if (!value) return null
          const target = [...copy.querySelectorAll('[id], [data-entity-uid]')].find(element => element.id === value || element.getAttribute('data-entity-uid') === value)
          return target?.getAttribute('data-qualified-name') ?? null
        }
        const describe = (element) => {
          const attributes = {}
          for (const attribute of element.attributes) {
            const name = attribute.localName
            if (name === 'name' || (name.startsWith('data-') && name !== 'data-points')) attributes[name] = attribute.value.slice(0, 500)
          }
          for (const end of ['data-entity-1', 'data-entity-2']) {
            const name = nameOf(attributes[end])
            if (name) attributes[`${end}-name`] = name
          }
          return { tag: element.localName, id: element.id || '', classes: [...element.classList], attributes }
        }
        try {
          // Thin and dashed lines are hard to hit, so when nothing is under
          // the point, the points around it count too.
          let found = []
          const around = [[0, 0]]
          for (const radius of [1, 2, 3, 4]) {
            for (const [dx, dy] of [[-1, 0], [1, 0], [0, -1], [0, 1], [-1, -1], [1, -1], [-1, 1], [1, 1]]) around.push([dx * radius, dy * radius])
          }
          for (const [dx, dy] of around) {
            found = (shadow.elementsFromPoint?.(cx + dx, cy + dy) ?? []).filter(element => copy.contains(element) && element !== copy).slice(0, 4)
            if (found.length) break
          }
          return found.map(element => {
            const chain = []
            for (let node = element; node; node = node.parentElement) {
              chain.push(describe(node))
              if (node === copy) break
            }
            // The text that was clicked, for notes, labels and actions.
            if (element.children.length === 0 && element.textContent.trim()) chain[0].attributes.text = element.textContent.trim().slice(0, 200)
            return chain
          })
        } finally {
          host.remove()
        }
        """
}

extension DiagramHitElement {
    init(json: [String: Any]) {
        self.init(tag: json["tag"] as? String ?? "", id: json["id"] as? String ?? "",
                  classes: json["classes"] as? [String] ?? [], attributes: json["attributes"] as? [String: String] ?? [:])
    }
}
