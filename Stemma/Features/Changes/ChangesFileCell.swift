import AppKit

/// One row of the changed-files list: checkbox, status icon, bold name + dimmed directory.
final class ChangesFileCell: NSTableCellView {
    let checkbox = NSButton(checkboxWithTitle: "", target: nil, action: nil)
    private let icon = NSImageView()
    private let name = NSTextField(labelWithString: "")
    private let dir = NSTextField(labelWithString: "")

    override init(frame: NSRect) {
        super.init(frame: frame)
        name.font = .systemFont(ofSize: 13, weight: .semibold)
        dir.font = .systemFont(ofSize: 12)
        dir.textColor = .secondaryLabelColor
        for l in [name, dir] { l.lineBreakMode = .byTruncatingMiddle; l.cell?.truncatesLastVisibleLine = true }
        name.setContentCompressionResistancePriority(.init(500), for: .horizontal)
        dir.setContentCompressionResistancePriority(.init(250), for: .horizontal)
        for v in [checkbox, icon] {   // never squeezed by long names
            v.setContentHuggingPriority(.required, for: .horizontal)
            v.setContentCompressionResistancePriority(.required, for: .horizontal)
        }
        icon.imageScaling = .scaleNone
        let stack = NSStackView(views: [checkbox, icon, name, dir])
        stack.spacing = 6
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 4),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -4),
            stack.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
    }

    required init?(coder: NSCoder) { fatalError() }

    func configure(_ f: FileChange, state: NSControl.StateValue) {
        checkbox.allowsMixedState = true
        checkbox.setAccessibilityIdentifier("changes.check." + f.path)
        checkbox.state = state
        checkbox.isEnabled = !f.isConflicted
        let (symbol, color) = Self.style(f.kind)
        icon.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
        icon.contentTintColor = color
        let file = (f.path as NSString).lastPathComponent
        if let old = f.oldPath { name.stringValue = "\((old as NSString).lastPathComponent) → \(file)" } else { name.stringValue = file }
        dir.stringValue = (f.path as NSString).deletingLastPathComponent
        toolTip = f.oldPath.map { "\($0) → \(f.path)" } ?? f.path
    }

    static func style(_ kind: FileChange.Kind) -> (String, NSColor) {
        switch kind {
        case .added, .untracked: ("plus.square.fill", .systemGreen)
        case .modified, .typeChanged: ("dot.square.fill", .systemOrange)
        case .deleted: ("minus.square.fill", .systemRed)
        case .renamed, .copied: ("arrow.right.square.fill", .systemBlue)
        case .conflicted: ("exclamationmark.triangle.fill", .systemRed)
        }
    }
}
