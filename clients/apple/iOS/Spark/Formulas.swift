import SwiftUI
import WebKit

/// Draws TeX with the same KaTeX as the Mac, in one hidden web view that reaches no network.
/// A formula that cannot be drawn stays as its TeX.
@Observable final class Formulas {
    static let shared = Formulas()

    struct Drawn {
        let image: UIImage
        /// How far it reaches below the line.
        let depth: Double
    }

    private struct Key: Hashable {
        let tex: String
        let display: Bool
        let size: Double
        let color: String
    }

    private var drawn = [Key: Drawn]()
    @ObservationIgnored private var asked = Set<Key>()
    @ObservationIgnored private var waiting = [Key]()
    @ObservationIgnored private var work: Task<Void, Never>?
    @ObservationIgnored private var page: WKWebView?
    /// Counts how often everything was forgotten.
    @ObservationIgnored private var round = 0
    /// The system blurs a page along the edges of the screen, so the formula stands away from them.
    private static let inset = 160.0

    /// The picture when it is ready. Asking for it starts the drawing.
    func drawing(_ tex: String, display: Bool, size: Double, color: UIColor) -> Drawn? {
        let key = Key(tex: tex, display: display, size: (size * 2).rounded() / 2, color: color.css)
        if let found = drawn[key] { return found }
        if tex.count <= 4000, asked.insert(key).inserted {
            waiting.append(key)
            if work == nil { work = Task { await draw() } }
        }
        return nil
    }

    /// Drops every formula, also the last one that stands in the hidden page. What is still on the screen asks again.
    func forget() {
        round += 1
        (drawn, asked, waiting) = ([:], [], [])
        // Outside its window the page would never answer, so what is being drawn drops it afterwards.
        if work == nil { dropPage() }
    }

    private func dropPage() {
        page?.removeFromSuperview()
        page = nil
    }

    private func draw() async {
        defer { work = nil }
        if asked.count > 2000 { (asked, drawn) = (Set(waiting), [:]) }
        var losses = 0
        while !waiting.isEmpty {
            guard losses < 3, let page = await ready() else {
                // Another formula tries again.
                asked.subtract(waiting)
                return waiting = []
            }
            // Every arrival lays the article out again, so several come together.
            let some = waiting.prefix(24)
            waiting.removeFirst(some.count)
            let mine = round
            var new = [Key: Drawn]()
            for key in some where mine == round { new[key] = await draw(key, on: page) }
            guard mine == round else {
                dropPage()
                continue
            }
            drawn.merge(new) { $1 }
            // The system may end the page's process to win memory. Its formulas then need a new page.
            if new.count < some.count, (try? await page.evaluateJavaScript("1")) == nil {
                dropPage()
                guard mine == round else { continue }
                waiting = some.filter { new[$0] == nil } + waiting
                losses += 1
            }
        }
    }

    private func draw(_ key: Key, on page: WKWebView) async -> Drawn? {
        let arguments: [String: Any] = ["tex": key.tex, "display": key.display, "size": key.size, "color": key.color]
        guard let size = try? await page.callAsyncJavaScript("return await draw(tex, display, size, color)", arguments: arguments, contentWorld: .page)
                as? [String: Double], let width = size["width"], let height = size["height"], let depth = size["depth"],
              width > 0, height > 0, width <= page.bounds.width - Self.inset, height <= page.bounds.height - Self.inset else { return nil }
        let picture = WKSnapshotConfiguration()
        picture.rect = CGRect(x: Self.inset, y: Self.inset, width: width.rounded(.up), height: height.rounded(.up))
        return (try? await page.takeSnapshot(configuration: picture)).map { Drawn(image: $0, depth: depth) }
    }

    private func ready() async -> WKWebView? {
        if let page { return page }
        guard let style = Self.text("math", "css"), let script = Self.text("math", "js"),
              let window = UIApplication.shared.connectedScenes.compactMap({ ($0 as? UIWindowScene)?.keyWindow }).first else { return nil }
        let setup = WKWebViewConfiguration()
        setup.websiteDataStore = .nonPersistent()
        let view = WKWebView(frame: CGRect(x: 0, y: 0, width: 2400, height: 1200), configuration: setup)
        view.isOpaque = false
        view.backgroundColor = .clear
        view.scrollView.backgroundColor = .clear
        view.scrollView.contentInsetAdjustmentBehavior = .never
        view.isUserInteractionEnabled = false
        view.accessibilityElementsHidden = true
        // Behind everything else. Outside a window it would not draw.
        window.insertSubview(view, at: 0)
        view.loadHTMLString(Self.html(style, script), baseURL: nil)
        for _ in 0..<100 {
            if (try? await view.evaluateJavaScript("typeof draw === 'function' && typeof katex === 'object'")) as? Bool == true {
                page = view
                return view
            }
            try? await Task.sleep(for: .milliseconds(50))
        }
        view.removeFromSuperview()
        return nil
    }

    private static func text(_ name: String, _ type: String) -> String? {
        Bundle.main.url(forResource: name, withExtension: type).flatMap { try? String(contentsOf: $0, encoding: .utf8) }
    }

    private static func html(_ style: String, _ script: String) -> String {
        """
        <!doctype html><html><head><meta charset="utf-8">
        <meta http-equiv="Content-Security-Policy" content="default-src 'none'; style-src 'unsafe-inline'; script-src 'unsafe-inline'; font-src data:">
        <meta name="viewport" content="width=device-width, initial-scale=1">
        <style>\(style)
        html,body{margin:0;padding:0;background:transparent;overflow:hidden}
        #box{position:absolute;left:\(inset)px;top:\(inset)px;white-space:nowrap;padding:2px 1px}
        #box .katex{font-size:1.1em}
        #box .katex-display{margin:0;display:inline-block}
        #line{display:inline-block;width:0;height:0}
        </style><script>\(script)</script><script>
        async function draw(tex, display, size, color) {
          document.body.innerHTML = '<div id="box"><span id="line"></span><span id="tex"></span></div>'
          const box = document.getElementById('box')
          box.style.fontSize = size + 'px'
          box.style.color = color
          katex.render(tex, document.getElementById('tex'),
            {displayMode: display, trust: false, throwOnError: true, maxSize: 20, maxExpand: 600, output: 'html'})
          await document.fonts.ready
          // KaTeX puts the number of an equation at the right end, over a line that fills the box.
          const number = box.querySelector('.tag')
          if (number) number.parentElement.style.paddingRight = (number.getBoundingClientRect().width + size) + 'px'
          await new Promise(done => requestAnimationFrame(() => requestAnimationFrame(done)))
          const all = box.getBoundingClientRect(), line = document.getElementById('line').getBoundingClientRect()
          return {width: all.width, height: all.height, depth: all.bottom - line.bottom}
        }
        </script></head><body></body></html>
        """
    }
}

private extension UIColor {
    var css: String {
        var (red, green, blue, alpha) = (CGFloat(0), CGFloat(0), CGFloat(0), CGFloat(0))
        getRed(&red, green: &green, blue: &blue, alpha: &alpha)
        return String(format: "#%02x%02x%02x", Int((red * 255).rounded()), Int((green * 255).rounded()), Int((blue * 255).rounded()))
    }
}
