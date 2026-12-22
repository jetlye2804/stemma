import AppKit

// Shared building blocks of the Issues and Pull Requests tabs (module G1): pills, cards, flow layout, Markdown, row cell.

/// Rounded background (pill or card) around a content view; fill is dynamic so Light/Dark follow.
final class GHBox: NSView {
    var fill: NSColor { didSet { needsDisplay = true } }
    private let pill: Bool
    private let radius: CGFloat

    init(content: NSView, fill: NSColor, insets: NSEdgeInsets, pill: Bool = false, radius: CGFloat = 8) {
        self.fill = fill; self.pill = pill; self.radius = radius
        super.init(frame: .zero)
        wantsLayer = true
        content.translatesAutoresizingMaskIntoConstraints = false
        addSubview(content)
        NSLayoutConstraint.activate([
            content.topAnchor.constraint(equalTo: topAnchor, constant: insets.top),
            content.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -insets.bottom),
            content.leadingAnchor.constraint(equalTo: leadingAnchor, constant: insets.left),
            content.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -insets.right),
        ])
    }
    required init?(coder: NSCoder) { fatalError() }

    override var wantsUpdateLayer: Bool { true }
    override func updateLayer() { effectiveAppearance.performAsCurrentDrawingAppearance { layer?.backgroundColor = fill.cgColor } }
    override func layout() { super.layout(); layer?.cornerRadius = pill ? bounds.height / 2 : radius }
}

/// Wraps its subviews onto several lines (labels, assignees). Height follows width through a constraint.
final class GHFlowView: NSView {
    private let hSpacing: CGFloat = 6, vSpacing: CGFloat = 6
    private lazy var heightC = heightAnchor.constraint(equalToConstant: 0)
    override var isFlipped: Bool { true }

    init(_ views: [NSView]) {
        super.init(frame: .zero)
        for v in views { v.translatesAutoresizingMaskIntoConstraints = true; addSubview(v) }
        heightC.isActive = true
    }
    required init?(coder: NSCoder) { fatalError() }

    override func layout() {
        super.layout()
        var x: CGFloat = 0, y: CGFloat = 0, lineH: CGFloat = 0
        for v in subviews {
            let s = v.fittingSize
            if x > 0, x + s.width > bounds.width { x = 0; y += lineH + vSpacing; lineH = 0 }
            v.frame = NSRect(x: x, y: y, width: s.width, height: s.height)
            x += s.width + hSpacing; lineH = max(lineH, s.height)
        }
        let total = y + lineH
        if heightC.constant != total { heightC.constant = total }
    }
}

/// Flipped document view so stacked detail content starts at the top.
final class GHFlippedView: NSView { override var isFlipped: Bool { true } }

@MainActor
enum GHKit {
    // MARK: Labels
    static func label(_ s: String, size: CGFloat = 12, weight: NSFont.Weight = .regular, color: NSColor = .labelColor, mono: Bool = false) -> NSTextField {
        let l = NSTextField(labelWithString: s)
        l.font = mono ? .monospacedSystemFont(ofSize: size, weight: weight) : .systemFont(ofSize: size, weight: weight)
        l.textColor = color
        l.lineBreakMode = .byTruncatingTail
        l.setContentCompressionResistancePriority(.init(240), for: .horizontal)
        return l
    }

    /// Selectable wrapping label (title, body).
    static func wrapping(_ s: String, size: CGFloat = 12, weight: NSFont.Weight = .regular, mono: Bool = false) -> NSTextField {
        let l = NSTextField(wrappingLabelWithString: s)
        l.font = mono ? .monospacedSystemFont(ofSize: size, weight: weight) : .systemFont(ofSize: size, weight: weight)
        l.isSelectable = true
        return l
    }

    static func symbolView(_ sym: GitHubSymbol, size: CGFloat = 14, description: String? = nil) -> NSImageView {
        var image = sym.image(accessibilityDescription: description)
        if sym.name.hasSuffix("circle.fill"), let base = NSImage(systemSymbolName: sym.name, accessibilityDescription: description) {   // glyph knocked out of the disc
            image = base.withSymbolConfiguration(.init(paletteColors: [.white, sym.color])) ?? image
        }
        let v = NSImageView(image: image)
        v.symbolConfiguration = .init(pointSize: size, weight: .regular)
        v.setContentHuggingPriority(.required, for: .horizontal)
        v.setContentCompressionResistancePriority(.required, for: .horizontal)
        return v
    }

    // MARK: Pills
    /// Solid pill; text colour is chosen for contrast with `fill`.
    static func pill(_ text: String, fill: NSColor, textColor: NSColor? = nil, mono: Bool = false) -> GHBox {
        let l = label(text, size: 11, weight: .semibold, color: textColor ?? readableText(on: fill), mono: mono)
        l.setContentCompressionResistancePriority(.init(250), for: .horizontal)
        l.setContentHuggingPriority(.required, for: .horizontal)   // else a full-width line stack stretches a pill (uneven padding)
        let box = GHBox(content: l, fill: fill, insets: .init(top: 2, left: 7, bottom: 2, right: 7), pill: true)
        box.setContentHuggingPriority(.required, for: .horizontal)
        box.setContentCompressionResistancePriority(.init(250), for: .horizontal)
        box.widthAnchor.constraint(greaterThanOrEqualToConstant: min(44, ceil(l.fittingSize.width) + 14)).isActive = true   // never collapse to a blob
        return box
    }

    static func labelPill(_ lab: GitHubLabel) -> GHBox { pill(lab.name, fill: lab.nsColor) }

    /// Black or white, whichever contrasts more with `c` (relative luminance).
    static func readableText(on c: NSColor) -> NSColor {
        let rgb = c.usingColorSpace(.sRGB) ?? c
        func lin(_ v: CGFloat) -> CGFloat { v <= 0.03928 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4) }
        let l = 0.2126 * lin(rgb.redComponent) + 0.7152 * lin(rgb.greenComponent) + 0.0722 * lin(rgb.blueComponent)
        return l > 0.4 ? .black : .white
    }

    // MARK: Containers
    static func card(_ views: [NSView], spacing: CGFloat = 6) -> GHBox {
        let s = NSStackView(views: views)
        s.orientation = .vertical; s.alignment = .leading; s.spacing = spacing
        for case let t as NSTextField in views where t.maximumNumberOfLines != 1 { t.widthAnchor.constraint(equalTo: s.widthAnchor).isActive = true }
        return GHBox(content: s, fill: .quaternarySystemFill, insets: .init(top: 10, left: 12, bottom: 10, right: 12))
    }

    static func sectionHeader(_ s: String) -> NSTextField { label(s, size: 13, weight: .semibold) }

    static func grid(_ rows: [(String, NSView)]) -> NSGridView {
        let g = NSGridView(views: rows.map { r -> [NSView] in
            let l = label(r.0, color: .secondaryLabelColor)
            l.setContentCompressionResistancePriority(.required, for: .horizontal)
            return [l, r.1]
        })
        g.rowSpacing = 6; g.columnSpacing = 8
        // The detail stack stretches the grid to its full width. Without a fixed label column the split of the extra
        // width between the columns is ambiguous, and the (trailing-placed) labels sometimes drift to the right.
        g.column(at: 0).width = (rows.indices.compactMap { g.cell(atColumnIndex: 0, rowIndex: $0).contentView?.intrinsicContentSize.width }.max() ?? 0).rounded(.up)
        g.column(at: 0).xPlacement = .trailing
        g.column(at: 1).xPlacement = .leading
        for i in rows.indices { g.row(at: i).yPlacement = .center }
        return g
    }

    // MARK: Dates
    static func relative(_ d: Date) -> String { HistoryFormat.ago(d) }
    static func absolute(_ d: Date) -> String { HistoryFormat.absolute.string(from: d) }

    // MARK: Segmented control
    /// Liquid Glass look of the toolbar view switcher: capsule track, selected segment as a raised pill.
    static func liquidSegmented(_ c: NSSegmentedControl) {
        c.segmentStyle = .capsule
        if #available(macOS 26.0, *) { c.borderShape = .capsule }
        if #available(macOS 27.0, *) { c.role = .tabs }
    }
}

/// Two- or three-line row of the issue / PR lists. Rebuilt per configure (a few dozen rows; simplicity over reuse tricks).
final class GHRowCell: NSTableCellView {
    private let stack = NSStackView()
    private var symbolView: NSImageView?, symbol: GitHubSymbol?

    /// Coloured state icons vanish on the blue selection: draw them white while the row is selected.
    override var backgroundStyle: NSView.BackgroundStyle {
        didSet {
            guard let symbolView, let symbol, let base = NSImage(systemSymbolName: symbol.name, accessibilityDescription: nil) else { return }
            if backgroundStyle == .emphasized {
                let colors: [NSColor] = symbol.name.hasSuffix("circle.fill") ? [.selectedContentBackgroundColor, .white] : [.white]
                symbolView.image = base.withSymbolConfiguration(.init(paletteColors: colors))
            } else {
                symbolView.image = GHKit.symbolView(symbol).image
            }
        }
    }

    override init(frame: NSRect) {
        super.init(frame: frame)
        stack.orientation = .vertical; stack.alignment = .leading; stack.spacing = 4
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 8),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -8),
            stack.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
    }
    required init?(coder: NSCoder) { fatalError() }

    /// `title` row = symbol, number, title, badges, flexible gap, trailing; `lines` are extra rows indented under the title.
    func configure(symbol: GitHubSymbol, number: Int, title: String, titleBadges: [NSView], trailing: [NSView], lines: [[NSView]]) {
        stack.arrangedSubviews.forEach { stack.removeArrangedSubview($0); $0.removeFromSuperview() }
        let num = GHKit.label("#\(number)", size: 12, color: .secondaryLabelColor)
        num.font = .monospacedDigitSystemFont(ofSize: 12, weight: .regular)
        num.setContentCompressionResistancePriority(.required, for: .horizontal)
        let t = GHKit.label(title, size: 13, weight: .medium)
        t.setContentCompressionResistancePriority(.init(240), for: .horizontal)
        let gap = NSView(); gap.setContentHuggingPriority(.init(1), for: .horizontal)
        for v in trailing { v.setContentCompressionResistancePriority(.required, for: .horizontal) }
        let sv = GHKit.symbolView(symbol)
        symbolView = sv; self.symbol = symbol
        let top = NSStackView(views: [sv, num, t] + titleBadges + [gap] + trailing)
        top.spacing = 6; top.alignment = .centerY
        stack.addArrangedSubview(top)
        top.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
        for line in lines where !line.isEmpty {
            let l = NSStackView(views: line)
            l.spacing = 6; l.alignment = .centerY
            l.edgeInsets = .init(top: 0, left: 22, bottom: 0, right: 0)
            stack.addArrangedSubview(l)
            let w = l.widthAnchor.constraint(equalTo: stack.widthAnchor); w.priority = .init(900); w.isActive = true   // pills may overflow (clipped) instead of collapsing
        }
        let style = backgroundStyle; backgroundStyle = style   // reused while selected: apply the selected icon now
    }
}
