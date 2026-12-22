import AppKit

/// One row of a grouped settings section: optional icon, title (+ subtitle), trailing control.
final class FormRow: NSView {
    let titleLabel: NSTextField
    private let separator = NSBox()
    private var subtitleLabel: NSTextField?
    var onClick: (() -> Void)?

    init(icon: NSImage? = nil, iconTint: NSColor? = nil, title: String, subtitle: String? = nil, control: NSView? = nil) {
        titleLabel = NSTextField(labelWithString: title)
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false

        titleLabel.lineBreakMode = .byTruncatingTail
        let text = NSStackView(views: [titleLabel])
        text.orientation = .vertical
        text.alignment = .leading
        text.spacing = 1
        if let subtitle {
            let s = NSTextField(wrappingLabelWithString: subtitle)
            s.font = .preferredFont(forTextStyle: .caption1)
            s.textColor = .secondaryLabelColor
            s.preferredMaxLayoutWidth = 360   // refined to the real width in layout()
            text.addArrangedSubview(s)
            subtitleLabel = s
        }
        text.setHuggingPriority(.defaultLow, for: .horizontal)

        var views: [NSView] = []
        if let icon {
            let iv = NSImageView(image: icon)
            iv.symbolConfiguration = .init(pointSize: 15, weight: .regular)
            iv.contentTintColor = icon.isTemplate ? (iconTint ?? .controlAccentColor) : nil
            iv.imageScaling = .scaleProportionallyDown
            iv.widthAnchor.constraint(equalToConstant: 24).isActive = true
            iv.heightAnchor.constraint(equalToConstant: 24).isActive = true
            views.append(iv)
        }
        views.append(text)
        if let control {
            control.setContentCompressionResistancePriority(.required, for: .horizontal)
            control.setContentHuggingPriority(.required, for: .horizontal)
            views.append(control)
        }
        let row = NSStackView(views: views)
        row.orientation = .horizontal
        row.alignment = .centerY
        row.spacing = 6
        row.distribution = .fill
        row.translatesAutoresizingMaskIntoConstraints = false
        addSubview(row)

        separator.boxType = .separator
        separator.translatesAutoresizingMaskIntoConstraints = false
        separator.isHidden = true
        addSubview(separator)

        NSLayoutConstraint.activate([
            row.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 16),
            row.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -16),
            row.centerYAnchor.constraint(equalTo: centerYAnchor),
            row.topAnchor.constraint(greaterThanOrEqualTo: topAnchor, constant: 8),
            heightAnchor.constraint(greaterThanOrEqualToConstant: subtitle == nil ? 44 : 56),
            separator.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 16),
            separator.trailingAnchor.constraint(equalTo: trailingAnchor),
            separator.topAnchor.constraint(equalTo: topAnchor),
        ])
    }

    required init?(coder: NSCoder) { fatalError() }

    /// A wrapping label sizes its height for `preferredMaxLayoutWidth`; keep that equal to the width it actually got,
    /// or a one-line subtitle reserves two lines and the text block sits off-centre next to the icon.
    override func layout() {
        super.layout()
        if let s = subtitleLabel, s.frame.width > 0, abs(s.preferredMaxLayoutWidth - s.frame.width) > 0.5 {
            s.preferredMaxLayoutWidth = s.frame.width
            needsLayout = true
        }
    }

    var showsTopSeparator: Bool {
        get { !separator.isHidden }
        set { separator.isHidden = !newValue }
    }

    override func mouseDown(with event: NSEvent) {
        if let onClick { onClick() } else { super.mouseDown(with: event) }
    }
}

/// Rounded grouped background (System Settings style); colour adapts to Light/Dark.
final class RoundedGroup: NSView {
    override var wantsUpdateLayer: Bool { true }
    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.cornerRadius = 10
        layer?.masksToBounds = true
    }
    required init?(coder: NSCoder) { fatalError() }
    override func updateLayer() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            layer?.backgroundColor = NSColor.quaternarySystemFill.cgColor
        }
    }
}

extension NSStackView {
    /// Vertical stacks don't stretch arranged views on their own: pin each one to the stack's width.
    func pinArrangedWidths() {
        for v in arrangedSubviews { v.widthAnchor.constraint(equalTo: widthAnchor).isActive = true }
    }
}

enum SettingsForm {
    /// Bold header + rounded group of rows separated by inset hairlines (+ optional footnote).
    static func section(title: String?, rows: [FormRow], footer: String? = nil) -> NSView {
        let group = RoundedGroup()
        let rowsStack = NSStackView(views: rows)
        rowsStack.orientation = .vertical
        rowsStack.alignment = .width
        rowsStack.spacing = 0
        rowsStack.translatesAutoresizingMaskIntoConstraints = false
        rowsStack.pinArrangedWidths()
        for (i, r) in rows.enumerated() { r.showsTopSeparator = i > 0 }
        group.addSubview(rowsStack)
        NSLayoutConstraint.activate([
            rowsStack.topAnchor.constraint(equalTo: group.topAnchor),
            rowsStack.bottomAnchor.constraint(equalTo: group.bottomAnchor),
            rowsStack.leadingAnchor.constraint(equalTo: group.leadingAnchor),
            rowsStack.trailingAnchor.constraint(equalTo: group.trailingAnchor),
        ])
        var views: [NSView] = []
        if let title {
            let h = NSTextField(labelWithString: title)
            h.font = .systemFont(ofSize: NSFont.systemFontSize, weight: .semibold)
            views.append(h)
        }
        views.append(group)
        if let footer {
            let f = NSTextField(wrappingLabelWithString: footer)
            f.font = .preferredFont(forTextStyle: .caption1)
            f.textColor = .secondaryLabelColor
            views.append(f)
        }
        let stack = NSStackView(views: views)
        stack.orientation = .vertical
        stack.alignment = .width
        stack.spacing = 6
        stack.pinArrangedWidths()
        return stack
    }

    /// Single-choice rows with a trailing checkmark on the selected one.
    static func choiceRows(_ items: [(icon: NSImage?, title: String, subtitle: String?, id: String)],
                           selected: String, onSelect: @escaping (String) -> Void) -> [FormRow] {
        var checks: [(String, NSImageView)] = []
        var rows: [FormRow] = []
        for item in items {
            let check = NSImageView(image: NSImage(systemSymbolName: "checkmark", accessibilityDescription: String(localized: "Selected", comment: "Accessibility description for icon"))!)
            check.contentTintColor = .controlAccentColor
            check.symbolConfiguration = .init(pointSize: 13, weight: .semibold)
            check.isHidden = item.id != selected
            let row = FormRow(icon: item.icon, title: item.title, subtitle: item.subtitle, control: check)
            row.onClick = {
                for (id, c) in checks { c.isHidden = id != item.id }
                onSelect(item.id)
            }
            checks.append((item.id, check))
            rows.append(row)
        }
        return rows
    }
}

private final class FlippedView: NSView { override var isFlipped: Bool { true } }

/// Base pane: scrollable column of sections with 20pt margins. Override `makeSections()`.
class SettingsPane: NSViewController {
    let stack = NSStackView()

    func makeSections() -> [NSView] { [] }

    override func loadView() {
        let doc = FlippedView()
        doc.translatesAutoresizingMaskIntoConstraints = false
        stack.orientation = .vertical
        stack.alignment = .width
        stack.spacing = 20
        stack.translatesAutoresizingMaskIntoConstraints = false
        doc.addSubview(stack)
        let scroll = NSScrollView()
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.documentView = doc
        let clip = scroll.contentView
        NSLayoutConstraint.activate([
            doc.topAnchor.constraint(equalTo: clip.topAnchor),
            doc.leadingAnchor.constraint(equalTo: clip.leadingAnchor),
            doc.trailingAnchor.constraint(equalTo: clip.trailingAnchor),
            stack.topAnchor.constraint(equalTo: doc.topAnchor, constant: 20),
            stack.bottomAnchor.constraint(equalTo: doc.bottomAnchor, constant: -20),
            stack.leadingAnchor.constraint(equalTo: doc.leadingAnchor, constant: 20),
            stack.trailingAnchor.constraint(equalTo: doc.trailingAnchor, constant: -20),
        ])
        view = scroll
        reload()
    }

    func reload() {
        stack.arrangedSubviews.forEach { $0.removeFromSuperview() }
        makeSections().forEach { stack.addArrangedSubview($0) }
        stack.pinArrangedWidths()
    }
}
