import AppKit

/// NSSplitView that applies initial divider positions once it has a real size (negative = distance from the end),
/// keeps every pane at its minimum (its own constraints, at least `minPane`) and reopens a collapsed pane — a divider
/// dragged to the edge used to make the Graph's detail vanish. Window growth goes to the last pane (the diff).
final class HistorySplitView: NSSplitView {
    var initialPositions: [CGFloat] = []
    var minPane: CGFloat = 120
    /// Non-nil: `layout()` holds the last pane at this size, whatever the size of the split. Used while that pane is moved
    /// out of view on purpose (the split is then that much larger than its visible area).
    var hiddenTail: CGFloat?
    private var defaults: [CGFloat] = []
    // Not `delegate = self`: NSSplitView forwards respondsToSelector: to its delegate → infinite recursion (crash).
    private let limits = PaneLimits()
    override init(frame: NSRect) { super.init(frame: frame); delegate = limits }
    required init?(coder: NSCoder) { super.init(coder: coder); delegate = limits }

    override func addArrangedSubview(_ view: NSView) {
        super.addArrangedSubview(view)
        // earlier panes hold their size; the last one absorbs window resizes
        for i in arrangedSubviews.indices { setHoldingPriority(.init(Float(i == arrangedSubviews.count - 1 ? 250 : 260 - i)), forSubviewAt: i) }
    }

    private var total: CGFloat { isVertical ? bounds.width : bounds.height }
    fileprivate func minSize(_ i: Int) -> CGFloat {
        let f = arrangedSubviews[i].fittingSize
        return max(minPane, isVertical ? f.width : f.height)
    }
    private func absolute(_ x: CGFloat) -> CGFloat { x < 0 ? total + x : x }

    /// Pane sizes the default positions would give, or nil if any pane would fall below its minimum.
    private func defaultsFit() -> Bool {
        guard defaults.count == arrangedSubviews.count - 1 else { return false }
        var start: CGFloat = 0
        for (i, x) in defaults.enumerated() {
            let p = absolute(x)
            if p - start < minSize(i) { return false }
            start = p + dividerThickness
        }
        return total - start >= minSize(arrangedSubviews.count - 1)
    }

    override func layout() {
        super.layout()
        guard total > 100 else { return }
        if let tail = hiddenTail {
            if !initialPositions.isEmpty { defaults = initialPositions; initialPositions = [] }
            let last = arrangedSubviews.count - 2, want = total - tail - dividerThickness
            if abs(position(ofDividerAt: last) - want) > 0.5 { setPosition(want, ofDividerAt: last) }
            return
        }
        if !initialPositions.isEmpty {
            defaults = initialPositions; initialPositions = []
            for (i, x) in defaults.enumerated() { setPosition(absolute(x), ofDividerAt: i) }
            return
        }
        let sizes = arrangedSubviews.map { isVertical ? $0.frame.width : $0.frame.height }
        guard let i = sizes.indices.first(where: { sizes[$0] < minSize($0) - 0.5 }) else { return }
        if defaultsFit() {   // back to the normal layout
            for (d, x) in defaults.enumerated() { setPosition(absolute(x), ofDividerAt: d) }
        } else if total >= sizes.indices.reduce(0, { $0 + minSize($1) }) + CGFloat(sizes.count - 1) * dividerThickness {
            if i < sizes.count - 1 { setPosition(position(ofDividerAt: i - 1) + dividerThickness + minSize(i), ofDividerAt: i) }
            else { setPosition(total - minSize(i) - dividerThickness, ofDividerAt: i - 1) }
        }
    }

    fileprivate func position(ofDividerAt i: Int) -> CGFloat {
        guard i >= 0 else { return -dividerThickness }
        let v = arrangedSubviews[i]
        return isVertical ? v.frame.maxX : v.frame.maxY
    }
}

/// Drag limits for HistorySplitView: no pane below its minimum.
private final class PaneLimits: NSObject, NSSplitViewDelegate {
    func splitView(_ splitView: NSSplitView, constrainMinCoordinate proposedMinimumPosition: CGFloat, ofSubviewAt dividerIndex: Int) -> CGFloat {
        guard let s = splitView as? HistorySplitView else { return proposedMinimumPosition }
        return max(proposedMinimumPosition, s.position(ofDividerAt: dividerIndex - 1) + s.dividerThickness + s.minSize(dividerIndex))
    }
    func splitView(_ splitView: NSSplitView, constrainMaxCoordinate proposedMaximumPosition: CGFloat, ofSubviewAt dividerIndex: Int) -> CGFloat {
        guard let s = splitView as? HistorySplitView else { return proposedMaximumPosition }
        let end = dividerIndex + 1 < s.arrangedSubviews.count - 1 ? s.position(ofDividerAt: dividerIndex + 1) : (s.isVertical ? s.bounds.width : s.bounds.height)
        return min(proposedMaximumPosition, end - s.minSize(dividerIndex + 1) - s.dividerThickness)
    }
}

/// Commit detail shared by History and Graph: header, changed files (+/−), diff.
final class HistoryCommitDetailView: NSView, NSTableViewDataSource, NSTableViewDelegate, NSMenuDelegate {
    enum Layout { case headerOnTop, sideBySide }

    private struct Entry { var file: FileChange; var added: Int?; var deleted: Int? }

    private let subjectLabel = NSTextField(wrappingLabelWithString: "")
    private let bodyLabel = NSTextField(wrappingLabelWithString: "")
    private let authorLabel = NSTextField(wrappingLabelWithString: "")
    private let dateLabel = NSTextField(labelWithString: "")
    private let shaLabel = NSTextField(labelWithString: "")
    private let parentsLabel = NSTextField(wrappingLabelWithString: "")
    private let filesTable = NSTableView()
    private let diffView = DiffView()
    private let placeholder = NSTextField(labelWithString: "")
    private let content: HistorySplitView
    private var entries: [Entry] = []
    private var fullDiff = ""
    private var shownKey: String?
    private var token = 0
    private var loadTask: Task<Void, Never>?   // cancelled on rapid selection; `token` guards too
    private var commit: Commit?
    private var repo: Repo?

    init(layout: Layout) {
        let header = HistoryCommitDetailView.makeScroll()
        let filesScroll = NSScrollView()
        content = HistorySplitView()
        super.init(frame: .zero)

        subjectLabel.font = .systemFont(ofSize: 15, weight: .semibold)
        bodyLabel.font = .systemFont(ofSize: 12)
        authorLabel.font = .systemFont(ofSize: 12)
        dateLabel.font = .systemFont(ofSize: 12); dateLabel.textColor = .secondaryLabelColor
        shaLabel.font = .monospacedSystemFont(ofSize: 11, weight: .regular)
        parentsLabel.font = .monospacedSystemFont(ofSize: 11, weight: .regular); parentsLabel.textColor = .secondaryLabelColor
        for l in [subjectLabel, bodyLabel, authorLabel, parentsLabel, shaLabel] { l.isSelectable = true }
        shaLabel.lineBreakMode = .byTruncatingMiddle

        let copy = NSButton(image: NSImage(systemSymbolName: "doc.on.doc", accessibilityDescription: String(localized: "Copy SHA", comment: "Accessibility description")) ?? NSImage(),
                            target: self, action: #selector(copySHA(_:)))
        copy.isBordered = false; copy.toolTip = String(localized: "Copy full SHA", comment: "Tooltip"); copy.contentTintColor = .secondaryLabelColor
        copy.setContentCompressionResistancePriority(.required, for: .horizontal)   // the SHA truncates, the button stays
        shaLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let shaRow = NSStackView(views: [shaLabel, copy]); shaRow.spacing = 6
        let stack = NSStackView(views: [subjectLabel, bodyLabel, authorLabel, dateLabel, shaRow, parentsLabel])
        stack.orientation = .vertical; stack.alignment = .leading; stack.spacing = 4
        stack.setCustomSpacing(8, after: subjectLabel); stack.setCustomSpacing(8, after: bodyLabel)
        stack.edgeInsets = NSEdgeInsets(top: 10, left: 14, bottom: 10, right: 14)
        stack.translatesAutoresizingMaskIntoConstraints = false
        let doc = FlippedView(); doc.translatesAutoresizingMaskIntoConstraints = false
        doc.addSubview(stack)
        header.documentView = doc
        NSLayoutConstraint.activate([
            doc.widthAnchor.constraint(equalTo: header.contentView.widthAnchor),
            stack.topAnchor.constraint(equalTo: doc.topAnchor), stack.bottomAnchor.constraint(equalTo: doc.bottomAnchor),
            stack.leadingAnchor.constraint(equalTo: doc.leadingAnchor), stack.trailingAnchor.constraint(equalTo: doc.trailingAnchor),
            subjectLabel.widthAnchor.constraint(equalTo: stack.widthAnchor, constant: -28),
            bodyLabel.widthAnchor.constraint(equalTo: stack.widthAnchor, constant: -28),
            parentsLabel.widthAnchor.constraint(equalTo: stack.widthAnchor, constant: -28),
            authorLabel.widthAnchor.constraint(equalTo: stack.widthAnchor, constant: -28),
            dateLabel.widthAnchor.constraint(equalTo: stack.widthAnchor, constant: -28),
            shaRow.widthAnchor.constraint(equalTo: stack.widthAnchor, constant: -28),
        ])

        let col = NSTableColumn(identifier: .init("file")); col.resizingMask = .autoresizingMask
        filesTable.addTableColumn(col)
        filesTable.headerView = nil; filesTable.style = .inset; filesTable.rowHeight = 26
        filesTable.usesAlternatingRowBackgroundColors = true
        filesTable.columnAutoresizingStyle = .uniformColumnAutoresizingStyle   // the one column always spans the pane
        filesTable.dataSource = self; filesTable.delegate = self
        let menu = NSMenu(); menu.delegate = self; filesTable.menu = menu
        filesScroll.documentView = filesTable; filesScroll.hasVerticalScroller = true; filesScroll.drawsBackground = false

        switch layout {
        case .headerOnTop:
            let inner = HistorySplitView(); inner.isVertical = true; inner.dividerStyle = .thin
            inner.addArrangedSubview(filesScroll); inner.addArrangedSubview(diffView)
            inner.initialPositions = [260]
            content.isVertical = false
            content.addArrangedSubview(header); content.addArrangedSubview(inner)
            content.initialPositions = [190]
            header.heightAnchor.constraint(greaterThanOrEqualToConstant: 70).isActive = true
            filesScroll.widthAnchor.constraint(greaterThanOrEqualToConstant: 140).isActive = true
            diffView.widthAnchor.constraint(greaterThanOrEqualToConstant: 160).isActive = true
        case .sideBySide:
            content.isVertical = true
            content.addArrangedSubview(header); content.addArrangedSubview(filesScroll); content.addArrangedSubview(diffView)
            content.initialPositions = [300, 540]
            header.widthAnchor.constraint(greaterThanOrEqualToConstant: 200).isActive = true
            filesScroll.widthAnchor.constraint(greaterThanOrEqualToConstant: 140).isActive = true
            diffView.widthAnchor.constraint(greaterThanOrEqualToConstant: 160).isActive = true
        }
        content.dividerStyle = .thin
        content.translatesAutoresizingMaskIntoConstraints = false
        placeholder.textColor = .secondaryLabelColor; placeholder.alignment = .center
        placeholder.translatesAutoresizingMaskIntoConstraints = false
        addSubview(content); addSubview(placeholder)
        NSLayoutConstraint.activate([
            content.topAnchor.constraint(equalTo: topAnchor), content.bottomAnchor.constraint(equalTo: bottomAnchor),
            content.leadingAnchor.constraint(equalTo: leadingAnchor), content.trailingAnchor.constraint(equalTo: trailingAnchor),
            placeholder.centerXAnchor.constraint(equalTo: centerXAnchor), placeholder.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
        showPlaceholder(String(localized: "Select a commit to see its changes", comment: "Diff or detail placeholder message"))
    }

    required init?(coder: NSCoder) { fatalError() }

    private static func makeScroll() -> NSScrollView {
        let s = NSScrollView(); s.hasVerticalScroller = true; s.autohidesScrollers = true; s.drawsBackground = false
        return s
    }

    func showPlaceholder(_ text: String) {
        token += 1; loadTask?.cancel(); shownKey = nil; commit = nil
        placeholder.stringValue = text; placeholder.isHidden = false; content.isHidden = true
    }

    func show(_ commit: Commit, repo: Repo) {
        let key = repo.path + commit.sha
        guard key != shownKey else { return }
        shownKey = key; token += 1; loadTask?.cancel()
        let t = token
        self.commit = commit; self.repo = repo
        placeholder.isHidden = true; content.isHidden = false
        subjectLabel.stringValue = commit.subject.isEmpty ? String(localized: "(no message)", comment: "Placeholder for a commit with an empty message") : commit.subject
        bodyLabel.stringValue = ""; bodyLabel.isHidden = true
        authorLabel.stringValue = commit.email.isEmpty ? commit.author : "\(commit.author) <\(commit.email)>"
        dateLabel.stringValue = HistoryFormat.absolute.string(from: commit.date)
        shaLabel.stringValue = commit.sha
        parentsLabel.stringValue = commit.parents.isEmpty ? String(localized: "Root commit", comment: "Commit detail: commit has no parents") : String(localized: "Parents: \(commit.parents.map { String($0.prefix(7)) }.joined(separator: "  "))", comment: "Commit detail; list of parent short SHAs (plural vs singular varies by language)")
        entries = []; fullDiff = ""; filesTable.reloadData()
        diffView.show(message: String(localized: "Loading…", comment: "Diff or detail placeholder message"))
        let git = repo.git, sha = commit.sha
        loadTask = Task {
            async let body = try? git.run("show", "-s", "--format=%b", sha)
            async let numstat = try? git.run("show", "--numstat", "--format=", "--first-parent", "-M", "-z", sha)
            async let files = historyAttempt { try await git.files(inCommit: sha) }
            async let patch = try? git.diff(commit: sha)
            let (b, n, p, f) = await (body, numstat, patch, files)
            guard t == token else { return }
            let b2 = (b ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            bodyLabel.stringValue = b2; bodyLabel.isHidden = b2.isEmpty
            switch f {
            case .success(let list):
                let stats = Self.parseNumstat(n ?? "")
                entries = list.map { Entry(file: $0, added: stats[$0.path]?.0, deleted: stats[$0.path]?.1) }
                filesTable.reloadData()
                fullDiff = p ?? ""
                diffView.show(diff: fullDiff, emptyMessage: String(localized: "No file changes in this commit", comment: "Diff or detail placeholder message"))
            case .failure(let e):
                diffView.show(message: e.localizedDescription)
            }
        }
    }

    /// `git show --numstat -z`: `add\tdel\tpath\0` or, for renames, `add\tdel\t\0old\0new\0`. Binary = `-`.
    nonisolated static func parseNumstat(_ out: String) -> [String: (Int, Int)] {
        let t = out.components(separatedBy: "\0")
        var res: [String: (Int, Int)] = [:]
        var i = 0
        while i < t.count {
            let parts = t[i].split(separator: "\t", maxSplits: 2, omittingEmptySubsequences: false)
            guard parts.count == 3 else { i += 1; continue }
            let stat = (Int(parts[0]) ?? 0, Int(parts[1]) ?? 0)
            if parts[2].isEmpty { if i + 2 < t.count { res[t[i + 2]] = stat }; i += 3 }
            else { res[String(parts[2])] = stat; i += 1 }
        }
        return res
    }

    @objc private func copySHA(_ sender: NSButton) {
        guard let commit else { return }
        NSPasteboard.copy(commit.sha)
        sender.flashCopied()
    }

    // MARK: Files table

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        let row = filesTable.clickedRow
        guard entries.indices.contains(row), entries[row].file.kind != .deleted else { return }
        let item = menu.addItem(withTitle: String(localized: "Blame", comment: "File context menu item; shows who last changed each line"), action: #selector(blameClicked), keyEquivalent: "")
        item.target = self; item.tag = row
    }

    @objc private func blameClicked(_ sender: NSMenuItem) {
        guard let repo, let commit, entries.indices.contains(sender.tag) else { return }
        HistoryBlameSheet.present(repo: repo, path: entries[sender.tag].file.path, rev: commit.sha, on: window)
    }

    func numberOfRows(in tableView: NSTableView) -> Int { entries.count }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let e = entries[row]
        let id = NSUserInterfaceItemIdentifier("fileCell")
        let cell = tableView.makeView(withIdentifier: id, owner: nil) as? HistoryFileCell ?? HistoryFileCell(identifier: id)
        cell.configure(e.file, added: e.added, deleted: e.deleted)
        return cell
    }

    func tableViewSelectionDidChange(_ notification: Notification) {
        guard let repo, let commit else { return }
        let row = filesTable.selectedRow
        guard row >= 0, row < entries.count else {
            diffView.show(diff: fullDiff, emptyMessage: String(localized: "No file changes in this commit", comment: "Diff or detail placeholder message")); return
        }
        let file = entries[row].file, path = file.path
        let t = token, sha = commit.sha, git = repo.git
        diffView.show(message: String(localized: "Loading…", comment: "Diff or detail placeholder message"))
        if DiffView.isImage(path) {
            loadTask = Task {
                async let before = file.kind == .added ? nil : git.blob("\(sha)^", file.oldPath ?? path)
                async let after = file.kind == .deleted ? nil : git.blob(sha, path)
                let (b, a) = await (before, after)
                guard t == token, filesTable.selectedRow == row else { return }
                diffView.show(imageBefore: b, after: a)
            }
            return
        }
        loadTask = Task {
            let d = await historyAttempt { try await git.diff(commit: sha, path: path) }
            guard t == token, filesTable.selectedRow == row else { return }
            switch d {
            case .success(let text): diffView.show(diff: text, emptyMessage: String(localized: "No textual changes (binary or mode change)", comment: "Diff or detail placeholder message"))
            case .failure(let e): diffView.show(message: e.localizedDescription)
            }
        }
    }
}

private final class FlippedView: NSView { override var isFlipped: Bool { true } }

private final class HistoryFileCell: NSTableCellView {
    private let icon = NSImageView()
    private let name = NSTextField(labelWithString: "")
    private let dir = NSTextField(labelWithString: "")
    private let counts = NSTextField(labelWithString: "")

    convenience init(identifier: NSUserInterfaceItemIdentifier) {
        self.init(frame: .zero)
        self.identifier = identifier
        counts.font = .monospacedDigitSystemFont(ofSize: 11, weight: .regular)
        counts.setContentHuggingPriority(.required, for: .horizontal)
        counts.setContentCompressionResistancePriority(.required, for: .horizontal)
        // File name first, folder after it in grey: the folder gives way first; the name truncates in the middle (keeps the extension).
        name.font = .systemFont(ofSize: 12)
        name.lineBreakMode = .byTruncatingMiddle
        name.setContentCompressionResistancePriority(.init(260), for: .horizontal)
        name.setContentHuggingPriority(.required, for: .horizontal)
        dir.font = .systemFont(ofSize: 11)
        dir.textColor = .secondaryLabelColor
        dir.lineBreakMode = .byTruncatingTail
        dir.setContentCompressionResistancePriority(.init(200), for: .horizontal)
        for v in [icon, name, dir, counts] { v.translatesAutoresizingMaskIntoConstraints = false; addSubview(v) }
        textField = name
        NSLayoutConstraint.activate([
            icon.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 2), icon.centerYAnchor.constraint(equalTo: centerYAnchor),
            icon.widthAnchor.constraint(equalToConstant: 16), icon.heightAnchor.constraint(equalToConstant: 16),
            name.leadingAnchor.constraint(equalTo: icon.trailingAnchor, constant: 6), name.centerYAnchor.constraint(equalTo: centerYAnchor),
            dir.leadingAnchor.constraint(equalTo: name.trailingAnchor, constant: 6), dir.firstBaselineAnchor.constraint(equalTo: name.firstBaselineAnchor),
            counts.leadingAnchor.constraint(greaterThanOrEqualTo: dir.trailingAnchor, constant: 6),
            counts.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -2), counts.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
    }

    func configure(_ f: FileChange, added: Int?, deleted: Int?) {
        let (symbol, color): (String, NSColor) = switch f.kind {
        case .added: ("plus.circle.fill", .systemGreen)
        case .deleted: ("minus.circle.fill", .systemRed)
        case .renamed: ("arrow.right.circle.fill", .systemBlue)
        case .copied: ("plus.square.on.square", .systemBlue)
        case .typeChanged: ("arrow.triangle.2.circlepath.circle.fill", .systemPurple)
        default: ("pencil.circle.fill", .systemOrange)
        }
        icon.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
        icon.contentTintColor = color
        let url = f.path as NSString
        name.stringValue = url.lastPathComponent
        dir.stringValue = url.deletingLastPathComponent
        toolTip = f.oldPath.map { "\($0) → \(f.path)" } ?? f.path
        if let added, let deleted {
            let c = NSMutableAttributedString(string: "+\(added)", attributes: [.foregroundColor: NSColor.systemGreen])
            c.append(NSAttributedString(string: " −\(deleted)", attributes: [.foregroundColor: NSColor.systemRed]))
            c.addAttribute(.font, value: NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .regular), range: NSRange(location: 0, length: c.length))
            counts.attributedStringValue = c
        } else { counts.stringValue = "" }
    }
}
