import AppKit

/// Return opens the selected row.
private final class SwitcherTable: NSTableView {
    var onReturn: (() -> Void)?
    override func keyDown(with event: NSEvent) {
        if [36, 76].contains(event.keyCode) { onReturn?() } else { super.keyDown(with: event) }
    }
}

/// GitHub Desktop style "Current Repository" popover: filter + Add menu, then two tabs —
/// Local (Recent, repos grouped by owner with their worktrees nested) and GitHub (every repo gh can see, grouped by
/// owner; cloned ones open, the rest clone).
@MainActor final class RepoSwitcherController: NSViewController, NSTableViewDataSource, NSTableViewDelegate, NSSearchFieldDelegate, NSMenuDelegate {
    private enum Row { case header(String), repo(Repo, nested: Bool), remote(AddRepoGHRepo) }

    static var popover: NSPopover?
    private static var lastTab: Int {   // remembered across launches
        get { UserDefaults.standard.integer(forKey: "RepoSwitcher.tab") }
        set { UserDefaults.standard.set(newValue, forKey: "RepoSwitcher.tab") }
    }
    private enum RemoteState { case loading, unavailable, loaded }

    /// Opens (or closes) the switcher below `anchor`.
    static func toggle(relativeTo anchor: NSView, host: NSWindow?) {
        if let p = popover, p.isShown { p.performClose(nil); return }
        let p = NSPopover()
        p.behavior = .transient
        let vc = RepoSwitcherController(host: host)
        vc.close = { [weak p] in p?.performClose(nil) }
        p.contentViewController = vc
        p.show(relativeTo: anchor.bounds, of: anchor, preferredEdge: .minY)
        popover = p
    }

    private weak var host: NSWindow?
    private var close: () -> Void = {}
    private var rows: [Row] = []
    private var remotes: [AddRepoGHRepo] = []
    private var remoteState = RemoteState.loading
    private let tabs = NSSegmentedControl(labels: [String(localized: "Local", comment: "Repository switcher tab: repositories on this Mac"),
                                                   String(localized: "GitHub", comment: "Repository switcher tab: repositories on GitHub")],
                                          trackingMode: .selectOne, target: nil, action: nil)
    private let filter = NSSearchField()
    private let table = SwitcherTable()
    private let scroll = NSScrollView()
    private let empty = NSTextField(labelWithString: "")
    private var statusWork: DispatchWorkItem?

    init(host: NSWindow?) {
        self.host = host
        super.init(nibName: nil, bundle: nil)
    }
    required init?(coder: NSCoder) { fatalError() }

    override func loadView() {
        filter.placeholderString = String(localized: "Filter Repositories", comment: "Repository switcher search field placeholder")
        filter.delegate = self
        filter.sendsSearchStringImmediately = true

        let add = NSPopUpButton(frame: .zero, pullsDown: true)
        add.addItem(withTitle: String(localized: "Add", comment: "Repository switcher pull-down title"))
        for (title, symbol, action) in [
            (String(localized: "Clone Repository…", comment: "Menu item"), "arrow.down.circle", #selector(addClone)),
            (String(localized: "Create New Repository…", comment: "Menu item"), "plus.square", #selector(addCreate)),
            (String(localized: "Add Existing Repository…", comment: "Menu item"), "folder.badge.plus", #selector(addExisting)),
        ] {
            add.addItem(withTitle: title)
            let item = add.lastItem
            item?.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
            item?.target = self
            item?.action = action
        }
        add.setContentHuggingPriority(.required, for: .horizontal)
        let top = NSStackView(views: [filter, add])
        top.spacing = 8
        top.alignment = .centerY

        table.addTableColumn(NSTableColumn(identifier: .init("r")))
        table.headerView = nil
        table.style = .inset
        table.floatsGroupRows = false
        table.dataSource = self
        table.delegate = self
        table.target = self
        table.action = #selector(clicked)
        table.menu = NSMenu()
        table.menu?.delegate = self
        table.onReturn = { [weak self] in self?.activate(row: self?.table.selectedRow ?? -1) }
        scroll.documentView = table
        scroll.hasVerticalScroller = true
        scroll.drawsBackground = false
        scroll.contentView.postsBoundsChangedNotifications = true
        NotificationCenter.default.addObserver(self, selector: #selector(scrolled), name: NSView.boundsDidChangeNotification, object: scroll.contentView)
        NotificationCenter.default.addObserver(self, selector: #selector(statusChanged), name: .worktreeStatusDidChange, object: nil)

        GHKit.liquidSegmented(tabs)
        tabs.segmentDistribution = .fillEqually
        tabs.selectedSegment = Self.lastTab
        tabs.target = self
        tabs.action = #selector(tabChanged)

        empty.textColor = .secondaryLabelColor
        empty.alignment = .center
        empty.isHidden = true
        let root = NSView()
        for v in [top, tabs, scroll, empty] { v.translatesAutoresizingMaskIntoConstraints = false; root.addSubview(v) }
        NSLayoutConstraint.activate([
            root.widthAnchor.constraint(equalToConstant: 360), root.heightAnchor.constraint(equalToConstant: 480),
            top.topAnchor.constraint(equalTo: root.topAnchor, constant: 12),
            top.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 12), top.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -12),
            tabs.topAnchor.constraint(equalTo: top.bottomAnchor, constant: 8),
            tabs.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 12), tabs.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -12),
            scroll.topAnchor.constraint(equalTo: tabs.bottomAnchor, constant: 8),
            scroll.leadingAnchor.constraint(equalTo: root.leadingAnchor), scroll.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            scroll.bottomAnchor.constraint(equalTo: root.bottomAnchor),
            empty.centerXAnchor.constraint(equalTo: scroll.centerXAnchor), empty.centerYAnchor.constraint(equalTo: scroll.centerYAnchor),
            empty.widthAnchor.constraint(lessThanOrEqualTo: scroll.widthAnchor, constant: -40),
        ])
        view = root
        rebuild()
        WorktreeStatusCache.shared.loadMeta(mains: RepoStore.shared.repos.filter { r in RepoStore.shared.repos.contains { $0.worktreeOf == r.id } })
        Task { await loadRemotes() }
    }

    override func viewDidAppear() {
        super.viewDidAppear()
        view.window?.makeFirstResponder(filter)
        loadVisibleStatus()
    }

    // MARK: Data

    private func loadRemotes() async {
        if GH.isInstalled, await GH.isLoggedIn(), let all = try? await AddRepoGHRepo.loadAll() {
            remotes = all
            remoteState = .loaded
        } else {
            remoteState = .unavailable
        }
        rebuild()
    }

    private func title(_ r: Repo, nested: Bool) -> String {
        if let alias = RepoAlias[r] { return alias }
        guard r.isWorktree else { return r.name }
        let branch = WorktreeStatusCache.shared.meta[WorktreeStatusCache.key(r.path)].map(WorktreeText.title) ?? r.name
        if nested { return branch }
        let parent = RepoStore.shared.repos.first { $0.id == r.worktreeOf }?.name ?? r.name
        return "\(parent) · \(branch)"
    }

    private func rebuild() {
        let q = filter.stringValue.trimmingCharacters(in: .whitespaces)
        let all = RepoStore.shared.repos
        let byID = Dictionary(all.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        func hit(_ r: Repo) -> Bool {
            q.isEmpty || [title(r, nested: true), r.name, r.githubSlug ?? "", r.path].contains { $0.localizedCaseInsensitiveContains(q) }
        }
        var out: [Row] = []
        if tabs.selectedSegment == 1 {
            // GitHub: every repo gh can see, grouped by owner; cloned ones are the local repo (opens), others clone.
            let local = Dictionary(all.compactMap { r in r.githubSlug.map { ($0.lowercased(), r) } }, uniquingKeysWith: { a, b in a.isWorktree ? b : a })
            let shown = remotes.filter { q.isEmpty || $0.fullName.localizedCaseInsensitiveContains(q) }
            let groups = Dictionary(grouping: shown) { $0.owner.login }
            for owner in groups.keys.sorted(by: { $0.localizedStandardCompare($1) == .orderedAscending }) {
                out.append(.header(owner))
                out += groups[owner]!.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
                    .map { g in local[g.fullName.lowercased()].map { .repo($0, nested: false) } ?? .remote(g) }
            }
            finish(out, q: q)
            return
        }
        if q.isEmpty {
            let recent = all.filter { $0.lastOpened != nil }.sorted { $0.lastOpened! > $1.lastOpened! }.prefix(5)
            if !recent.isEmpty { out.append(.header(String(localized: "Recent", comment: "Repository switcher section"))); out += recent.map { .repo($0, nested: false) } }
        }
        let tops = all.filter { $0.worktreeOf.flatMap { byID[$0] } == nil }
        func children(_ r: Repo) -> [Repo] {
            all.filter { $0.worktreeOf == r.id }.sorted { title($0, nested: true).localizedStandardCompare(title($1, nested: true)) == .orderedAscending }
        }
        let other = String(localized: "Other", comment: "Repository switcher group for repos without a GitHub owner")
        let groups = Dictionary(grouping: tops) { $0.owner ?? other }
        for owner in groups.keys.sorted(by: { a, b in a == other ? false : b == other ? true : a.localizedStandardCompare(b) == .orderedAscending }) {
            var section: [Row] = []
            for r in groups[owner]!.sorted(by: { $0.name.localizedStandardCompare($1.name) == .orderedAscending }) {
                let kids = children(r)
                let shownKids = hit(r) ? kids : kids.filter(hit)
                guard hit(r) || !shownKids.isEmpty else { continue }
                section.append(.repo(r, nested: false))
                section += shownKids.map { .repo($0, nested: true) }
            }
            if !section.isEmpty { out.append(.header(owner)); out += section }
        }
        finish(out, q: q)
    }

    private func finish(_ out: [Row], q: String) {
        rows = out
        if !q.isEmpty {
            empty.stringValue = String(localized: "No Results", comment: "Repository switcher empty search state")
        } else if tabs.selectedSegment == 0 {
            empty.stringValue = String(localized: "No repositories yet", comment: "Repository switcher empty state")
        } else {
            switch remoteState {
            case .loading: empty.stringValue = String(localized: "Loading…", comment: "Repository switcher GitHub tab while loading")
            case .unavailable: empty.stringValue = GH.isInstalled
                ? String(localized: "Sign in to GitHub in Settings › Account to see your repositories.", comment: "Repository switcher GitHub tab without gh sign-in")
                : String(localized: "Install the GitHub CLI (brew install gh), then sign in from Settings.", comment: "Repository switcher GitHub tab when gh is not installed")
            case .loaded: empty.stringValue = String(localized: "No repositories on GitHub", comment: "Repository switcher GitHub tab empty state")
            }
        }
        empty.isHidden = !out.isEmpty
        let keep = table.selectedRow
        table.reloadData()
        selectFirstRepo(from: keep >= 0 ? keep : 0)
        loadVisibleStatus()
    }

    @objc private func tabChanged() {
        Self.lastTab = tabs.selectedSegment
        table.deselectAll(nil)
        rebuild()
        table.scrollRowToVisible(0)
    }

    private func isSelectable(_ row: Int) -> Bool { if case .header = rows[row] { false } else { true } }

    private func selectFirstRepo(from start: Int) {
        guard let row = (rows.indices).first(where: { $0 >= start && isSelectable($0) }) ?? rows.indices.first(where: isSelectable) else { return }
        table.selectRowIndexes([row], byExtendingSelection: false)
    }

    @objc private func statusChanged() {
        let keep = table.selectedRow
        table.reloadData()
        if keep >= 0 { table.selectRowIndexes([keep], byExtendingSelection: false) }
    }

    @objc private func scrolled() {
        statusWork?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.loadVisibleStatus() }
        statusWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15, execute: work)
    }

    /// Uncommitted counts only for the rows on screen (one `git status` each, cached, 4 at a time).
    private func loadVisibleStatus() {
        let range = table.rows(in: table.visibleRect)
        let paths = (range.location..<NSMaxRange(range)).compactMap { i -> String? in
            guard rows.indices.contains(i), case .repo(let r, _) = rows[i] else { return nil }
            return r.path
        }
        WorktreeStatusCache.shared.loadChanges(paths: paths)
    }

    func controlTextDidChange(_ obj: Notification) { rebuild() }

    /// Arrows and Return work from the filter field; Esc closes.
    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        switch selector {
        case #selector(NSResponder.moveDown(_:)): move(1)
        case #selector(NSResponder.moveUp(_:)): move(-1)
        case #selector(NSResponder.insertNewline(_:)): activate(row: table.selectedRow)
        case #selector(NSResponder.cancelOperation(_:)): close()
        default: return false
        }
        return true
    }

    private func move(_ delta: Int) {
        var row = table.selectedRow + delta
        while rows.indices.contains(row), !isSelectable(row) { row += delta }
        guard rows.indices.contains(row) else { return }
        table.selectRowIndexes([row], byExtendingSelection: false)
        table.scrollRowToVisible(row)
    }

    // MARK: Table

    func numberOfRows(in tableView: NSTableView) -> Int { rows.count }
    func tableView(_ tableView: NSTableView, isGroupRow row: Int) -> Bool { !isSelectable(row) }
    func tableView(_ tableView: NSTableView, shouldSelectRow row: Int) -> Bool { isSelectable(row) }
    func tableView(_ tableView: NSTableView, heightOfRow row: Int) -> CGFloat { isSelectable(row) ? 28 : 26 }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let cell = NSTableCellView()
        let icon = NSImageView()
        icon.imageScaling = .scaleNone
        icon.imageAlignment = .alignCenter
        icon.symbolConfiguration = .init(pointSize: 13, weight: .regular)
        let name = NSTextField(labelWithString: "")
        name.lineBreakMode = .byTruncatingTail
        name.setContentCompressionResistancePriority(.init(1), for: .horizontal)
        var trailing: [NSView] = []
        var indent: CGFloat = 0
        switch rows[row] {
        case .header(let t):
            name.stringValue = t
            name.font = .systemFont(ofSize: 11, weight: .semibold)
            name.textColor = .secondaryLabelColor
            return Self.pin(cell, leading: [name], name: name, trailing: [], indent: 0, centered: false)
        case .repo(let r, let nested):
            let missing = !FileManager.default.fileExists(atPath: r.path)
            if missing {
                icon.image = NSImage(systemSymbolName: "exclamationmark.triangle.fill", accessibilityDescription: nil)
                icon.contentTintColor = .systemOrange
            } else if r.isWorktree {
                icon.image = NSImage(systemSymbolName: "square.stack.3d.up", accessibilityDescription: nil)
                icon.contentTintColor = .systemIndigo
            } else {
                icon.image = r.projectType.icon(side: 14)
                icon.contentTintColor = .secondaryLabelColor   // tints only the folder symbol of an unknown type
            }
            name.stringValue = title(r, nested: nested)
            if missing { name.textColor = .secondaryLabelColor }
            indent = nested ? 18 : 0
            if r.isPrivate == true {
                let lock = NSImageView(image: NSImage(systemSymbolName: "lock.fill", accessibilityDescription: String(localized: "Private", comment: "Accessibility label for the private-repository lock")) ?? NSImage())
                lock.symbolConfiguration = .init(scale: .small)
                lock.contentTintColor = .tertiaryLabelColor
                trailing.append(lock)
            }
            if let n = WorktreeStatusCache.shared.changes(for: r.path), n > 0 {
                let dot = NSImageView(image: NSImage(systemSymbolName: "circle.fill", accessibilityDescription: String(localized: "Uncommitted changes", comment: "Accessibility label for the changes dot")) ?? NSImage())
                dot.symbolConfiguration = .init(pointSize: 7, weight: .regular)
                dot.contentTintColor = .controlAccentColor
                dot.toolTip = String(localized: "\(n) uncommitted files", comment: "Tooltip of the repository switcher's changes dot; number of files")
                trailing.append(dot)
            }
            cell.toolTip = missing ? String(localized: "Folder not found: \(r.path)", comment: "Tooltip; folder path") : r.path
        case .remote(let g):
            icon.image = NSImage(systemSymbolName: "arrow.down.circle", accessibilityDescription: nil)
            icon.contentTintColor = .controlAccentColor
            name.stringValue = g.name
            if g.isPrivate {
                let lock = NSImageView(image: NSImage(systemSymbolName: "lock.fill", accessibilityDescription: String(localized: "Private", comment: "Accessibility label for the private-repository lock")) ?? NSImage())
                lock.symbolConfiguration = .init(scale: .small)
                lock.contentTintColor = .tertiaryLabelColor
                trailing.append(lock)
            }
            cell.toolTip = String(localized: "Clone \(g.fullName)…", comment: "Tooltip of a not-yet-cloned GitHub repository row; owner/name")
        }
        cell.imageView = icon
        cell.textField = name
        return Self.pin(cell, leading: [icon, name], name: name, trailing: trailing, indent: indent, centered: true)
    }

    /// Icon slot (20pt) + 6pt gap + name, trailing accessories 6pt apart on the right edge; all vertically centred.
    private static func pin(_ cell: NSTableCellView, leading: [NSView], name: NSTextField, trailing: [NSView], indent: CGFloat, centered: Bool) -> NSTableCellView {
        for v in leading + trailing { v.translatesAutoresizingMaskIntoConstraints = false; cell.addSubview(v) }
        var c: [NSLayoutConstraint] = [name.centerYAnchor.constraint(equalTo: cell.centerYAnchor)]
        if centered, let icon = leading.first {
            c += [icon.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 2 + indent), icon.widthAnchor.constraint(equalToConstant: 20),
                  icon.centerYAnchor.constraint(equalTo: cell.centerYAnchor), name.leadingAnchor.constraint(equalTo: icon.trailingAnchor, constant: 6)]
        } else {
            c.append(name.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 2))
        }
        var edge = cell.trailingAnchor
        var gap: CGFloat = -4
        for t in trailing.reversed() {
            t.setContentCompressionResistancePriority(.required, for: .horizontal)
            c += [t.trailingAnchor.constraint(equalTo: edge, constant: gap), t.centerYAnchor.constraint(equalTo: cell.centerYAnchor)]
            edge = t.leadingAnchor
            gap = -6
        }
        c.append(name.trailingAnchor.constraint(lessThanOrEqualTo: edge, constant: trailing.isEmpty ? -4 : -6))
        NSLayoutConstraint.activate(c)
        return cell
    }

    // MARK: Actions

    @objc private func clicked() { activate(row: table.clickedRow) }

    private func activate(row: Int) {
        guard rows.indices.contains(row) else { return }
        let host = host
        switch rows[row] {
        case .header: break
        case .repo(let r, _):
            guard FileManager.default.fileExists(atPath: r.path) else {
                Alerts.modal(String(localized: "“\(r.name)” can't be found", comment: "Alert title; repository name"),
                             String(localized: "The folder no longer exists at \((r.path as NSString).abbreviatingWithTildeInPath).", comment: "Alert text; folder path"))
                return
            }
            close()
            Workspace.shared.open(r)
        case .remote(let g):
            close()
            AddRepoFlow.clone(on: host, prefill: g.fullName)
        }
    }

    // MARK: Context menu

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        let row = table.clickedRow
        guard rows.indices.contains(row), case .repo(let r, _) = rows[row] else { return }
        let host = host
        let exists = FileManager.default.fileExists(atPath: r.path)
        func add(_ title: String, _ symbol: String, enabled: Bool = true, _ run: @escaping () -> Void) { menu.addItem(SidebarMenuAction.item(title, symbol: symbol, enabled: enabled, run)) }
        func copy(_ s: String) -> () -> Void { { NSPasteboard.copy(s) } }

        add(RepoAlias[r] == nil ? String(localized: "Create Alias…", comment: "Repository switcher menu: give the repo a display name")
                                : String(localized: "Change Alias…", comment: "Repository switcher menu"), "character.cursor.ibeam") { [weak self] in self?.editAlias(r) }
        if RepoAlias[r] != nil { add(String(localized: "Remove Alias", comment: "Repository switcher menu"), "xmark.circle") { [weak self] in RepoAlias[r] = nil; self?.rebuild() } }
        add(String(localized: "New Worktree…", comment: "Repository switcher menu"), "folder.badge.plus", enabled: exists) { [weak self] in
            self?.close(); Task { await BranchActions.newWorktree(repo: r, window: host) }
        }
        add(String(localized: "Copy Repo Name", comment: "Repository switcher menu"), "doc.on.doc", copy(r.name))
        add(String(localized: "Copy Repo Path", comment: "Repository switcher menu"), "doc.on.doc", copy(r.path))
        menu.addItem(.separator())
        if let url = r.githubURL { add(String(localized: "View on GitHub", comment: "Menu item title"), "globe") { NSWorkspace.shared.open(url) } }
        let shell = InstalledApps.app(AppSettings.shellBundleID) ?? InstalledApps.app("com.apple.Terminal")
        if let shell {
            add(InstalledApps.openInShellTitle(shell), "terminal", enabled: exists) { Self.open(r.url, with: shell.url, host: host) }
        }
        add(String(localized: "Reveal in Finder", comment: "Repository switcher menu"), "folder", enabled: exists) { NSWorkspace.shared.activateFileViewerSelecting([r.url]) }
        if CustomEditor.isSelected {
            add(String(localized: "Open in \(CustomEditor.name)", comment: "Menu item; editor app name"), "chevron.left.forwardslash.chevron.right", enabled: exists) { CustomEditor.open(r.url, window: host) }
        } else if let app = InstalledApps.editor(for: r) {
            add(String(localized: "Open in \(app.name)", comment: "Menu item; editor app name"), "chevron.left.forwardslash.chevron.right", enabled: exists) { Self.open(r.url, with: app.url, host: host) }
        }
        menu.addItem(.separator())
        add(String(localized: "Remove…", comment: "Repository switcher menu: remove repo from the list"), "minus.circle") { [weak self] in self?.confirmRemove(r) }
    }

    private static func open(_ folder: URL, with app: URL, host _: NSWindow?) {
        Task {
            do { try await NSWorkspace.shared.open([folder], withApplicationAt: app, configuration: NSWorkspace.OpenConfiguration()) }
            catch { Alerts.show(error, on: nil) }
        }
    }

    private func editAlias(_ r: Repo) {
        let field = NSTextField(string: RepoAlias[r] ?? "")
        field.placeholderString = r.name
        field.frame = NSRect(x: 0, y: 0, width: 260, height: 22)
        let alert = Alerts.make(String(localized: "Alias for “\(r.name)”", comment: "Alert title; repository name"),
                                String(localized: "Shown instead of the folder name in the repository list. Leave empty to use the folder name.", comment: "Alert text for repo alias"),
                                buttons: [String(localized: "Save", comment: "Alert button"), String(localized: "Cancel", comment: "Alert button")], accessory: field)
        alert.window.initialFirstResponder = field
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        RepoAlias[r] = field.stringValue
        rebuild()
    }

    private func confirmRemove(_ r: Repo) { RepoRemoval.confirm(r, window: nil) { [weak self] in self?.rebuild() } }

    @objc private func addClone() { let h = host; close(); AddRepoFlow.clone(on: h) }
    @objc private func addCreate() { let h = host; close(); AddRepoFlow.create(on: h) }
    @objc private func addExisting() { let h = host; close(); AddRepoFlow.addExisting(on: h) }
}

/// Display names for repos (switcher context menu › Create Alias), keyed by path. The folder name stays the real name.
@MainActor enum RepoAlias {
    private static let key = "repoAliases"
    static subscript(_ r: Repo) -> String? {
        get { (UserDefaults.standard.dictionary(forKey: key) as? [String: String])?[r.path] }
        set {
            var all = UserDefaults.standard.dictionary(forKey: key) as? [String: String] ?? [:]
            let v = newValue?.trimmingCharacters(in: .whitespaces)
            all[r.path] = (v?.isEmpty ?? true) ? nil : v
            UserDefaults.standard.set(all, forKey: key)
        }
    }
}
