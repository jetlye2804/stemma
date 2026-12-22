import AppKit

/// Stack with a semantic tinted background that follows appearance changes (banner, undo bar).
final class ChangesTintBar: NSStackView {
    var tint: NSColor { didSet { refreshColor() } }

    init(tint: NSColor) {
        self.tint = tint
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = 8
        spacing = 6
        edgeInsets = NSEdgeInsets(top: 6, left: 8, bottom: 6, right: 8)
    }

    required init?(coder: NSCoder) { fatalError() }

    override func viewDidChangeEffectiveAppearance() { refreshColor() }
    override func viewDidMoveToWindow() { refreshColor() }
    private func refreshColor() {
        effectiveAppearance.performAsCurrentDrawingAppearance { layer?.backgroundColor = tint.withAlphaComponent(0.15).cgColor }
    }
}

/// Rounded, bordered container (matches the rounded Summary field) for the description scroll view.
final class ChangesFieldBox: NSView {
    init(content: NSView) {
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = 8
        layer?.borderWidth = 1
        layer?.masksToBounds = true
        content.translatesAutoresizingMaskIntoConstraints = false
        addSubview(content)
        NSLayoutConstraint.activate([
            content.topAnchor.constraint(equalTo: topAnchor, constant: 2), content.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -2),
            content.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 4), content.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -4),
        ])
    }

    required init?(coder: NSCoder) { fatalError() }

    override func viewDidChangeEffectiveAppearance() { refreshColor() }
    override func viewDidMoveToWindow() { refreshColor() }
    private func refreshColor() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            layer?.borderColor = NSColor.separatorColor.cgColor
            layer?.backgroundColor = NSColor.textBackgroundColor.cgColor
        }
    }
}

/// NSTextView with placeholder text, used for the commit description.
final class ChangesPlaceholderTextView: NSTextView {
    var placeholder = ""

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        guard string.isEmpty else { return }
        let origin = textContainerOrigin
        (placeholder as NSString).draw(at: NSPoint(x: origin.x + (textContainer?.lineFragmentPadding ?? 0), y: origin.y), withAttributes: [
            .font: font ?? .systemFont(ofSize: 13), .foregroundColor: NSColor.placeholderTextColor,
        ])
    }
}

/// Clickable "Stashed Changes" row: teal archive icon + label, highlighted while selected.
final class ChangesStashRow: NSView {
    var onClick: (() -> Void)?
    var isSelected = false { didSet { refreshColor() } }

    init() {
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = 6
        let icon = NSImageView(image: NSImage(systemSymbolName: "archivebox.fill", accessibilityDescription: nil)!)
        icon.contentTintColor = .systemTeal
        icon.setContentHuggingPriority(.required, for: .horizontal)
        let label = NSTextField(labelWithString: String(localized: "Stashed Changes", comment: "Label text"))
        let stack = NSStackView(views: [icon, label])
        stack.spacing = 6
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 8),
            stack.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -8),
            stack.topAnchor.constraint(equalTo: topAnchor, constant: 5),
            stack.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -5),
        ])
        setAccessibilityRole(.button)
        setAccessibilityLabel(String(localized: "Stashed Changes", comment: "Accessibility label of the stash row"))
    }

    required init?(coder: NSCoder) { fatalError() }

    override func mouseDown(with event: NSEvent) { onClick?() }
    override func viewDidChangeEffectiveAppearance() { refreshColor() }
    private func refreshColor() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            layer?.backgroundColor = isSelected ? NSColor.selectedContentBackgroundColor.withAlphaComponent(0.25).cgColor : nil
        }
    }
}
