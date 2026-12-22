import AppKit

/// Small rounded count (uncommitted files), adapts to Light/Dark.
final class CountPill: NSView {
    private let label = NSTextField(labelWithString: "")

    init(count: Int) {
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = 7
        label.stringValue = count > 99 ? "99+" : "\(count)"
        label.font = .monospacedDigitSystemFont(ofSize: 10, weight: .semibold)
        label.textColor = .secondaryLabelColor
        label.translatesAutoresizingMaskIntoConstraints = false
        addSubview(label)
        NSLayoutConstraint.activate([
            label.centerYAnchor.constraint(equalTo: centerYAnchor), label.centerXAnchor.constraint(equalTo: centerXAnchor),
        ])
        setContentHuggingPriority(.required, for: .horizontal)
        setContentHuggingPriority(.required, for: .vertical)
    }
    required init?(coder: NSCoder) { fatalError() }

    override var intrinsicContentSize: NSSize { NSSize(width: max(18, ceil(label.intrinsicContentSize.width) + 10), height: 14) }

    override var wantsUpdateLayer: Bool { true }
    override func updateLayer() {
        effectiveAppearance.performAsCurrentDrawingAppearance { layer?.backgroundColor = NSColor.labelColor.withAlphaComponent(0.12).cgColor }
    }
}

extension SidebarViewController {
    /// Two-line row: branch (priority, tail-truncates last) over the folder name, status accessories on the right.
    /// 20pt icon slot + 6pt gap like every other row; detached -> "detached @ <sha>"; missing folder -> greyed with a warning symbol.
    func worktreeCell(_ w: Worktree) -> NSTableCellView {
        let info = WorktreeStatusCache.shared.info(for: w.path)
        let missing = info?.missing ?? !FileManager.default.fileExists(atPath: w.path)
        let isCurrent = repo.map { WorktreeActions.same(w.path, $0.path) } ?? false
        let cell = SidebarCell()

        let icon = NSImageView(image: NSImage(systemSymbolName: missing ? "exclamationmark.triangle.fill" : "square.stack.3d.up", accessibilityDescription: nil) ?? NSImage())
        icon.contentTintColor = missing ? .systemOrange : .systemIndigo
        icon.imageAlignment = .alignCenter
        icon.imageScaling = .scaleNone
        icon.symbolConfiguration = .init(pointSize: 13, weight: .regular)

        let title = NSTextField(labelWithString: WorktreeText.title(w))
        title.font = .systemFont(ofSize: NSFont.systemFontSize, weight: isCurrent || w.isMain ? .semibold : .regular)
        title.lineBreakMode = .byTruncatingTail
        let folder = NSTextField(labelWithString: missing ? String(localized: "\(WorktreeActions.folderName(w)) — folder missing", comment: "Worktree row second line when the folder was deleted; folder name") : WorktreeActions.folderName(w))
        folder.font = .systemFont(ofSize: 11)
        folder.textColor = .secondaryLabelColor
        folder.lineBreakMode = .byTruncatingMiddle
        if missing { title.textColor = .secondaryLabelColor }
        let text = NSStackView(views: [title, folder])
        text.orientation = .vertical
        text.alignment = .leading
        text.spacing = 0
        text.setContentCompressionResistancePriority(.init(1), for: .horizontal)

        var trailing: [NSView] = []
        if let info, !missing {
            if info.changes > 0 { trailing.append(CountPill(count: info.changes)) }
            if let counts = Self.aheadBehind(info) {
                let l = NSTextField(labelWithAttributedString: counts)
                cell.whitenWhenSelected(l)
                trailing.append(l)
            }
            if info.merged, !info.atDefaultTip, !w.isMain, w.branch != nil {
                let check = NSImageView(image: NSImage(systemSymbolName: "checkmark.circle.fill", accessibilityDescription: String(localized: "Merged", comment: "Accessibility label for the merged checkmark")) ?? NSImage())
                check.symbolConfiguration = .init(pointSize: 12, weight: .regular)
                check.contentTintColor = .systemGreen
                cell.whitenWhenSelected(check)
                trailing.append(check)
            }
        }

        for v in [icon, text] + trailing { v.translatesAutoresizingMaskIntoConstraints = false; cell.addSubview(v) }
        cell.imageView = icon
        cell.textField = title
        var c: [NSLayoutConstraint] = [
            icon.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 2), icon.widthAnchor.constraint(equalToConstant: 20),
            icon.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
            text.leadingAnchor.constraint(equalTo: icon.trailingAnchor, constant: 6), text.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
        ]
        var edge = cell.trailingAnchor
        var gap = -Self.rowInset
        for t in trailing.reversed() {
            t.setContentCompressionResistancePriority(.required, for: .horizontal)
            c += [t.trailingAnchor.constraint(equalTo: edge, constant: gap), t.centerYAnchor.constraint(equalTo: cell.centerYAnchor)]
            edge = t.leadingAnchor
            gap = -5
        }
        c.append(text.trailingAnchor.constraint(lessThanOrEqualTo: edge, constant: trailing.isEmpty ? -4 : -6))
        NSLayoutConstraint.activate(c)

        var tip = w.path
        if missing { tip += "\n" + String(localized: "The folder no longer exists. Use Prune Stale Worktrees to clean this up.", comment: "Worktree row tooltip") }
        if let d = info?.lastCommit { tip += "\n" + String(localized: "Last commit \(WorktreeText.relative(d))", comment: "Worktree row tooltip; relative date such as 3 days ago") }
        if let info, info.changes > 0 { tip += "\n" + String(localized: "\(info.changes) uncommitted files", comment: "Worktree row tooltip; number of files") }
        if let info, info.merged, !info.atDefaultTip, !w.isMain, let def = WorktreeStatusCache.shared.defaultBranch {
            tip += "\n" + String(localized: "Merged into \(def)", comment: "Worktree row tooltip; default branch name")
        }
        cell.toolTip = tip
        return cell
    }

    /// "↓behind ↑ahead" vs the default branch (pull blue, push orange), same look as the branch rows.
    private static func aheadBehind(_ i: WorktreeInfo) -> NSAttributedString? {
        guard i.ahead > 0 || i.behind > 0 else { return nil }
        let font = NSFont.monospacedDigitSystemFont(ofSize: 10, weight: .medium)
        let out = NSMutableAttributedString()
        if i.behind > 0 { out.append(NSAttributedString(string: "↓\u{2009}\(i.behind)", attributes: [.font: font, .foregroundColor: NSColor.systemBlue])) }
        if i.ahead > 0 {
            if out.length > 0 { out.append(NSAttributedString(string: " ", attributes: [.font: font])) }
            out.append(NSAttributedString(string: "↑\u{2009}\(i.ahead)", attributes: [.font: font, .foregroundColor: NSColor.systemOrange]))
        }
        return out
    }
}
