import AppKit

/// Centered SF Symbol + title + subtitle, for "No repository selected", "N/A" etc.
final class EmptyStateView: NSStackView {
    convenience init(symbol: String, title: String, subtitle: String? = nil) {
        let image = NSImageView(image: NSImage(systemSymbolName: symbol, accessibilityDescription: nil) ?? NSImage())
        image.symbolConfiguration = .init(pointSize: 40, weight: .light)
        image.contentTintColor = .tertiaryLabelColor
        let titleLabel = NSTextField(labelWithString: title)
        titleLabel.font = .preferredFont(forTextStyle: .title3)
        titleLabel.textColor = .secondaryLabelColor
        var views: [NSView] = [image, titleLabel]
        if let subtitle {
            let s = NSTextField(wrappingLabelWithString: subtitle)
            s.alignment = .center
            s.textColor = .tertiaryLabelColor
            s.preferredMaxLayoutWidth = 360
            views.append(s)
        }
        self.init(views: views)
        orientation = .vertical
        alignment = .centerX
        spacing = 8
    }

    /// Adds self centered in `parent`.
    func center(in parent: NSView) {
        translatesAutoresizingMaskIntoConstraints = false
        parent.addSubview(self)
        NSLayoutConstraint.activate([
            centerXAnchor.constraint(equalTo: parent.centerXAnchor),
            centerYAnchor.constraint(equalTo: parent.centerYAnchor),
            leadingAnchor.constraint(greaterThanOrEqualTo: parent.leadingAnchor, constant: 20),
        ])
    }
}
