import AppKit

/// Callout: SF Symbol + text (+ optional trailing button, optional scrollable file list). Hidden until configured.
@MainActor private final class PRCallout: NSStackView {
    private let icon = NSImageView()
    private let label = NSTextField(wrappingLabelWithString: "")
    private let button = NSButton()
    private let row = NSStackView()
    private let scroll = NSScrollView()
    private let list = NSStackView()
    private var listHeight: NSLayoutConstraint!
    private var onButton: (() -> Void)?

    init() {
        super.init(frame: .zero)
        icon.imageScaling = .scaleNone
        icon.symbolConfiguration = .init(pointSize: 13, weight: .regular)
        icon.setContentHuggingPriority(.required, for: .horizontal)
        icon.widthAnchor.constraint(equalToConstant: 16).isActive = true
        icon.heightAnchor.constraint(equalToConstant: 16).isActive = true   // one text line high: symbol centres on line 1
        label.font = .systemFont(ofSize: 12)
        label.setContentHuggingPriority(.init(1), for: .horizontal)
        label.setContentCompressionResistancePriority(.init(1), for: .horizontal)
        button.bezelStyle = .push
        button.controlSize = .small
        button.target = self
        button.action = #selector(pressed)
        button.setContentHuggingPriority(.required, for: .horizontal)
        row.setViews([icon, label, button], in: .leading)
        row.alignment = .top
        row.spacing = 6
        list.orientation = .vertical
        list.alignment = .leading
        list.spacing = 2
        list.edgeInsets = NSEdgeInsets(top: 4, left: 6, bottom: 4, right: 6)
        list.translatesAutoresizingMaskIntoConstraints = false
        scroll.documentView = list
        scroll.hasVerticalScroller = true
        scroll.borderType = .bezelBorder
        scroll.drawsBackground = false
        listHeight = scroll.heightAnchor.constraint(equalToConstant: 60)
        listHeight.isActive = true
        orientation = .vertical
        alignment = .leading
        spacing = 8
        addArrangedSubview(row)
        addArrangedSubview(scroll)
        NSLayoutConstraint.activate([
            row.leadingAnchor.constraint(equalTo: leadingAnchor), row.trailingAnchor.constraint(equalTo: trailingAnchor),
            scroll.leadingAnchor.constraint(equalTo: leadingAnchor), scroll.trailingAnchor.constraint(equalTo: trailingAnchor),
            list.widthAnchor.constraint(equalTo: scroll.contentView.widthAnchor),
        ])
        isHidden = true
    }
    required init?(coder: NSCoder) { fatalError() }

    func show(symbol: String, color: NSColor, text: String, files: [String] = [], button title: String? = nil, action: (() -> Void)? = nil) {
        icon.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
        icon.contentTintColor = color
        label.stringValue = text
        button.title = title ?? ""
        button.isHidden = title == nil
        row.alignment = title == nil ? .top : .centerY
        onButton = action
        list.arrangedSubviews.forEach { $0.removeFromSuperview() }
        for f in files {
            let l = NSTextField(labelWithString: f)
            l.font = .systemFont(ofSize: 11)
            l.textColor = .secondaryLabelColor
            l.lineBreakMode = .byTruncatingMiddle
            list.addArrangedSubview(l)
        }
        scroll.isHidden = files.isEmpty
        listHeight.constant = CGFloat(min(files.count, 4)) * 16 + 12
        isHidden = false
    }

    func clear() { isHidden = true }
    @objc private func pressed() { onButton?() }
}

/// Step 1: GitHub Desktop style "Preview Pull Request" sheet. Read-only git; the only mutations are the user-triggered
/// Fetch and Publish/Push buttons (never forced).
@MainActor final class PRPreviewSheet: NSViewController, NSTableViewDataSource, NSTableViewDelegate {
    private enum Mode: Int { case commits, files }

    private let repo: Repo
    private var bases: [String]
    private var base: String
    private var head: String?
    private var data = PRPreviewData()
    private var publish = PRPublishState()
    private var mode = Mode.commits
    private var token = 0
    private var loadTask: Task<Void, Never>?

    private let basePopup = NSPopUpButton()
    private let headLabel = NSTextField(labelWithString: "")
    private let fetchButton = NSButton()
    private let fetchedLabel = NSTextField(labelWithString: "")
    private let summary = NSTextField(labelWithString: "")
    private let mergeCallout = PRCallout()
    private let publishCallout = PRCallout()
    private var switchingMode = false
    private let picker = NSSegmentedControl(labels: [String(localized: "Commits", comment: "Segment title"), String(localized: "Files", comment: "Segment title")],
                                            trackingMode: .selectOne, target: nil, action: nil)
    private let table = NSTableView()
    private let diffView = DiffView()
    private let split = HistorySplitView()
    private let create = NSButton()
    private var emptyHost: NSView?
    private let body = NSView()

    init(repo: Repo, bases: [String], base: String) {
        self.repo = repo
        self.bases = bases
        self.base = base
        super.init(nibName: nil, bundle: nil)
        preferredContentSize = NSSize(width: 900, height: 620)
        NotificationCenter.default.addObserver(self, selector: #selector(repoChanged(_:)), name: .repoDidChange, object: nil)
    }
    required init?(coder: NSCoder) { fatalError() }
    deinit { NotificationCenter.default.removeObserver(self) }

    // MARK: Layout

    override func loadView() {
        let title = NSTextField(labelWithString: String(localized: "Preview Pull Request", comment: "Sheet title"))
        title.font = .systemFont(ofSize: 15, weight: .bold)

        let mergeText = NSTextField(labelWithString: String(localized: "Merge", comment: "Preview PR: 'Merge <head> into <base>' prefix"))
        let intoText = NSTextField(labelWithString: String(localized: "into", comment: "Preview PR: 'Merge <head> into <base>' infix"))
        let branchIcon = NSImageView(image: NSImage(systemSymbolName: "arrow.triangle.branch", accessibilityDescription: nil) ?? NSImage())
        branchIcon.contentTintColor = .systemGreen
        headLabel.font = .systemFont(ofSize: 13, weight: .semibold)
        headLabel.lineBreakMode = .byTruncatingMiddle
        let headRow = NSStackView(views: [branchIcon, headLabel])
        headRow.spacing = 6
        basePopup.target = self
        basePopup.action = #selector(baseChanged)
        fetchButton.title = String(localized: "Fetch", comment: "Link-style button: fetch the remote")
        fetchButton.isBordered = false
        fetchButton.contentTintColor = .linkColor
        fetchButton.target = self
        fetchButton.action = #selector(fetchRemote)
        fetchedLabel.font = .systemFont(ofSize: 11)
        fetchedLabel.textColor = .secondaryLabelColor
        let spacer = NSView()
        spacer.setContentHuggingPriority(.init(1), for: .horizontal)
        let baseRow = NSStackView(views: [mergeText, headRow, intoText, basePopup, spacer, fetchedLabel, fetchButton])
        baseRow.alignment = .centerY
        baseRow.spacing = 6
        baseRow.setCustomSpacing(10, after: basePopup)
        summary.font = .systemFont(ofSize: 12)
        summary.textColor = .secondaryLabelColor

        let top = NSStackView(views: [title, baseRow, summary, mergeCallout, publishCallout])
        top.orientation = .vertical
        top.alignment = .leading
        top.spacing = 10
        top.setCustomSpacing(16, after: title)
        top.translatesAutoresizingMaskIntoConstraints = false

        // Body: [segmented + list | diff]
        picker.selectedSegment = 0
        GHKit.liquidSegmented(picker)
        picker.segmentDistribution = .fillEqually
        picker.target = self
        picker.action = #selector(modeChanged)
        picker.translatesAutoresizingMaskIntoConstraints = false
        let col = NSTableColumn(identifier: .init("c"))
        col.resizingMask = .autoresizingMask
        table.addTableColumn(col)
        table.headerView = nil
        table.style = .inset
        table.usesAlternatingRowBackgroundColors = true
        table.dataSource = self
        table.delegate = self
        let scroll = NSScrollView()
        scroll.documentView = table
        scroll.hasVerticalScroller = true
        scroll.drawsBackground = false
        scroll.translatesAutoresizingMaskIntoConstraints = false
        let left = NSView()
        left.addSubview(picker)
        left.addSubview(scroll)
        NSLayoutConstraint.activate([
            picker.topAnchor.constraint(equalTo: left.topAnchor, constant: 8), picker.leadingAnchor.constraint(equalTo: left.leadingAnchor, constant: 8),
            picker.trailingAnchor.constraint(equalTo: left.trailingAnchor, constant: -8),
            scroll.topAnchor.constraint(equalTo: picker.bottomAnchor, constant: 8), scroll.bottomAnchor.constraint(equalTo: left.bottomAnchor),
            scroll.leadingAnchor.constraint(equalTo: left.leadingAnchor), scroll.trailingAnchor.constraint(equalTo: left.trailingAnchor),
            left.widthAnchor.constraint(greaterThanOrEqualToConstant: 240), diffView.widthAnchor.constraint(greaterThanOrEqualToConstant: 280),
        ])
        split.isVertical = true
        split.dividerStyle = .thin
        split.addArrangedSubview(left)
        split.addArrangedSubview(diffView)
        split.initialPositions = [300]
        split.translatesAutoresizingMaskIntoConstraints = false
        body.translatesAutoresizingMaskIntoConstraints = false
        body.wantsLayer = true
        body.layer?.borderWidth = 1
        body.layer?.borderColor = NSColor.separatorColor.cgColor
        body.layer?.cornerRadius = 6
        body.layer?.masksToBounds = true
        body.addSubview(split)
        NSLayoutConstraint.activate([
            split.topAnchor.constraint(equalTo: body.topAnchor), split.bottomAnchor.constraint(equalTo: body.bottomAnchor),
            split.leadingAnchor.constraint(equalTo: body.leadingAnchor), split.trailingAnchor.constraint(equalTo: body.trailingAnchor),
        ])

        let cancel = NSButton(title: String(localized: "Cancel", comment: "Button"), target: self, action: #selector(cancel))
        cancel.keyEquivalent = "\u{1b}"
        create.title = String(localized: "Create Pull Request…", comment: "Primary button: continue to the create sheet")
        create.target = self
        create.action = #selector(createPressed)
        create.keyEquivalent = "\r"
        create.isEnabled = false
        let btnSpacer = NSView()
        btnSpacer.setContentHuggingPriority(.init(1), for: .horizontal)
        let buttons = NSStackView(views: [btnSpacer, cancel, create])
        buttons.spacing = 10
        buttons.translatesAutoresizingMaskIntoConstraints = false

        let root = NSView()
        root.addSubview(top)
        root.addSubview(body)
        root.addSubview(buttons)
        NSLayoutConstraint.activate([
            root.widthAnchor.constraint(greaterThanOrEqualToConstant: 760), root.heightAnchor.constraint(greaterThanOrEqualToConstant: 500),
            top.topAnchor.constraint(equalTo: root.topAnchor, constant: 20),
            top.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 20), top.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -20),
            baseRow.leadingAnchor.constraint(equalTo: top.leadingAnchor), baseRow.trailingAnchor.constraint(equalTo: top.trailingAnchor),
            mergeCallout.leadingAnchor.constraint(equalTo: top.leadingAnchor), mergeCallout.trailingAnchor.constraint(equalTo: top.trailingAnchor),
            publishCallout.leadingAnchor.constraint(equalTo: top.leadingAnchor), publishCallout.trailingAnchor.constraint(equalTo: top.trailingAnchor),
            body.topAnchor.constraint(equalTo: top.bottomAnchor, constant: 12),
            body.leadingAnchor.constraint(equalTo: top.leadingAnchor), body.trailingAnchor.constraint(equalTo: top.trailingAnchor),
            body.heightAnchor.constraint(greaterThanOrEqualToConstant: 150),
            buttons.topAnchor.constraint(equalTo: body.bottomAnchor, constant: 20),
            buttons.leadingAnchor.constraint(equalTo: top.leadingAnchor), buttons.trailingAnchor.constraint(equalTo: top.trailingAnchor),
            buttons.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -20),
        ])
        view = root
        rebuildBasePopup()
    }

    override func viewDidAppear() {
        super.viewDidAppear()
        refresh()
    }

    private func rebuildBasePopup() {
        basePopup.removeAllItems()
        basePopup.addItems(withTitles: bases)
        basePopup.selectItem(withTitle: base)
    }

    // MARK: Loading

    @objc private func repoChanged(_ n: Notification) {
        guard (n.object as? String) == repo.path, view.window != nil else { return }
        Task { publish = await repo.git.prPublishState(); updatePublishCallout(); updateCreate() }
    }

    @objc private func baseChanged() {
        base = basePopup.titleOfSelectedItem ?? base
        refresh()
    }

    private func refresh() {
        token += 1
        let t = token
        loadTask?.cancel()
        summary.stringValue = String(localized: "Comparing…", comment: "Preview PR summary while loading")
        mergeCallout.clear()
        diffView.show(message: String(localized: "Loading…", comment: "Diff placeholder"))
        loadTask = Task {
            let git = repo.git, base = base
            async let d = git.prPreview(base: base)
            async let p = git.prPublishState()
            async let fetched = git.fetchHeadDate()
            let (data, pub, fetchedAt) = await (d, p, fetched)
            guard t == token else { return }
            self.data = data
            publish = pub
            head = pub.branch
            headLabel.stringValue = pub.branch ?? String(localized: "Detached HEAD", comment: "Branch placeholder")
            fetchedLabel.stringValue = fetchedAt.map { String(localized: "Fetched \(HistoryFormat.ago($0))", comment: "Preview PR: when the remote was last fetched; relative date") } ?? ""
            table.reloadData()
            updateSummary()
            updateMerge()
            updatePublishCallout()
            updateEmptyState()
            updateCreate()
            showDiff()
            #if DEBUG
            if UserDefaults.standard.bool(forKey: "snapshotPRFiles"), mode != .files { picker.selectedSegment = 1; modeChanged() }
            #endif
        }
    }

    private func updateSummary() {
        guard head != nil, !data.commits.isEmpty else { summary.stringValue = ""; return }
        let s = NSMutableAttributedString(string: ListFormatter.localizedString(byJoining: [String(localized: "\(data.commits.count) commits", comment: "Preview PR summary; commit count"), String(localized: "\(data.files.count) changed files", comment: "Preview PR summary; file count")]) + "  ")
        let a = data.files.reduce(0) { $0 + ($1.added ?? 0) }, d = data.files.reduce(0) { $0 + ($1.deleted ?? 0) }
        s.append(NSAttributedString(string: "+\(a)", attributes: [.foregroundColor: NSColor.systemGreen]))
        s.append(NSAttributedString(string: " −\(d)", attributes: [.foregroundColor: NSColor.systemRed]))
        s.addAttribute(.font, value: NSFont.systemFont(ofSize: 12), range: NSRange(location: 0, length: s.length))
        summary.attributedStringValue = s
    }

    private func updateMerge() {
        guard head != nil, !data.commits.isEmpty, let conflicts = data.conflicts else { mergeCallout.clear(); return }
        if conflicts.isEmpty {
            mergeCallout.show(symbol: "checkmark.circle.fill", color: .systemGreen, text: String(localized: "Able to merge. These branches can be automatically merged.", comment: "Preview PR mergeability"))
        } else {
            mergeCallout.show(symbol: "exclamationmark.triangle.fill", color: .systemOrange,
                              text: String(localized: "Can't automatically merge — \(conflicts.count) conflicting files. You can still create the pull request and resolve the conflicts on GitHub.", comment: "Preview PR mergeability; conflicting file count"),
                              files: conflicts)
        }
    }

    private func updatePublishCallout() {
        guard head != nil else { publishCallout.clear(); return }
        let window = view.window
        if !publish.hasUpstream {
            publishCallout.show(symbol: "arrow.up.circle.fill", color: .systemGreen,
                                text: String(localized: "This branch hasn't been published. Publish it to \(publish.remote) before creating a pull request.", comment: "Preview PR warning; remote name"),
                                button: String(localized: "Publish Branch", comment: "Button")) { [weak self] in self?.pushBranch(window) }
        } else if publish.ahead > 0 {
            publishCallout.show(symbol: "arrow.up.circle.fill", color: .systemOrange,
                                text: String(localized: "This branch has \(publish.ahead) unpushed commits. Push them so the pull request includes them.", comment: "Preview PR warning; commit count"),
                                button: String(localized: "Push", comment: "Button")) { [weak self] in self?.pushBranch(window) }
        } else { publishCallout.clear() }
    }

    private func pushBranch(_ window: NSWindow?) {
        Task { _ = await PRFlow.publish(repo, on: window) }   // repoDidChange refreshes the callout
    }

    private func updateEmptyState() {
        emptyHost?.removeFromSuperview()
        emptyHost = nil
        let e: EmptyStateView?
        if head == nil {
            e = EmptyStateView(symbol: "exclamationmark.triangle", title: String(localized: "HEAD is detached", comment: "Preview PR empty state"),
                               subtitle: String(localized: "Check out a branch to preview a pull request from it.", comment: "Preview PR empty state"))
        } else if data.commits.isEmpty {
            e = EmptyStateView(symbol: "arrow.triangle.pull", title: String(localized: "There are no changes to compare", comment: "Preview PR empty state"),
                               subtitle: String(localized: "“\(headLabel.stringValue)” is up to date with \(base).", comment: "Preview PR empty state; branch, base"))
        } else { e = nil }
        split.isHidden = e != nil
        if let e {
            let bg = NSView()
            bg.translatesAutoresizingMaskIntoConstraints = false
            body.addSubview(bg)
            NSLayoutConstraint.activate([bg.topAnchor.constraint(equalTo: body.topAnchor), bg.bottomAnchor.constraint(equalTo: body.bottomAnchor),
                                         bg.leadingAnchor.constraint(equalTo: body.leadingAnchor), bg.trailingAnchor.constraint(equalTo: body.trailingAnchor)])
            e.center(in: bg)
            e.trailingAnchor.constraint(lessThanOrEqualTo: bg.trailingAnchor, constant: -20).isActive = true
            emptyHost = bg
        }
    }

    private func updateCreate() { create.isEnabled = head != nil && !data.commits.isEmpty }

    // MARK: Actions

    @objc private func cancel() { endSheet() }

    @objc private func createPressed() {
        guard let parent = view.window?.sheetParent else { return }
        let base = base
        endSheet()
        PRFlow.create(on: parent, base: base)
    }

    @objc private func modeChanged() {
        mode = Mode(rawValue: picker.selectedSegment) ?? .commits
        // Files: open on the first file (GitHub Desktop) instead of re-rendering the whole branch diff.
        switchingMode = true
        table.reloadData()
        if mode == .files, !data.files.isEmpty { table.selectRowIndexes([0], byExtendingSelection: false) } else { table.deselectAll(nil) }
        switchingMode = false
        table.scrollRowToVisible(0)
        showDiff()
    }

    @objc private func fetchRemote() {
        let remote = String(base.prefix { $0 != "/" }), window = view.window
        fetchButton.isEnabled = false
        Task {
            do {
                try await SyncCoordinator.shared.perform(String(localized: "Fetching…", comment: "Sync progress title"), repo: repo) { g, p in try await g.fetch(remote: remote, onProgress: p) }
            } catch { await Alerts.fail(String(localized: "Fetch failed", comment: "Alert title"), error, on: window) }
            fetchButton.isEnabled = true
            let list = await repo.git.prRemoteBranches()
            if !list.isEmpty { bases = list; if !list.contains(base) { base = list[0] }; rebuildBasePopup() }
            refresh()
        }
    }

    // MARK: Table

    func numberOfRows(in tableView: NSTableView) -> Int { mode == .commits ? data.commits.count : data.files.count }
    func tableView(_ tableView: NSTableView, heightOfRow row: Int) -> CGFloat { mode == .commits ? 44 : 26 }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        if mode == .commits {
            let id = NSUserInterfaceItemIdentifier("commit")
            let cell = tableView.makeView(withIdentifier: id, owner: nil) as? PRCommitCell ?? PRCommitCell(identifier: id)
            cell.configure(data.commits[row])
            return cell
        }
        let id = NSUserInterfaceItemIdentifier("file")
        let cell = tableView.makeView(withIdentifier: id, owner: nil) as? PRFileCell ?? PRFileCell(identifier: id)
        cell.configure(data.files[row])
        return cell
    }

    func tableViewSelectionDidChange(_ notification: Notification) { if !switchingMode { showDiff() } }

    private func showDiff() {
        let row = table.selectedRow
        let git = repo.git, t = token, base = base
        let whole = { self.diffView.show(diff: self.data.fullDiff, emptyMessage: String(localized: "No file changes", comment: "Diff placeholder")) }
        guard row >= 0 else { return whole() }
        diffView.show(message: String(localized: "Loading…", comment: "Diff placeholder"))
        if mode == .commits {
            guard row < data.commits.count else { return whole() }
            let sha = data.commits[row].sha
            loadTask = Task {
                let d = try? await git.diff(commit: sha)
                guard t == token, table.selectedRow == row else { return }
                diffView.show(diff: d ?? "", emptyMessage: String(localized: "No file changes in this commit", comment: "Diff placeholder"))
            }
            return
        }
        guard row < data.files.count else { return whole() }
        let file = data.files[row].file, mergeBase = data.mergeBase ?? base
        if DiffView.isImage(file.path) {
            loadTask = Task {
                async let before = file.kind == .added ? nil : git.blob(mergeBase, file.oldPath ?? file.path)
                async let after = file.kind == .deleted ? nil : git.blob("HEAD", file.path)
                let (b, a) = await (before, after)
                guard t == token, table.selectedRow == row else { return }
                diffView.show(imageBefore: b, after: a)
            }
            return
        }
        loadTask = Task {
            do {
                let d = try await git.diff(range: "\(base)...HEAD", path: file.path)
                guard t == token, table.selectedRow == row else { return }
                diffView.show(diff: d, emptyMessage: String(localized: "No textual changes (binary or mode change)", comment: "Diff placeholder"))
            } catch {
                guard t == token, table.selectedRow == row else { return }
                diffView.show(message: error.localizedDescription)
            }
        }
    }
}

// MARK: - Cells

private final class PRCommitCell: NSTableCellView {
    private let subject = NSTextField(labelWithString: "")
    private let meta = NSTextField(labelWithString: "")
    private let sha = NSTextField(labelWithString: "")

    convenience init(identifier: NSUserInterfaceItemIdentifier) {
        self.init(frame: .zero)
        self.identifier = identifier
        subject.font = .systemFont(ofSize: 13)
        subject.lineBreakMode = .byTruncatingTail
        meta.font = .systemFont(ofSize: 11)
        meta.textColor = .secondaryLabelColor
        meta.lineBreakMode = .byTruncatingTail
        sha.font = .monospacedSystemFont(ofSize: 11, weight: .regular)
        sha.textColor = .secondaryLabelColor
        sha.setContentHuggingPriority(.required, for: .horizontal)
        sha.setContentCompressionResistancePriority(.required, for: .horizontal)
        for l in [subject, meta] { l.setContentCompressionResistancePriority(.init(1), for: .horizontal) }
        let text = NSStackView(views: [subject, meta])
        text.orientation = .vertical
        text.alignment = .leading
        text.spacing = 1
        text.setContentHuggingPriority(.init(1), for: .horizontal)
        let row = NSStackView(views: [text, sha])
        row.distribution = .fill
        row.spacing = 8
        row.translatesAutoresizingMaskIntoConstraints = false
        addSubview(row)
        NSLayoutConstraint.activate([
            row.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 2), row.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -2),
            row.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
    }

    func configure(_ c: Commit) {
        subject.stringValue = c.subject.isEmpty ? String(localized: "(no message)", comment: "Placeholder for a commit with an empty message") : c.subject
        meta.stringValue = "\(c.author) · \(HistoryFormat.ago(c.date))"
        sha.stringValue = c.shortSHA
    }
}

private final class PRFileCell: NSTableCellView {
    private let icon = NSImageView()
    private let name = NSTextField(labelWithString: "")
    private let counts = NSTextField(labelWithString: "")

    convenience init(identifier: NSUserInterfaceItemIdentifier) {
        self.init(frame: .zero)
        self.identifier = identifier
        counts.setContentHuggingPriority(.required, for: .horizontal)
        counts.setContentCompressionResistancePriority(.required, for: .horizontal)
        name.maximumNumberOfLines = 1
        name.setContentCompressionResistancePriority(.init(1), for: .horizontal)
        let row = NSStackView(views: [icon, name, counts])
        row.distribution = .fill
        row.spacing = 6
        row.alignment = .centerY
        row.translatesAutoresizingMaskIntoConstraints = false
        addSubview(row)
        NSLayoutConstraint.activate([
            row.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 2), row.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -2),
            row.centerYAnchor.constraint(equalTo: centerYAnchor),
            icon.widthAnchor.constraint(equalToConstant: 16), icon.heightAnchor.constraint(equalToConstant: 16),
        ])
    }

    func configure(_ e: PRPreviewEntry) {
        let f = e.file
        let (symbol, color): (String, NSColor) = switch f.kind {
        case .added: ("plus.circle.fill", .systemGreen)
        case .deleted: ("minus.circle.fill", .systemRed)
        case .renamed: ("arrow.right.circle.fill", .systemBlue)
        case .copied: ("plus.square.on.square", .systemBlue)
        default: ("pencil.circle.fill", .systemOrange)
        }
        icon.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
        icon.contentTintColor = color
        let url = f.path as NSString
        let s = NSMutableAttributedString(string: url.lastPathComponent, attributes: [.font: NSFont.systemFont(ofSize: 12)])
        if !url.deletingLastPathComponent.isEmpty {
            s.append(NSAttributedString(string: "  " + url.deletingLastPathComponent, attributes: [.font: NSFont.systemFont(ofSize: 11), .foregroundColor: NSColor.secondaryLabelColor]))
        }
        let oneLine = NSMutableParagraphStyle()
        oneLine.lineBreakMode = .byTruncatingTail   // attributed strings ignore the field's lineBreakMode: name first, folder gets cut
        s.addAttribute(.paragraphStyle, value: oneLine, range: NSRange(location: 0, length: s.length))
        name.attributedStringValue = s
        toolTip = f.oldPath.map { "\($0) → \(f.path)" } ?? f.path
        if let a = e.added, let d = e.deleted {
            let c = NSMutableAttributedString(string: "+\(a)", attributes: [.foregroundColor: NSColor.systemGreen])
            c.append(NSAttributedString(string: " −\(d)", attributes: [.foregroundColor: NSColor.systemRed]))
            c.addAttribute(.font, value: NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .regular), range: NSRange(location: 0, length: c.length))
            counts.attributedStringValue = c
        } else { counts.stringValue = "" }
    }
}
