import AppKit

/// Toolbar control showing the current branch (or Detached HEAD / Rebasing… / Merging…); click opens the picker popover.
/// The toolbar draws the glass capsule; this view is borderless.
final class BranchToolbarButton: ToolbarContentView {
    private var popover: NSPopover?
    private var generation = 0
    private var operationInProgress = false
    private var busyTitle: String?   // a checkout / create / delete / merge / rebase is running (BranchActions.busy)

    /// The window's repo (a toolbar belongs to exactly one main window).
    private weak var controller: MainWindowController?
    private var repo: Repo? { controller?.repo }

    convenience init(controller: MainWindowController) {
        self.init(maxWidth: 220, twoLine: false)
        widthAnchor.constraint(equalToConstant: 200).isActive = true   // fixed, like GitHub Desktop: switching branches doesn't shift the toolbar
        self.controller = controller
        setAccessibilityIdentifier("toolbar.branch")
        onClick = { [weak self] in self?.toggle() }
        NotificationCenter.default.addObserver(self, selector: #selector(repoChanged(_:)), name: .repoDidChange, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(busyChanged(_:)), name: .branchBusyDidChange, object: nil)
        refresh()
    }

    @objc private func repoChanged(_ n: Notification) {
        if (n.object as? String) == repo?.path { refresh() }
    }

    /// Spinner + "Switching to …" while a branch operation runs; the button is disabled until it ends.
    @objc private func busyChanged(_ n: Notification) {
        guard (n.object as? String) == repo?.path else { return }
        busyTitle = n.userInfo?["title"] as? String
        guard let busyTitle else { refresh(); return }
        isEnabled = false
        set(symbol: "arrow.triangle.branch", title: busyTitle, busy: true, tint: .controlAccentColor)
        toolTip = busyTitle
    }

    @objc private func refresh() {
        guard busyTitle == nil else { return }
        guard let repo else {
            isEnabled = false
            set(symbol: "arrow.triangle.branch", title: String(localized: "No Repository", comment: "User-visible text in branch, sync or conflict UI"), tint: .controlAccentColor)
            return
        }
        isEnabled = true
        generation += 1
        let g = generation
        Task {
            let state = await repo.git.operationState()
            let branch = await repo.git.currentBranch()
            guard g == generation, busyTitle == nil else { return }
            operationInProgress = state != .none
            switch state {
            case .rebase: set(symbol: "arrow.triangle.merge", title: String(localized: "Rebasing…", comment: "User-visible text in branch, sync or conflict UI"), tint: .controlAccentColor)
            case .merge: set(symbol: "arrow.triangle.merge", title: String(localized: "Merging…", comment: "User-visible text in branch, sync or conflict UI"), tint: .controlAccentColor)
            case .cherryPick: set(symbol: "arrow.triangle.merge", title: String(localized: "Cherry-picking…", comment: "User-visible text in branch, sync or conflict UI"), tint: .controlAccentColor)
            case .revert: set(symbol: "arrow.uturn.backward", title: String(localized: "Reverting…", comment: "User-visible text in branch, sync or conflict UI"), tint: .controlAccentColor)
            case .none:
                if let branch { set(symbol: "arrow.triangle.branch", title: branch, tint: .controlAccentColor) }
                else { set(symbol: "exclamationmark.triangle", title: String(localized: "Detached HEAD", comment: "User-visible text in branch, sync or conflict UI"), tint: .controlAccentColor) }
            }
            toolTip = titleLabel.stringValue
        }
    }

    func toggle() {
        if let p = popover, p.isShown { p.performClose(nil); return }
        guard let repo else { return }
        if operationInProgress, let w = window {   // Merging… / Rebasing… -> reopen the conflict resolver
            ConflictsSheet.present(repo: repo, on: w)
            return
        }
        let p = NSPopover()
        p.behavior = .transient
        let vc = BranchPopoverController(repo: repo, host: window)
        vc.dismiss = { [weak p] in p?.performClose(nil) }
        p.contentViewController = vc
        p.show(relativeTo: bounds, of: self, preferredEdge: .minY)
        popover = p
    }
}

private final class PickerTableView: NSTableView {
    var onReturn: (() -> Void)?
    override func keyDown(with event: NSEvent) {
        if event.keyCode == 36 || event.keyCode == 76 { onReturn?() } else { super.keyDown(with: event) }
    }
}

private final class PickerCell: NSTableCellView {
    let icon = NSImageView()
    let name = NSTextField(labelWithString: "")
    let detail = NSTextField(labelWithString: "")
    init() {
        super.init(frame: .zero)
        identifier = NSUserInterfaceItemIdentifier("picker")
        icon.symbolConfiguration = .init(pointSize: 12, weight: .regular)
        name.lineBreakMode = .byTruncatingTail
        detail.font = .systemFont(ofSize: 11)
        detail.textColor = .secondaryLabelColor
        detail.lineBreakMode = .byTruncatingHead
        for v in [icon, name, detail] { v.translatesAutoresizingMaskIntoConstraints = false; addSubview(v) }
        NSLayoutConstraint.activate([
            icon.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 4), icon.centerYAnchor.constraint(equalTo: centerYAnchor),
            icon.widthAnchor.constraint(equalToConstant: 16),
            name.leadingAnchor.constraint(equalTo: icon.trailingAnchor, constant: 6), name.centerYAnchor.constraint(equalTo: centerYAnchor),
            detail.leadingAnchor.constraint(greaterThanOrEqualTo: name.trailingAnchor, constant: 8),
            detail.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -4), detail.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
    }
    required init?(coder: NSCoder) { fatalError() }
}

@MainActor final class BranchPopoverController: NSViewController, NSTableViewDataSource, NSTableViewDelegate, NSSearchFieldDelegate, NSMenuDelegate {
    private enum Item { case header(String), branch(Branch), tag(String), worktree(Worktree) }
    private let repo: Repo
    private weak var host: NSWindow?
    var dismiss: () -> Void = {}
    private var branches: [Branch] = [], tags: [String] = [], worktrees: [Worktree] = []
    private var items: [Item] = []
    private let search = NSSearchField()
    private let segments = NSSegmentedControl(labels: [String(localized: "Branches", comment: "User-visible text in branch, sync or conflict UI"), String(localized: "Tags", comment: "User-visible text in branch, sync or conflict UI"), String(localized: "Worktrees", comment: "User-visible text in branch, sync or conflict UI")], trackingMode: .selectOne, target: nil, action: nil)
    private let table = PickerTableView()
    private let empty = NSTextField(labelWithString: "")
    private let newButton = NSButton()
    private static let relative: RelativeDateTimeFormatter = { let f = RelativeDateTimeFormatter(); f.unitsStyle = .short; return f }()

    init(repo: Repo, host: NSWindow?) {
        self.repo = repo
        self.host = host
        super.init(nibName: nil, bundle: nil)
    }
    required init?(coder: NSCoder) { fatalError() }

    override func loadView() {
        search.placeholderString = String(localized: "Filter", comment: "Text field placeholder")
        search.delegate = self
        GHKit.liquidSegmented(segments)   // same Liquid Glass tab look as the repo switcher and the other pickers
        segments.selectedSegment = 0
        segments.target = self
        segments.action = #selector(segmentChanged)
        segments.segmentDistribution = .fillEqually

        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("c"))
        table.addTableColumn(column)
        table.headerView = nil
        table.style = .inset
        table.rowHeight = 26
        table.dataSource = self
        table.delegate = self
        table.target = self
        table.action = #selector(singleClick)      // GitHub Desktop: one click switches branch
        table.doubleAction = #selector(activate)   // tags (detached HEAD) need a deliberate double-click
        table.floatsGroupRows = false
        table.onReturn = { [weak self] in self?.activate() }
        let menu = NSMenu()
        menu.delegate = self
        table.menu = menu
        let scroll = NSScrollView()
        scroll.documentView = table
        scroll.hasVerticalScroller = true
        scroll.drawsBackground = false
        scroll.wantsLayer = true
        scroll.layer?.masksToBounds = true   // keep row highlights from bleeding under the segmented control

        empty.textColor = .secondaryLabelColor
        empty.alignment = .center
        empty.isHidden = true
        newButton.bezelStyle = .glass
        newButton.target = self
        newButton.action = #selector(newItem)
        newButton.controlSize = .large

        let root = NSView()
        for v in [search, segments, scroll, empty, newButton] { v.translatesAutoresizingMaskIntoConstraints = false; root.addSubview(v) }
        NSLayoutConstraint.activate([
            root.widthAnchor.constraint(equalToConstant: 360), root.heightAnchor.constraint(equalToConstant: 440),
            search.topAnchor.constraint(equalTo: root.topAnchor, constant: 12),
            search.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 12), search.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -12),
            segments.topAnchor.constraint(equalTo: search.bottomAnchor, constant: 8),
            segments.leadingAnchor.constraint(equalTo: search.leadingAnchor), segments.trailingAnchor.constraint(equalTo: search.trailingAnchor),
            scroll.topAnchor.constraint(equalTo: segments.bottomAnchor, constant: 10),
            scroll.leadingAnchor.constraint(equalTo: root.leadingAnchor), scroll.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            scroll.bottomAnchor.constraint(equalTo: newButton.topAnchor, constant: -8),
            empty.centerXAnchor.constraint(equalTo: scroll.centerXAnchor), empty.centerYAnchor.constraint(equalTo: scroll.centerYAnchor),
            newButton.leadingAnchor.constraint(equalTo: search.leadingAnchor), newButton.trailingAnchor.constraint(equalTo: search.trailingAnchor),
            newButton.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -12),
        ])
        view = root
        updateButton()
        Task { await load() }
    }

    private func load() async {
        let git = repo.git
        branches = (try? await git.branches()) ?? []
        tags = (try? await git.tags()) ?? []
        worktrees = (try? await git.worktrees()) ?? []
        if worktrees.count > 1 { WorktreeStatusCache.shared.load(worktrees, repo: repo) }   // fills the default branch for menu titles
        rebuild()
    }

    private func updateButton() {
        let (t, s) = [(String(localized: "New Branch…", comment: "User-visible text in branch, sync or conflict UI"), "plus"), (String(localized: "New Tag…", comment: "User-visible text in branch, sync or conflict UI"), "tag"), (String(localized: "New Worktree…", comment: "User-visible text in branch, sync or conflict UI"), "folder.badge.plus")][segments.selectedSegment]
        newButton.title = t
        newButton.image = NSImage(systemSymbolName: s, accessibilityDescription: nil)
        newButton.imagePosition = .imageLeading
    }

    private func rebuild() {
        let q = search.stringValue.lowercased()
        func ok(_ s: String) -> Bool { q.isEmpty || s.lowercased().contains(q) }
        items = []
        switch segments.selectedSegment {
        case 0:
            let local = branches.filter { !$0.isRemote && ok($0.name) }, remote = branches.filter { $0.isRemote && ok($0.name) }
            if !local.isEmpty { items += [.header(String(localized: "Local", comment: "User-visible text in branch, sync or conflict UI"))] + local.map { .branch($0) } }
            if !remote.isEmpty { items += [.header(String(localized: "Remote", comment: "User-visible text in branch, sync or conflict UI"))] + remote.map { .branch($0) } }
        case 1: items = tags.filter(ok).map { .tag($0) }
        default: items = worktrees.filter { ok($0.path) || ok($0.branch ?? "") }.map { .worktree($0) }
        }
        empty.stringValue = !q.isEmpty ? String(localized: "No matches", comment: "Label text") : [String(localized: "No branches", comment: "User-visible text in branch, sync or conflict UI"), String(localized: "No tags", comment: "User-visible text in branch, sync or conflict UI"), String(localized: "No worktrees", comment: "User-visible text in branch, sync or conflict UI")][segments.selectedSegment]
        table.toolTip = segments.selectedSegment == 1 ? String(localized: "Double-click a tag to check it out (detached HEAD)", comment: "Tooltip") : nil
        empty.isHidden = !items.isEmpty
        table.reloadData()
    }

    @objc private func segmentChanged() { updateButton(); rebuild() }
    func controlTextDidChange(_ obj: Notification) { rebuild() }

    // MARK: Table

    func numberOfRows(in tableView: NSTableView) -> Int { items.count }
    func tableView(_ tableView: NSTableView, isGroupRow row: Int) -> Bool { if case .header = items[row] { true } else { false } }
    func tableView(_ tableView: NSTableView, shouldSelectRow row: Int) -> Bool { if case .header = items[row] { false } else { true } }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        if case .header(let t) = items[row] {
            let l = NSTextField(labelWithString: t)
            l.font = .systemFont(ofSize: 11, weight: .semibold)
            l.textColor = .secondaryLabelColor
            return l
        }
        let cell = (tableView.makeView(withIdentifier: NSUserInterfaceItemIdentifier("picker"), owner: nil) as? PickerCell) ?? PickerCell()
        cell.name.font = .systemFont(ofSize: 13)
        cell.name.setContentCompressionResistancePriority(.init(500), for: .horizontal)
        cell.detail.setContentCompressionResistancePriority(.init(750), for: .horizontal)
        cell.icon.contentTintColor = .secondaryLabelColor
        func sym(_ s: String) { cell.icon.image = NSImage(systemSymbolName: s, accessibilityDescription: nil) }
        switch items[row] {
        case .branch(let b):
            sym(b.isCurrent ? "checkmark" : b.isRemote ? "icloud" : "arrow.triangle.branch")
            cell.icon.contentTintColor = b.isCurrent ? .controlAccentColor : b.isRemote ? .systemPurple : .systemGreen
            cell.name.stringValue = b.name
            cell.name.font = .systemFont(ofSize: 13, weight: b.isCurrent ? .semibold : .regular)
            let counts = NSMutableAttributedString()
            let font = cell.detail.font ?? .systemFont(ofSize: 11)
            for (n, arrow, c) in [(b.ahead, "↑", NSColor.systemOrange), (b.behind, "↓", .systemBlue)] where n > 0 {
                counts.append(NSAttributedString(string: (counts.length > 0 ? " " : "") + "\(arrow)\u{2009}\(n)", attributes: [.foregroundColor: c, .font: font]))
            }
            if let d = b.date {   // GitHub Desktop: last commit time of each branch
                counts.append(NSAttributedString(string: (counts.length > 0 ? "  " : "") + Self.relative.localizedString(for: min(d, Date()), relativeTo: Date()),
                                                 attributes: [.foregroundColor: NSColor.secondaryLabelColor, .font: font]))
            }
            cell.detail.attributedStringValue = counts
            cell.toolTip = b.name
        case .tag(let t):
            sym("tag"); cell.icon.contentTintColor = .systemOrange; cell.name.stringValue = t; cell.detail.stringValue = ""
        case .worktree(let w):
            sym(w.isMain ? "house" : "folder")
            cell.icon.contentTintColor = .systemIndigo
            let missing = !FileManager.default.fileExists(atPath: w.path)
            if missing {
                sym("exclamationmark.triangle.fill")
                cell.icon.contentTintColor = .systemOrange
            }
            cell.name.stringValue = WorktreeText.title(w)
            cell.name.textColor = missing ? .secondaryLabelColor : .labelColor
            cell.detail.stringValue = (w.path as NSString).abbreviatingWithTildeInPath
            cell.name.setContentCompressionResistancePriority(.init(750), for: .horizontal)
            cell.detail.setContentCompressionResistancePriority(.init(500), for: .horizontal)
            cell.toolTip = w.path
        case .header: break
        }
        return cell
    }

    // MARK: Actions

    private func finish(_ work: @escaping () async -> Void) {
        dismiss()
        Task { await work() }
    }

    private func item(at row: Int) -> Item? { items.indices.contains(row) ? items[row] : nil }

    @objc private func singleClick() {
        guard table.clickedRow >= 0, let it = item(at: table.clickedRow) else { return }
        switch it {
        case .branch(let b) where b.isCurrent: dismiss()
        case .branch, .worktree: activate()
        case .tag, .header: break
        }
    }

    @objc private func activate() {
        let row = table.clickedRow >= 0 ? table.clickedRow : table.selectedRow
        guard let it = item(at: row) else { return }
        let (repo, host) = (repo, host)
        switch it {
        case .branch(let b): finish { await BranchActions.switchTo(b, repo: repo, window: host) }
        case .tag(let t): finish { await BranchActions.checkoutTag(t, repo: repo, window: host) }
        case .worktree(let w):
            guard !WorktreeActions.same(w.path, repo.path), FileManager.default.fileExists(atPath: w.path) else { return }
            finish { await BranchActions.openWorktree(w, window: host) }
        case .header: break
        }
    }

    @objc private func newItem() {
        let (repo, host) = (repo, host)
        switch segments.selectedSegment {
        case 0: finish { await BranchActions.newBranch(repo: repo, window: host) }
        case 1: finish { await BranchActions.newTag(repo: repo, window: host) }
        default: finish { await BranchActions.newWorktree(repo: repo, window: host) }
        }
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        guard let it = item(at: table.clickedRow) else { return }
        let (repo, host) = (repo, host)
        func add(_ title: String, enabled: Bool = true, _ work: @escaping () async -> Void) {
            let m = MenuAction.item(title) { [weak self] in self?.finish(work) }
            m.isEnabled = enabled
            menu.addItem(m)
        }
        func copy(_ s: String) { NSPasteboard.copy(s) }
        switch it {
        case .branch(let b):
            add(String(localized: "Checkout", comment: "User-visible text in branch, sync or conflict UI"), enabled: !b.isCurrent) { await BranchActions.switchTo(b, repo: repo, window: host) }
            menu.addItem(.separator())
            add(String(localized: "Merge into Current Branch…", comment: "User-visible text in branch, sync or conflict UI"), enabled: !b.isCurrent) { await BranchActions.merge(repo: repo, window: host, preselect: b.name) }
            add(String(localized: "Rebase Current Branch onto This…", comment: "User-visible text in branch, sync or conflict UI"), enabled: !b.isCurrent) { await BranchActions.rebase(repo: repo, window: host, base: b.name) }
            add(String(localized: "New Branch from Here…", comment: "User-visible text in branch, sync or conflict UI")) { await BranchActions.newBranch(repo: repo, window: host, from: b.name) }
            menu.addItem(.separator())
            add(String(localized: "Rename…", comment: "User-visible text in branch, sync or conflict UI"), enabled: !b.isRemote) { await BranchActions.rename(repo: repo, window: host, branch: b.name) }
            add(String(localized: "Delete…", comment: "User-visible text in branch, sync or conflict UI"), enabled: !b.isRemote && !b.isCurrent) { await BranchActions.delete(repo: repo, window: host, branch: b) }
            menu.addItem(.separator())
            add(String(localized: "Copy Name", comment: "User-visible text in branch, sync or conflict UI")) { copy(b.name) }
        case .tag(let t):
            add(String(localized: "Checkout (Detached)", comment: "User-visible text in branch, sync or conflict UI")) { await BranchActions.checkoutTag(t, repo: repo, window: host) }
            add(String(localized: "Push Tag", comment: "User-visible text in branch, sync or conflict UI")) { await BranchActions.pushTag(t, repo: repo, window: host) }
            menu.addItem(.separator())
            add(String(localized: "Delete…", comment: "User-visible text in branch, sync or conflict UI")) { await BranchActions.deleteTag(t, repo: repo, window: host) }
            add(String(localized: "Copy Name", comment: "User-visible text in branch, sync or conflict UI")) { copy(t) }
        case .worktree(let w):
            for e in WorktreeMenu.entries(for: w, repo: repo, window: host) {
                switch e {
                case .item(let title, _, let enabled, let run):
                    let m = MenuAction.item(title) { [weak self] in self?.finish { run() } }
                    m.isEnabled = enabled
                    menu.addItem(m)
                case .separator: menu.addItem(.separator())
                }
            }
        case .header: break
        }
    }
}

/// Target object that runs a closure for a menu item (retained via representedObject).
@MainActor private final class MenuAction: NSObject {
    private let handler: () -> Void
    init(_ handler: @escaping () -> Void) { self.handler = handler }
    @objc func run() { handler() }
    static func item(_ title: String, _ handler: @escaping () -> Void) -> NSMenuItem {
        let a = MenuAction(handler)
        let m = NSMenuItem(title: title, action: #selector(run), keyEquivalent: "")
        m.target = a
        m.representedObject = a
        return m
    }
}
