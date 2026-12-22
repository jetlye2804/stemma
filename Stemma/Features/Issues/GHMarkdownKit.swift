import AppKit
import WebKit

/// WKWebView that never scrolls itself: wheel events go to the detail pane's scroll view.
final class GHWebView: WKWebView {
    override func scrollWheel(with event: NSEvent) { nextResponder?.scrollWheel(with: event) }
}

/// One web view (page JavaScript off, transparent) showing GitHub's rendered HTML; sizes itself to the content height.
/// Mermaid blocks are drawn by the bundled mermaid.js, run by the app in an isolated script world (the page itself stays script-free).
final class GHRenderedView: NSView, WKNavigationDelegate {
    private let web: GHWebView
    private lazy var heightC = heightAnchor.constraint(equalToConstant: 60)
    private var generation = 0
    private var lastWidth: CGFloat = 0
    private var hasMermaid = false
    /// Vendor/mermaid.min.js (mermaid 12.4.0, MIT). Read for each page that has a diagram, not kept: the file is 5 MB.
    private static var mermaidJS: String? { Bundle.main.url(forResource: "mermaid.min", withExtension: "js").flatMap { try? String(contentsOf: $0, encoding: .utf8) } }

    override init(frame: NSRect) {
        let cfg = WKWebViewConfiguration()
        cfg.defaultWebpagePreferences.allowsContentJavaScript = false
        web = GHWebView(frame: .zero, configuration: cfg)
        super.init(frame: frame)
        web.setValue(false, forKey: "drawsBackground")
        web.navigationDelegate = self
        web.translatesAutoresizingMaskIntoConstraints = false
        addSubview(web)
        NSLayoutConstraint.activate([
            web.topAnchor.constraint(equalTo: topAnchor), web.bottomAnchor.constraint(equalTo: bottomAnchor),
            web.leadingAnchor.constraint(equalTo: leadingAnchor), web.trailingAnchor.constraint(equalTo: trailingAnchor), heightC,
        ])
    }
    required init?(coder: NSCoder) { fatalError() }

    func show(html: String) {
        generation += 1
        hasMermaid = html.contains("data-type=\"mermaid\"")
        web.loadHTMLString(html, baseURL: URL(string: "https://github.com"))
    }

    override func layout() {
        super.layout()
        if abs(bounds.width - lastWidth) > 1 { lastWidth = bounds.width; measure() }
    }

    /// Images load late and change the height, so measure a few times (no page JavaScript to observe resizes).
    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        measure()
        let g = generation
        web.evaluateJavaScript("document.addEventListener('toggle', () => { location.href = 'stemma-measure:' }, true); 0", in: nil, in: .defaultClient)
        if hasMermaid { renderMermaid(generation: g) }
        for delay in [0.4, 1.2, 3.0] {
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in if self?.generation == g { self?.measure() } }
        }
    }

    /// Replaces each GitHub mermaid placeholder (spinner + source) with the diagram; on a parse error the source stays visible.
    private func renderMermaid(generation g: Int) {
        guard let js = Self.mermaidJS else { return }
        web.evaluateJavaScript(js + ";0", in: nil, in: .defaultClient) { [weak self] _ in
            guard let self, self.generation == g else { return }
            self.web.callAsyncJavaScript(Self.mermaidRender, arguments: ["hint": String(localized: "Click to enlarge", comment: "Tooltip on a Mermaid diagram in an issue/PR body")], in: nil, in: .defaultClient) { [weak self] _ in
                if self?.generation == g { self?.measure() }
            }
        }
    }

    private static let mermaidRender = """
    mermaid.initialize({startOnLoad: false, securityLevel: 'strict', suppressErrorRendering: true,
                        theme: matchMedia('(prefers-color-scheme: dark)').matches ? 'dark' : 'default',
                        fontFamily: '-apple-system, BlinkMacSystemFont, sans-serif'});
    let n = 0;
    for (const sec of document.querySelectorAll('section[data-type="mermaid"]')) {
      const code = sec.querySelector('[data-plain]')?.getAttribute('data-plain') ?? sec.querySelector('pre')?.textContent;
      if (!code) continue;
      try {
        const { svg } = await mermaid.render('ag-mermaid-' + (n++), code);
        const id = 'ag-mermaid-' + (n - 1);
        const div = document.createElement('div'); div.className = 'mermaid-diagram';
        const a = document.createElement('a'); a.href = 'stemma-mermaid:' + id; a.title = hint; a.innerHTML = svg;
        div.appendChild(a);
        sec.replaceWith(div);
      } catch (e) {}
    }
    """

    #if DEBUG
    var debugHeight: CGFloat { heightC.constant }
    func debugFoldFirst() { web.evaluateJavaScript("document.querySelector('details.card').open = false; 0", in: nil, in: .defaultClient) }
    func debugSnapshot(to path: String, done: @escaping @MainActor () -> Void) {
        web.takeSnapshot(with: nil) { img, _ in
            if let t = img?.tiffRepresentation, let png = NSBitmapImageRep(data: t)?.representation(using: .png, properties: [:]) { try? png.write(to: URL(fileURLWithPath: path)) }
            done()
        }
    }
    #endif

    private func measure() {
        // The body's height, not the document's: the document is never shorter than the view, so the view could not shrink.
        web.evaluateJavaScript("document.body.scrollHeight") { [weak self] v, _ in
            guard let self, let h = (v as? NSNumber)?.doubleValue else { return }
            let target = ceil(CGFloat(h))
            if abs(self.heightC.constant - target) > 0.5 { self.heightC.constant = target }
        }
    }

    func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction,
                 decisionHandler: @escaping @MainActor @Sendable (WKNavigationActionPolicy) -> Void) {
        if navigationAction.request.url?.scheme == "stemma-measure" { decisionHandler(.cancel); measure(); return }   // a comment folded or unfolded
        if let url = navigationAction.request.url, url.scheme == "stemma-mermaid" {   // diagram click → zoom window
            decisionHandler(.cancel)
            let js = "document.getElementById(\(GHMermaidWindow.jsString(url.absoluteString.dropFirst("stemma-mermaid:".count))))?.outerHTML"
            web.evaluateJavaScript(js, in: nil, in: .defaultClient) { r in
                if case .success(let v) = r, let svg = v as? String { GHMermaidWindow.show(svg: svg) }
            }
            return
        }
        if navigationAction.navigationType == .linkActivated, let url = navigationAction.request.url {
            // Web and mail links only: a link in an issue must not open a local file or start a different app.
            if ["http", "https", "mailto"].contains(url.scheme?.lowercased() ?? "") { NSWorkspace.shared.open(url) }
            decisionHandler(.cancel)
        } else { decisionHandler(.allow) }
    }
}

/// One reusable window showing a Mermaid diagram large: pinch or ⌘+ / ⌘− / ⌘0 to zoom, scroll to pan.
final class GHMermaidWindow: NSWindow {
    private static var shared: GHMermaidWindow?
    private let web = ZoomWebView(frame: .zero, configuration: {
        let c = WKWebViewConfiguration(); c.defaultWebpagePreferences.allowsContentJavaScript = false; return c
    }())

    static func jsString(_ s: Substring) -> String { "'" + s.filter { $0.isLetter || $0.isNumber || $0 == "-" } + "'" }

    static func show(svg: String) {
        let w = shared ?? GHMermaidWindow()
        shared = w
        w.web.magnification = 1
        // Mermaid caps the SVG with an inline max-width; lift it so the diagram fills the window and zoom has room.
        w.web.loadHTMLString("<!doctype html><meta name=\"color-scheme\" content=\"light dark\"><style>html,body{margin:0;background:transparent}svg{display:block;width:100%;max-width:none!important;height:auto;padding:20px;box-sizing:border-box}</style>" + svg, baseURL: nil)
        w.makeKeyAndOrderFront(nil)
    }

    private init() {
        super.init(contentRect: NSRect(x: 0, y: 0, width: 960, height: 680), styleMask: [.titled, .closable, .resizable, .miniaturizable], backing: .buffered, defer: false)
        title = String(localized: "Diagram", comment: "Window title for an enlarged Mermaid diagram")
        isReleasedWhenClosed = false
        minSize = NSSize(width: 400, height: 300)
        web.allowsMagnification = true
        web.setValue(false, forKey: "drawsBackground")
        contentView = web
        center()
    }

    private final class ZoomWebView: WKWebView {
        override func performKeyEquivalent(with event: NSEvent) -> Bool {
            guard event.modifierFlags.intersection(.deviceIndependentFlagsMask) == .command else { return super.performKeyEquivalent(with: event) }
            switch event.charactersIgnoringModifiers {
            case "=", "+": magnification = min(magnification * 1.25, 8)
            case "-": magnification = max(magnification / 1.25, 0.25)
            case "0": magnification = 1
            default: return super.performKeyEquivalent(with: event)
            }
            return true
        }
    }
}

/// HTML document for the rendered view: GitHub-like stylesheet (Light/Dark via prefers-color-scheme, app accent for links).
@MainActor
enum GHHTML {
    private static func hex(_ c: NSColor) -> String {
        let s = c.usingColorSpace(.sRGB) ?? c
        return String(format: "#%02x%02x%02x", Int(s.redComponent * 255), Int(s.greenComponent * 255), Int(s.blueComponent * 255))
    }

    static func escape(_ s: String) -> String {
        s.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;").replacingOccurrences(of: ">", with: "&gt;")
    }

    /// Wraps every image that is not already inside a link, so a click opens it full size in the browser.
    static func linkImages(_ html: String) -> String {
        guard let re = try? NSRegularExpression(pattern: #"(<a\s[^>]*>\s*)?(<img\s[^>]*?\bsrc="([^"]+)"[^>]*>)"#, options: [.caseInsensitive]) else { return html }
        let ns = html as NSString
        var out = "", last = 0
        for m in re.matches(in: html, range: NSRange(location: 0, length: ns.length)) {
            out += ns.substring(with: NSRange(location: last, length: m.range.location - last))
            let whole = ns.substring(with: m.range)
            if m.range(at: 1).location != NSNotFound { out += whole }
            else { out += "<a href=\"\(ns.substring(with: m.range(at: 3)))\">\(ns.substring(with: m.range(at: 2)))</a>" }
            last = m.range.location + m.range.length
        }
        return out + ns.substring(from: last)
    }

    static func document(_ sections: [GHSection]) -> String {
        var body = ""
        for s in sections {
            body += "<div class=\"sec\">\(escape(s.title))</div>"
            if s.entries.isEmpty { body += "<p class=\"muted\">\(escape(s.emptyNote))</p>"; continue }
            for e in s.entries {
                let content = e.html.map(linkImages) ?? "<pre>\(escape(e.raw))</pre>"
                if s.plain { body += "<div class=\"md\">\(content)</div>"; continue }
                var meta = ""
                if let u = GHAvatars.imageURL(login: e.login, url: e.avatarURL) { meta += "<img class=\"avatar\" src=\"\(u.absoluteString)\">" }
                meta += "<b>\(escape(e.login))</b>"
                if let b = e.badge { meta += "<span class=\"badge\">\(escape(b))</span>" }
                if let d = e.date { meta += "<span class=\"date\">\(escape(GHKit.relative(d)))</span>" }
                body += "<details class=\"card\" open><summary class=\"meta\">\(meta)</summary><div class=\"md\">\(content)</div></details>"
            }
        }
        return "<!doctype html><html><head><meta charset=\"utf-8\"><meta name=\"color-scheme\" content=\"light dark\"><style>\(css(accent: hex(.controlAccentColor)))</style></head><body>\(body)</body></html>"
    }

    static func css(accent: String) -> String { """
    :root{color-scheme:light dark;--fg:#1f2328;--muted:#656d76;--border:#d0d7de;--code:rgba(129,139,152,.14);--card:rgba(0,0,0,.04);--zebra:rgba(0,0,0,.035);--accent:\(accent)}
    @media (prefers-color-scheme:dark){:root{--fg:#e6edf3;--muted:#8d96a0;--border:#3d444d;--code:rgba(110,118,129,.35);--card:rgba(255,255,255,.06);--zebra:rgba(255,255,255,.05)}}
    html,body{margin:0;padding:0;background:transparent;color:var(--fg);font:12px/1.5 -apple-system,BlinkMacSystemFont,sans-serif;-webkit-font-smoothing:antialiased}
    body{display:flow-root}
    a{color:var(--accent);text-decoration:none}a:hover{text-decoration:underline}
    .sec{font-size:13px;font-weight:600;margin:16px 0 8px}.sec:first-child{margin-top:0}
    .muted{color:var(--muted);margin:0 0 12px}
    .md{overflow-wrap:anywhere}.md>:first-child{margin-top:0}.md>:last-child{margin-bottom:0}
    .md h1,.md h2,.md h3,.md h4{margin:16px 0 8px;line-height:1.25;font-weight:600}.md h1{font-size:1.5em}.md h2{font-size:1.25em}.md h3{font-size:1.1em}
    .md p,.md ul,.md ol,.md table,.md pre,.md blockquote,.md details{margin:0 0 12px}
    .anchor,clipboard-copy{display:none}
    .js-render-enrichment-loader{display:none}.mermaid-diagram{margin:0 0 12px;text-align:center;overflow-wrap:normal}.mermaid-diagram a{cursor:zoom-in}.mermaid-diagram svg{max-width:100%;height:auto}.sr-only{position:absolute;width:1px;height:1px;overflow:hidden;clip:rect(0,0,0,0)}
    img{max-width:100%;height:auto;border-radius:6px;vertical-align:middle}
    .md table{border-collapse:collapse;display:block;overflow:auto;max-width:100%}
    .md th,.md td{border:1px solid var(--border);padding:5px 12px}.md th{font-weight:600}.md tr:nth-child(even) td{background:var(--zebra)}
    pre{background:var(--code);padding:12px;border-radius:6px;overflow:auto;font:12px/1.45 ui-monospace,SFMono-Regular,Menlo,monospace}
    code,tt{font:12px ui-monospace,SFMono-Regular,Menlo,monospace;background:var(--code);padding:.15em .35em;border-radius:5px}pre code{background:none;padding:0}
    blockquote{padding:0 1em;color:var(--muted);border-left:3px solid var(--border)}
    ul.contains-task-list{list-style:none;padding-left:4px}.task-list-item input{margin:0 6px 0 0;vertical-align:middle;pointer-events:none}
    hr{border:0;border-top:1px solid var(--border);margin:16px 0}
    .card{background:var(--card);border-radius:8px;padding:10px 12px;margin:0 0 12px}
    .meta{display:flex;align-items:center;gap:6px;margin-bottom:6px;cursor:default;list-style:none}.meta .date{color:var(--muted);font-size:11px}
    .meta::-webkit-details-marker{display:none}.meta:focus{outline:none}.meta:focus-visible{outline:2px solid var(--accent);outline-offset:2px;border-radius:4px}
    .meta::after{content:"";width:6px;height:6px;margin:0 4px 2px auto;border-right:1.5px solid var(--muted);border-bottom:1.5px solid var(--muted);transform:rotate(-45deg);transition:transform .15s}
    .card[open]>.meta::after{transform:rotate(45deg)}.card:not([open])>.meta{margin-bottom:0}
    .avatar{width:20px;height:20px;border-radius:50%}
    .badge{font-size:11px;font-weight:600;padding:1px 7px;border-radius:9px;background:var(--code)}
    """ }
}

extension GHTabController {
    static let rawDefaultsKey = "githubMarkdownRaw"
    var showsRawMarkdown: Bool { UserDefaults.standard.bool(forKey: Self.rawDefaultsKey) }

    /// "Rendered | Raw" switch for the detail header.
    func makeMarkdownSwitch() -> NSSegmentedControl {
        let c = NSSegmentedControl(labels: [String(localized: "Rendered", comment: "Markdown display mode"), String(localized: "Raw", comment: "Markdown display mode")],
                                   trackingMode: .selectOne, target: self, action: #selector(markdownModeSwitched(_:)))
        c.selectedSegment = showsRawMarkdown ? 1 : 0
        c.toolTip = String(localized: "Show descriptions and comments as rendered Markdown or as raw source", comment: "Tooltip")
        GHKit.liquidSegmented(c)
        return c
    }

    @objc func markdownModeSwitched(_ sender: NSSegmentedControl) {
        UserDefaults.standard.set(sender.selectedSegment == 1, forKey: Self.rawDefaultsKey)
        rerenderDetail()
    }

    /// Detail views for description / reviews / comments in the chosen mode. Falls back to raw when GitHub's HTML is unavailable.
    func markdownViews(_ sections: [GHSection]) -> (views: [NSView], fill: [NSView]) {
        let haveHTML = sections.contains { $0.entries.contains { $0.html != nil } }
        if !showsRawMarkdown, haveHTML || sections.allSatisfy({ $0.entries.isEmpty }) {
            let web = GHRenderedView()
            web.show(html: GHHTML.document(sections))
            return ([web], [web])
        }
        var views: [NSView] = [], fill: [NSView] = []
        for s in sections {
            views.append(GHKit.sectionHeader(s.title))
            if s.entries.isEmpty { views.append(GHKit.label(s.emptyNote, size: 12, color: .secondaryLabelColor)); continue }
            for e in s.entries {
                let text = GHKit.wrapping(e.raw.isEmpty ? " " : e.raw, size: 12, mono: true)
                if s.plain { views.append(text); fill.append(text); continue }
                let avatar = GHAvatarView(size: 20); avatar.configure(login: e.login, url: e.avatarURL)
                var h: [NSView] = [avatar, GHKit.label(e.login, size: 12, weight: .bold)]
                if let b = e.badge { h.append(GHKit.pill(b, fill: .secondaryLabelColor)) }
                if let d = e.date { h.append(GHKit.label(GHKit.relative(d), size: 11, color: .secondaryLabelColor)) }
                let head = NSStackView(views: h); head.spacing = 6; head.alignment = .centerY
                let card = GHKit.card([head, text]); views.append(card); fill.append(card)
            }
        }
        return (views, fill)
    }
}
