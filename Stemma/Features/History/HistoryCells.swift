import AppKit

/// A decoration pill (`HEAD -> main`, `origin/main`, `tag: v1`) parsed from `Commit.refs`.
struct HistoryBadge {
    enum Kind { case current, local, remote, tag, more }
    var text: String
    var kind: Kind

    /// `remoteNames`: configured remotes, to tell `origin/main` from a local `feature/x`.
    static func parse(_ refs: [String], remoteNames: Set<String>, showRemotes: Bool = true) -> [HistoryBadge] {
        var out: [HistoryBadge] = []
        for ref in refs where ref != "refs/stash" {
            if ref.hasPrefix("HEAD -> ") { out.append(.init(text: String(ref.dropFirst(8)), kind: .current)) }
            else if ref == "HEAD" { out.append(.init(text: "HEAD", kind: .current)) }
            else if ref.hasPrefix("tag: ") { out.append(.init(text: String(ref.dropFirst(5)), kind: .tag)) }
            else if let slash = ref.firstIndex(of: "/"), remoteNames.contains(String(ref[..<slash])) {
                if ref.hasSuffix("/HEAD") || !showRemotes { continue }
                out.append(.init(text: ref, kind: .remote))
            } else { out.append(.init(text: ref, kind: .local)) }
        }
        return out.sorted { $0.kind.order < $1.kind.order }
    }

    private static let font = NSFont.systemFont(ofSize: 10.5, weight: .semibold)

    var color: NSColor {
        switch kind {
        case .current: .controlAccentColor
        case .local: .systemGreen
        case .remote: .systemPurple
        case .tag: .systemOrange
        case .more: .secondaryLabelColor
        }
    }

    var symbol: String? {
        switch kind {
        case .current: "arrow.triangle.branch"
        case .local: "arrow.triangle.branch"
        case .remote: "cloud"
        case .tag: "tag"
        case .more: nil
        }
    }

    private static let iconWidth: CGFloat = 10
    private var leading: CGFloat { symbol == nil ? 7 : 6 + Self.iconWidth + 6 }   // pad + icon + 6pt gap
    private static let trailing: CGFloat = 8
    var width: CGFloat { ceil((text as NSString).size(withAttributes: [.font: Self.font]).width) + 2 + leading + Self.trailing }

    /// Draws at `x` (vertically centred in `rect`), returns the x after the pill + gap.
    @discardableResult
    func draw(atX x: CGFloat, in rect: NSRect, maxWidth: CGFloat, selected: Bool = false) -> CGFloat {
        let h: CGFloat = 16
        let w = min(width, maxWidth)
        let pill = NSRect(x: x, y: rect.midY - h / 2, width: w, height: h)
        let path = NSBezierPath(roundedRect: pill, xRadius: h / 2, yRadius: h / 2)
        let solid = kind == .current
        let fg: NSColor
        if selected {
            // On the accent-coloured selection, tinted pills disappear: use a white glassy pill with white text.
            NSColor.white.withAlphaComponent(solid ? 0.35 : 0.18).setFill()
            path.fill()
            NSColor.white.withAlphaComponent(0.75).setStroke(); path.lineWidth = 0.75; path.stroke()
            fg = .white
        } else {
            (solid ? color : color.withAlphaComponent(0.2)).setFill()
            path.fill()
            if !solid { color.withAlphaComponent(0.55).setStroke(); path.lineWidth = 0.75; path.stroke() }
            fg = solid ? .white : .labelColor
        }
        if let symbol, let img = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 8, weight: .bold)) {
            let tinted = NSImage(size: img.size, flipped: false) { r in
                img.draw(in: r); fg.setFill(); r.fill(using: .sourceAtop); return true
            }
            tinted.draw(in: NSRect(x: pill.minX + 6 + (Self.iconWidth - img.size.width) / 2, y: pill.midY - img.size.height / 2, width: img.size.width, height: img.size.height),
                        from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
        }
        // Centre the cap height (not the font's line box) on the pill so text looks vertically centred.
        let f = Self.font, flipped = NSGraphicsContext.current?.isFlipped ?? true
        let textH = ceil(f.ascender - f.descender)
        let textY = flipped ? pill.midY - f.ascender + f.capHeight / 2 : pill.midY + f.descender - f.capHeight / 2
        let textRect = NSRect(x: pill.minX + leading, y: textY, width: max(0, w - leading - Self.trailing + 2), height: textH)   // same insets as `width`
        let style = NSMutableParagraphStyle(); style.lineBreakMode = .byTruncatingTail
        (text as NSString).draw(in: textRect, withAttributes: [.font: Self.font, .foregroundColor: fg, .paragraphStyle: style])
        return x + w + 4
    }
}

private extension HistoryBadge.Kind {
    var order: Int { switch self { case .current: 0; case .local: 1; case .remote: 2; case .tag: 3; case .more: 4 } }
}

enum HistoryFormat {
    private static let relative: RelativeDateTimeFormatter = {
        let f = RelativeDateTimeFormatter(); f.unitsStyle = .full; return f   // whole words: "4 hours ago", not "4 hr ago"
    }()
    /// "just now", "12 seconds ago", "4 hours ago", "1 day ago", "3 weeks ago", "2 months ago", "1 year ago" (localized by the system).
    static func ago(_ date: Date) -> String {
        abs(date.timeIntervalSinceNow) < 5 ? String(localized: "just now", comment: "Relative time for something that happened a moment ago")
                                           : relative.localizedString(for: date, relativeTo: .now)
    }
    static let absolute: DateFormatter = {
        let f = DateFormatter(); f.dateStyle = .medium; f.timeStyle = .short; return f
    }()
    static let compact: DateFormatter = {
        let f = DateFormatter(); f.setLocalizedDateFormatFromTemplate("dMMMyyyyHHmm"); return f
    }()
}

/// Popover content for the "+N" pill: every ref on the commit as its own coloured pill, one per row.
final class HistoryBadgeListView: NSView {
    private let badges: [HistoryBadge]
    private static let rowHeight: CGFloat = 22, pad: CGFloat = 12

    init(badges: [HistoryBadge]) {
        self.badges = badges
        let w = (badges.map(\.width).max() ?? 0) + 2 * Self.pad
        super.init(frame: NSRect(x: 0, y: 0, width: w, height: CGFloat(badges.count) * Self.rowHeight + 2 * (Self.pad - 3)))
        setAccessibilityElement(true)
        setAccessibilityRole(.list)
        setAccessibilityLabel(badges.map(\.text).joined(separator: ", "))
    }
    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }
    override func draw(_ dirtyRect: NSRect) {
        for (i, b) in badges.enumerated() {
            b.draw(atX: Self.pad, in: NSRect(x: 0, y: Self.pad - 3 + CGFloat(i) * Self.rowHeight, width: bounds.width, height: Self.rowHeight), maxWidth: b.width)
        }
    }
}

/// Custom-drawn "badges + subject" cell. `twoLine` = History style (second line: author · relative date).
final class HistoryCommitCell: NSTableCellView {
    var commit: Commit?
    var badges: [HistoryBadge] = []
    var twoLine = false
    var unpushed = false   // trailing capsule with an up arrow (GitHub Desktop style)
    /// Invisible button over the drawn "+N" pill: click opens the list of all refs.
    private lazy var moreButton: NSButton = {
        let b = NSButton(title: "", target: self, action: #selector(showAllRefs))
        b.isTransparent = true
        b.setAccessibilityLabel(String(localized: "Show all branches and tags on this commit", comment: "Accessibility label of the +N pill in a commit row"))
        addSubview(b)
        return b
    }()
    private var moreRect = NSRect.zero

    var hasMorePill: Bool { moreRect != .zero }
    @objc func showAllRefs() {
        let vc = NSViewController()
        vc.view = HistoryBadgeListView(badges: badges)
        let p = NSPopover()
        p.behavior = .transient
        p.contentViewController = vc
        p.show(relativeTo: moreButton.bounds, of: moreButton, preferredEdge: .maxY)
    }

    override var backgroundStyle: NSView.BackgroundStyle { didSet { needsDisplay = true } }
    override var isFlipped: Bool { true }

    func configure(commit: Commit, badges: [HistoryBadge], twoLine: Bool, unpushed: Bool = false) {
        self.commit = commit; self.badges = badges; self.twoLine = twoLine; self.unpushed = unpushed
        // Custom-drawn, so expose the subject to VoiceOver/XCUITest explicitly.
        setAccessibilityElement(true)
        setAccessibilityRole(.staticText)
        setAccessibilityLabel(commit.subject)
        // Hover lists every ref on the commit: the ones collapsed into "+N" and any truncated name.
        let tips = badges.map(\.text) + (unpushed ? [String(localized: "Not pushed yet", comment: "Tooltip of the up-arrow capsule on a commit row that is not on the remote")] : [])
        toolTip = tips.isEmpty ? nil : tips.joined(separator: "\n")
        setAccessibilityHelp(unpushed ? tips.last : nil)
        needsDisplay = true
    }

    /// Draws badges up to `limit` (x); whatever does not fit collapses into a "+N" pill. Returns the end x.
    @discardableResult
    private func drawBadges(from start: CGFloat, in line: NSRect, limit: CGFloat, truncateFirst: Bool) -> CGFloat {
        var x = start
        for (i, b) in badges.enumerated() {
            let remaining = badges.count - i
            let more = HistoryBadge(text: "+\(remaining)", kind: .more)
            let fits = x + b.width <= limit && (remaining == 1 || x + b.width + 4 + more.width <= limit)
            let sel = backgroundStyle == .emphasized
            if fits { x = b.draw(atX: x, in: line, maxWidth: b.width, selected: sel); continue }
            var pill = more
            if i == 0 && truncateFirst {
                let reserve = remaining > 1 ? 4 + more.width : 0   // keep room so "+N" always shows after the truncated name
                if limit - x - reserve >= 60 {
                    x = b.draw(atX: x, in: line, maxWidth: limit - x - reserve, selected: sel)
                    if remaining == 1 { return x }
                    pill = HistoryBadge(text: "+\(remaining - 1)", kind: .more)
                }
            }
            moreRect = NSRect(x: x, y: line.midY - 8, width: pill.width, height: 16)
            return pill.draw(atX: x, in: line, maxWidth: pill.width, selected: sel)   // "+N" is drawn even past `limit`, so it never hides
        }
        return x
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let commit else { return }
        moreRect = .zero
        defer {   // the pill's place is only known after drawing; a frame must not change during display
            let r = moreRect
            if moreButton.frame != r { DispatchQueue.main.async { [self] in moreButton.frame = r; moreButton.toolTip = toolTip } }
        }
        let selected = backgroundStyle == .emphasized
        let primary: NSColor = selected ? .alternateSelectedControlTextColor : .labelColor
        let secondary: NSColor = selected ? .alternateSelectedControlTextColor.withAlphaComponent(0.8) : .secondaryLabelColor
        let style = NSMutableParagraphStyle(); style.lineBreakMode = .byTruncatingTail
        let inset: CGFloat = 8
        // flipped coordinates; draw badges into a rect with the same geometry
        let lineH = twoLine ? bounds.height / 2 : bounds.height
        let line1 = NSRect(x: 0, y: 0, width: bounds.width, height: lineH)
        let subject = commit.subject.isEmpty ? String(localized: "(no message)", comment: "Placeholder for a commit with an empty message") : commit.subject
        let font = NSFont.systemFont(ofSize: 13, weight: commit.sha.isEmpty ? .bold : twoLine ? .medium : .regular)   // empty sha = "Uncommitted changes" row
        let h = ceil(font.boundingRectForFont.height)
        var right = bounds.width - inset   // text and badges end here
        if unpushed {
            let pill = NSRect(x: right - 28, y: bounds.midY - 9, width: 28, height: 18)
            (selected ? NSColor.white.withAlphaComponent(0.25) : NSColor.labelColor.withAlphaComponent(0.12)).setFill()
            NSBezierPath(roundedRect: pill, xRadius: 9, yRadius: 9).fill()
            let tint: NSColor = selected ? .white : .systemOrange   // push/ahead colour
            if let img = NSImage(systemSymbolName: "arrow.up", accessibilityDescription: nil)?
                .withSymbolConfiguration(NSImage.SymbolConfiguration(pointSize: 10, weight: .bold).applying(.init(paletteColors: [tint]))) {
                img.draw(in: NSRect(x: pill.midX - img.size.width / 2, y: pill.midY - img.size.height / 2, width: img.size.width, height: img.size.height),
                         from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
            }
            right = pill.minX - 8
        }
        var x = inset
        if !twoLine { x = drawBadges(from: x, in: line1, limit: bounds.width * 0.5, truncateFirst: true) + 4 }
        (subject as NSString).draw(in: NSRect(x: x, y: line1.midY - h / 2, width: max(0, right - x), height: h),
                                   withAttributes: [.font: font, .foregroundColor: primary, .paragraphStyle: style])
        if twoLine {
            let info = String(localized: "\(commit.author) · \(HistoryFormat.ago(commit.date))", comment: "History row subtitle; author and relative date")
            let f2 = NSFont.systemFont(ofSize: 11)
            let h2 = ceil(f2.boundingRectForFont.height)
            let attrs: [NSAttributedString.Key: Any] = [.font: f2, .foregroundColor: secondary, .paragraphStyle: style]
            let line2 = NSRect(x: 0, y: lineH, width: bounds.width, height: lineH)
            let infoW = min(ceil((info as NSString).size(withAttributes: attrs).width) + 8, right - inset)
            (info as NSString).draw(in: NSRect(x: inset, y: line2.midY - h2 / 2, width: infoW, height: h2), withAttributes: attrs)
            drawBadges(from: inset + infoW + 2, in: line2, limit: right, truncateFirst: false)
        }
    }
}

/// Draws one row of the commit graph. Row height must equal the table row height so lines connect.
final class GraphLaneCell: NSTableCellView {
    static let laneWidth: CGFloat = 14
    static let leftPad: CGFloat = 14
    static let palette: [NSColor] = [.systemBlue, .systemGreen, .systemOrange, .systemPurple, .systemPink, .systemTeal,
                                     .systemRed, .systemIndigo, .systemBrown, .systemMint, .systemCyan]

    var row: GraphRow?
    var isHead = false
    override var isFlipped: Bool { true }
    override var backgroundStyle: NSView.BackgroundStyle { didSet { needsDisplay = true } }

    static func color(_ i: Int) -> NSColor { palette[i % palette.count] }
    /// Lanes keep their true position; those beyond the column width are cropped (SourceTree-style) — widen the column to see them.
    func x(_ lane: Int) -> CGFloat { Self.leftPad + CGFloat(lane) * Self.laneWidth }

    override func draw(_ dirtyRect: NSRect) {
        guard let row else { return }
        let h = bounds.height, mid = h / 2
        NSBezierPath(rect: bounds).addClip()   // views don't clip their drawing by default: keep overflow lanes out of the Description column
        func stroke(_ seg: GraphSeg, _ path: NSBezierPath) {
            Self.color(seg.color).setStroke()
            path.lineWidth = 1.75; path.lineCapStyle = .round; path.stroke()
        }
        for s in row.through {
            let p = NSBezierPath(); p.move(to: NSPoint(x: x(s.lane), y: 0)); p.line(to: NSPoint(x: x(s.lane), y: h))
            stroke(s, p)
        }
        let dx = x(row.lane)
        for s in row.incoming {
            let p = NSBezierPath(); let sx = x(s.lane)
            p.move(to: NSPoint(x: sx, y: 0))
            if s.lane == row.lane { p.line(to: NSPoint(x: dx, y: mid)) }
            else { p.curve(to: NSPoint(x: dx, y: mid), controlPoint1: NSPoint(x: sx, y: mid), controlPoint2: NSPoint(x: dx, y: 0)) }
            stroke(s, p)
        }
        for s in row.outgoing {
            let p = NSBezierPath(); let ex = x(s.lane)
            p.move(to: NSPoint(x: dx, y: mid))
            if s.lane == row.lane { p.line(to: NSPoint(x: dx, y: h)) }
            else { p.curve(to: NSPoint(x: ex, y: h), controlPoint1: NSPoint(x: dx, y: h), controlPoint2: NSPoint(x: ex, y: mid)) }
            stroke(s, p)
        }
        let color = Self.color(row.color)
        let r: CGFloat = isHead ? 5.5 : 4
        let dot = NSRect(x: dx - r, y: mid - r, width: 2 * r, height: 2 * r)
        let isMerge = row.outgoing.count > 1
        let path = NSBezierPath(ovalIn: dot)
        (isMerge ? NSColor.controlBackgroundColor : color).setFill(); path.fill()
        color.setStroke(); path.lineWidth = isMerge ? 2 : 0; if isMerge { path.stroke() }
        // On the accent-coloured selected row a same-coloured dot disappears: outline it in the selection text colour.
        let selected = backgroundStyle == .emphasized
        if selected {
            let halo = NSBezierPath(ovalIn: dot.insetBy(dx: -1, dy: -1))
            NSColor.alternateSelectedControlTextColor.setStroke(); halo.lineWidth = 1.5; halo.stroke()
        }
        if isHead {
            let ring = NSBezierPath(ovalIn: dot.insetBy(dx: -3, dy: -3))
            (selected ? NSColor.alternateSelectedControlTextColor : .labelColor).setStroke(); ring.lineWidth = 1.25; ring.stroke()
        }
    }
}
