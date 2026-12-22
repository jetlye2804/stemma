import AppKit

/// SourceTree-style sidebar for the window's repo: a header (project icon + name) and collapsible
/// Branches / Remotes / Tags / Stashes / Worktrees. Context menus live in SidebarMenu.swift.
/// Sidebar outline: a gap between the disclosure chevron and each row's icon, and animated expand/collapse
/// (chevron rotates, rows slide) when the user toggles a section.
final class SidebarOutlineView: NSOutlineView {
    var animatesDisclosure = true

    override func frameOfCell(atColumn column: Int, row: Int) -> NSRect {
        var r = super.frameOfCell(atColumn: column, row: row)
        r.origin.x += 4; r.size.width -= 4
        return r
    }

    override func expandItem(_ item: Any?, expandChildren: Bool) {
        guard animatesDisclosure else { return super.expandItem(item, expandChildren: expandChildren) }
        NSAnimationContext.runAnimationGroup { $0.allowsImplicitAnimation = true; super.expandItem(item, expandChildren: expandChildren) }
    }

    override func collapseItem(_ item: Any?, collapseChildren: Bool) {
        guard animatesDisclosure else { return super.collapseItem(item, collapseChildren: collapseChildren) }
        NSAnimationContext.runAnimationGroup { $0.allowsImplicitAnimation = true; super.collapseItem(item, collapseChildren: collapseChildren) }
    }
}

final class SidebarViewController: NSViewController, NSOutlineViewDataSource, NSOutlineViewDelegate, NSSearchFieldDelegate {
    let outline = SidebarOutlineView()
    private weak var owner: MainWindowController?
    var repo: Repo? { owner?.repo }
    let headerMenu = NSMenu()
    private let headerIcon = NSImageView()
    private let headerName = NSTextField(labelWithString: "")
    private let headerDetail = NSTextField(labelWithString: "")
    private let headerLock = NSImageView()
    private let headerChevron = NSImageView()
    private let headerRow = NSStackView()
    private let filter = NSSearchField()
    private(set) var roots: [SidebarNode] = []
    private var index: [String: SidebarNode] = [:]
    private(set) var snapshot: SidebarSnapshot?
    private var loadGeneration = 0
    private var debounce: DispatchWorkItem?
    private var rebuilding = false
    private var collapsed = Set(UserDefaults.standard.stringArray(forKey: "SidebarCollapsed") ?? [])
    private var expanded = Set(UserDefaults.standard.stringArray(forKey: "SidebarExpanded") ?? [])
    private var navigateWork: DispatchWorkItem?

    init(owner: MainWindowController) {
        self.owner = owner
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { fatalError() }

    /// Long lists (tags, many remote branches) start collapsed unless the user expanded them before.
    /// While filtering everything that matches is shown.
    private func isCollapsed(_ n: SidebarNode) -> Bool {
        if !filter.stringValue.isEmpty { return false }
        if collapsed.contains(n.key) { return true }
        if n.isSection && n.refCount == 0 { return !expanded.contains(n.key) }   // empty: closed until opened (shows its hint)
        return n.children.count > 12 && !expanded.contains(n.key)
    }

    override func loadView() {
        outline.headerView = nil
        outline.style = .sourceList
        outline.floatsGroupRows = false
        outline.rowSizeStyle = .default
        outline.autosaveExpandedItems = false
        outline.addTableColumn(NSTableColumn(identifier: .init("repo")))
        outline.dataSource = self
        outline.delegate = self
        outline.target = self
        outline.action = #selector(clicked)
        outline.doubleAction = #selector(doubleClicked)
        let menu = NSMenu()
        menu.delegate = self
        outline.menu = menu

        let scroll = NSScrollView()
        scroll.documentView = outline
        scroll.hasVerticalScroller = true
        scroll.drawsBackground = false

        filter.placeholderString = String(localized: "Filter", comment: "Sidebar search field placeholder")
        filter.delegate = self
        filter.sendsSearchStringImmediately = true
        filter.controlSize = .large

        let top = NSStackView(views: [filter])
        top.edgeInsets = NSEdgeInsets(top: 6, left: 10, bottom: 6, right: 10)

        let header = makeHeader()

        let account = GitHubAccountFooter { [weak self] in self?.repo }
        let stack = NSStackView(views: [header, top, scroll, account])
        stack.orientation = .vertical
        stack.spacing = 0
        stack.alignment = .leading
        for v in [header, top, scroll, account] { v.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true }
        stack.translatesAutoresizingMaskIntoConstraints = false
        // The window uses fullSizeContentView: pin below the titlebar/toolbar via the safe area.
        view = NSView()
        view.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
            stack.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            stack.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: view.trailingAnchor),
        ])

        let nc = NotificationCenter.default
        nc.addObserver(self, selector: #selector(updateHeader), name: .repoListDidChange, object: nil)
        nc.addObserver(self, selector: #selector(repoStateChanged(_:)), name: .repoDidChange, object: nil)
        nc.addObserver(self, selector: #selector(worktreeStatusChanged), name: .worktreeStatusDidChange, object: nil)
        updateHeader()
        rebuild()
        loadSnapshot()
    }

    /// Compact repo identity at the top: project icon + name, owner/name or abbreviated path underneath.
    private func makeHeader() -> NSView {
        headerIcon.imageAlignment = .alignCenter
        headerIcon.imageScaling = .scaleNone
        headerIcon.symbolConfiguration = .init(pointSize: 18, weight: .regular)
        headerName.font = .systemFont(ofSize: NSFont.systemFontSize, weight: .semibold)
        headerName.lineBreakMode = .byTruncatingTail
        headerDetail.font = .systemFont(ofSize: 11)
        headerDetail.textColor = .secondaryLabelColor
        headerDetail.lineBreakMode = .byTruncatingMiddle
        headerLock.image = NSImage(systemSymbolName: "lock.fill", accessibilityDescription: String(localized: "Private", comment: "Accessibility label for the private-repository lock"))
        headerLock.symbolConfiguration = .init(scale: .small)
        headerLock.contentTintColor = .tertiaryLabelColor
        for l in [headerName, headerDetail] { l.setContentCompressionResistancePriority(.defaultLow, for: .horizontal) }
        headerChevron.image = NSImage(systemSymbolName: "chevron.down", accessibilityDescription: nil)
        headerChevron.symbolConfiguration = .init(pointSize: 10, weight: .semibold)
        headerChevron.contentTintColor = .secondaryLabelColor
        headerChevron.setContentHuggingPriority(.required, for: .horizontal)
        headerChevron.setContentCompressionResistancePriority(.required, for: .horizontal)
        let text = NSStackView(views: [headerName, headerDetail])
        text.orientation = .vertical
        text.alignment = .leading
        text.spacing = 1
        text.setContentHuggingPriority(.init(1), for: .horizontal)   // text takes the slack: lock and chevron sit at the trailing edge
        let row = headerRow
        row.setViews([headerIcon, text, headerLock, headerChevron], in: .leading)
        row.distribution = .fill
        row.menu = headerMenu
        headerMenu.delegate = self
        row.orientation = .horizontal
        row.alignment = .centerY
        row.spacing = 6
        row.setCustomSpacing(8, after: headerIcon)
        row.edgeInsets = NSEdgeInsets(top: 8, left: 16, bottom: 2, right: 14)
        headerIcon.widthAnchor.constraint(equalToConstant: 24).isActive = true
        // The whole header is the repo switcher button (right-click keeps the Show in Finder / Open in… menu).
        row.addGestureRecognizer(NSClickGestureRecognizer(target: self, action: #selector(showSwitcher)))
        row.setAccessibilityRole(.popUpButton)
        row.setAccessibilityLabel(String(localized: "Current Repository", comment: "Accessibility label of the sidebar header (repository switcher)"))
        row.setAccessibilityIdentifier("sidebar.header")
        return row
    }

    @objc private func updateHeader() {
        guard let repo else { return }
        headerIcon.image = repo.projectType.icon(side: 20)
        headerIcon.contentTintColor = .secondaryLabelColor   // tints only the folder symbol of an unknown type
        headerIcon.toolTip = repo.projectType.title
        if let parent = RepoStore.shared.repos.first(where: { $0.id == repo.worktreeOf }) {   // worktree: branch + "Worktree of <repo>"
            headerName.stringValue = currentWorktreeLabel() ?? repo.name
            headerDetail.stringValue = String(localized: "Worktree of \(parent.name)", comment: "Sidebar header secondary line of a worktree; the argument is the main repository's name")
        } else {
            headerName.stringValue = repo.name
            headerDetail.stringValue = repo.githubSlug ?? (repo.path as NSString).abbreviatingWithTildeInPath
        }
        headerLock.isHidden = repo.isPrivate != true
        headerRow.toolTip = String(localized: "Switch Repository", comment: "Tooltip of the sidebar header (repository switcher)")
        view.toolTip = repo.path
    }

    /// Branch (or `detached @ sha`) of this window's worktree, from the latest snapshot.
    private func currentWorktreeLabel() -> String? {
        guard let repo, let snap = snapshot else { return nil }
        if let b = snap.current?.name { return b }
        return snap.worktrees.first { WorktreeActions.same($0.path, repo.path) }.map(WorktreeText.title)
    }

    @objc func showSwitcher() { RepoSwitcherController.toggle(relativeTo: headerRow, host: view.window) }

    @objc private func worktreeStatusChanged() {
        guard let wt = roots.first(where: { $0.key == "sec.worktrees" }) else { return }
        rebuilding = true   // reloading rows must not look like selection/expansion changes
        for n in wt.children { outline.reloadItem(n) }
        rebuilding = false
    }

    override func viewDidAppear() {
        super.viewDidAppear()
        view.window?.makeFirstResponder(outline)   // don't start with focus (and a focus ring) in the filter field
    }

    // MARK: Reloading

    @objc private func repoStateChanged(_ n: Notification) {
        // Own repo, or any worktree listed here (a commit in another worktree's tab changes this sidebar's rows).
        guard let path = n.object as? String, path == repo?.path || snapshot?.worktrees.contains(where: { $0.path == path }) == true else { return }
        debounce?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.loadSnapshot() }
        debounce = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25, execute: work)
    }

    private func loadSnapshot() {
        loadGeneration += 1
        let gen = loadGeneration
        guard let repo else { return }
        Task {
            let snap = await SidebarSnapshot.load(repo)
            guard gen == loadGeneration else { return }
            if snap.worktrees.count > 1 { WorktreeStatusCache.shared.load(snap.worktrees, repo: repo) }   // throttled, cached
            guard snap != snapshot else { return }   // unchanged
            snapshot = snap
            rebuild()
            updateHeader()
        }
    }

    /// Rebuilds the tree, keeping expansion (persisted) and selection (by key). Selection callbacks are muted meanwhile.
    private func rebuild(select key: String? = nil) {
        let previous = key ?? (outline.item(atRow: outline.selectedRow) as? SidebarNode)?.key
        let q = filter.stringValue.trimmingCharacters(in: .whitespaces)
        let nodes = snapshot?.nodes() ?? []
        roots = q.isEmpty ? nodes : nodes.compactMap { $0.filtered(q) }
        index = [:]
        func walk(_ nodes: [SidebarNode]) { for n in nodes { index[n.key] = n; walk(n.children) } }
        walk(roots)
        rebuilding = true
        outline.animatesDisclosure = false   // restoring expansion on reload stays instant
        defer { rebuilding = false; outline.animatesDisclosure = true }
        outline.reloadData()
        func expand(_ nodes: [SidebarNode]) {
            for n in nodes where n.isExpandable && !isCollapsed(n) { outline.expandItem(n); expand(n.children) }
        }
        expand(roots)
        let target = previous.flatMap { index[$0] }
        let row = target.map { outline.row(forItem: $0) } ?? -1
        if row >= 0 { outline.selectRowIndexes([row], byExtendingSelection: false) } else { outline.deselectAll(nil) }
    }

    func controlTextDidChange(_ obj: Notification) { rebuild() }

    // MARK: Data source

    func outlineView(_ o: NSOutlineView, numberOfChildrenOfItem item: Any?) -> Int {
        (item as? SidebarNode)?.children.count ?? roots.count
    }

    func outlineView(_ o: NSOutlineView, child index: Int, ofItem item: Any?) -> Any {
        (item as? SidebarNode)?.children[index] ?? roots[index]
    }

    /// Worktree rows are two lines (branch over folder name); everything else keeps the standard height.
    func outlineView(_ o: NSOutlineView, heightOfRowByItem item: Any) -> CGFloat {
        if case .worktree = (item as? SidebarNode)?.kind { return 36 }
        return o.rowHeight
    }

    func outlineView(_ o: NSOutlineView, isItemExpandable item: Any) -> Bool { (item as? SidebarNode)?.isExpandable ?? false }
    /// Section headers are ordinary expandable rows (not source-list group rows) so their disclosure arrow is always
    /// visible on the left instead of appearing only on hover.
    func outlineView(_ o: NSOutlineView, isGroupItem item: Any) -> Bool { false }

    func outlineView(_ o: NSOutlineView, shouldSelectItem item: Any) -> Bool {
        switch (item as? SidebarNode)?.kind {
        case .localBranch, .remoteBranch, .tag, .stash, .worktree, .submodule, .subtree: true
        default: false
        }
    }

    func outlineViewItemDidExpand(_ n: Notification) { setCollapsed(false, n) }
    func outlineViewItemDidCollapse(_ n: Notification) { setCollapsed(true, n) }

    private func setCollapsed(_ flag: Bool, _ n: Notification) {
        guard !rebuilding, let node = n.userInfo?["NSObject"] as? SidebarNode else { return }
        if flag { collapsed.insert(node.key); expanded.remove(node.key) } else { collapsed.remove(node.key); expanded.insert(node.key) }
        UserDefaults.standard.set(Array(collapsed), forKey: "SidebarCollapsed")
        UserDefaults.standard.set(Array(expanded), forKey: "SidebarExpanded")
    }

    // MARK: Cells

    func outlineView(_ o: NSOutlineView, viewFor tableColumn: NSTableColumn?, item: Any) -> NSView? {
        guard let node = item as? SidebarNode else { return nil }
        switch node.kind {
        case .section(let s):
            let cell = makeCell(symbol: s.symbol.name, tint: s.symbol.tint, title: s.title, font: .systemFont(ofSize: 11, weight: .semibold),
                                color: .secondaryLabelColor, iconWidth: 16)
            if node.refCount > 0 { addTrailing(cell, plain: "\(node.refCount)") }
            return cell
        case .localBranch(let b):
            let cell = makeCell(symbol: b.isCurrent ? "checkmark.circle.fill" : "arrow.triangle.branch",
                                tint: b.isCurrent ? .controlAccentColor : .systemGreen, title: SidebarNode.leafName(b.name),
                                font: b.isCurrent ? .systemFont(ofSize: NSFont.systemFontSize, weight: .semibold) : nil)
            if let counts = Self.syncCounts(b) { addTrailing(cell, attributed: counts) }
            cell.toolTip = b.upstreamGone ? String(localized: "\(b.name) — upstream is gone", comment: "Branch tooltip") : b.upstream.map { "\(b.name) → \($0)" } ?? b.name
            return cell
        case .remoteGroup(let name):
            let cell = makeCell(symbol: "cloud", tint: .systemPurple, title: name)
            addTrailing(cell, plain: "\(node.children.count)")   // direct children, shown even at 1 for a consistent column
            return cell
        case .folder(let name, let remote):
            let cell = makeCell(symbol: "folder", tint: remote ? .systemPurple : .systemGreen, title: name)
            addTrailing(cell, plain: "\(node.children.count)")
            return cell
        case .remoteBranch(let b):
            let cell = makeCell(symbol: "arrow.triangle.branch", tint: .systemPurple, title: SidebarNode.leafName(b.name))
            cell.toolTip = b.name
            return cell
        case .tag(let name):
            return makeCell(symbol: "tag", tint: .systemOrange, title: name)
        case .stash(let st):
            let cell = makeCell(symbol: "archivebox", tint: .systemTeal, title: SidebarSnapshot.stashTitle(st.message))
            cell.toolTip = String(localized: "\(st.message) — right-click for stash actions", comment: "Stash row tooltip; the argument is the stash message")
            return cell
        case .worktree(let w):
            return worktreeCell(w)
        case .submodule(let m):
            let ready = m.state != .uninitialized
            let cell = makeCell(symbol: m.state == .conflicted ? "exclamationmark.triangle.fill" : "shippingbox",
                                tint: m.state == .conflicted ? .systemRed : ready ? .systemBrown : .tertiaryLabelColor, title: m.path,
                                color: ready ? .labelColor : .secondaryLabelColor)
            if m.state == .modified { addTrailing(cell, attributed: NSAttributedString(string: "●", attributes: [.font: NSFont.systemFont(ofSize: 9), .foregroundColor: NSColor.systemOrange])) }
            cell.toolTip = "\(m.path) — \(SubmoduleActions.stateText(m))"
            return cell
        case .subtree(let s):
            let cell = makeCell(symbol: "tree", tint: .systemMint, title: s.prefix)
            cell.toolTip = "\(s.url) (\(s.ref))"
            return cell
        case .placeholder(let text):
            let cell = NSTableCellView()
            let label = NSTextField(labelWithString: text)
            label.textColor = .tertiaryLabelColor
            label.translatesAutoresizingMaskIntoConstraints = false
            cell.addSubview(label)
            NSLayoutConstraint.activate([   // lines up with sibling titles (icon slot 2 + 20 + 6pt gap)
                label.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 28),
                label.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
                label.trailingAnchor.constraint(lessThanOrEqualTo: cell.trailingAnchor, constant: -4),
            ])
            return cell
        }
    }

    /// Icon (fixed width so titles align) + 6pt gap + tail-truncated title, vertically centred.
    func makeCell(symbol: String, tint: NSColor, title: String, font: NSFont? = nil, color: NSColor = .labelColor, iconWidth: CGFloat = 20) -> NSTableCellView {
        let cell = SidebarCell()
        let icon = NSImageView(image: NSImage(systemSymbolName: symbol, accessibilityDescription: nil) ?? NSImage())
        icon.contentTintColor = tint
        icon.imageAlignment = .alignCenter
        icon.imageScaling = .scaleNone   // one symbol size for every row; the view only provides the fixed-width slot
        icon.symbolConfiguration = .init(pointSize: iconWidth < 20 ? 11 : 13, weight: .regular)
        let name = NSTextField(labelWithString: title)
        name.lineBreakMode = .byTruncatingTail
        name.textColor = color
        if let font { name.font = font }
        name.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        for v in [icon, name] { v.translatesAutoresizingMaskIntoConstraints = false; cell.addSubview(v) }
        cell.imageView = icon
        cell.textField = name
        NSLayoutConstraint.activate([
            icon.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 2),
            icon.widthAnchor.constraint(equalToConstant: iconWidth),
            icon.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
            name.leadingAnchor.constraint(equalTo: icon.trailingAnchor, constant: 6),
            name.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
            name.trailingAnchor.constraint(lessThanOrEqualTo: cell.trailingAnchor, constant: -4),
        ])
        return cell
    }

    /// One shared right edge for every trailing accessory (counts, ahead/behind, badges); matches the group rows.
    static let groupCell = NSUserInterfaceItemIdentifier("group")
    // Group rows and item rows are inset differently by the source list; these make both end at the same edge (~18pt from the sidebar edge, 8pt inside the selection highlight).
    static let groupInset: CGFloat = 15
    static let rowInset: CGFloat = 1

    private func addTrailing(_ cell: NSTableCellView, plain: String) {
        let l = NSTextField(labelWithString: plain)
        l.font = .monospacedDigitSystemFont(ofSize: 11, weight: .regular)
        l.textColor = .secondaryLabelColor
        l.lineBreakMode = .byTruncatingTail
        addTrailing(cell, view: l)
    }

    private func addTrailing(_ cell: NSTableCellView, attributed: NSAttributedString) {
        let l = NSTextField(labelWithAttributedString: attributed)
        (cell as? SidebarCell)?.whitenWhenSelected(l)
        addTrailing(cell, view: l)
    }

    private func addTrailing(_ cell: NSTableCellView, view: NSView) {
        view.translatesAutoresizingMaskIntoConstraints = false
        view.setContentCompressionResistancePriority(.defaultHigh, for: .horizontal)
        cell.addSubview(view)
        guard let name = cell.textField else { return }
        NSLayoutConstraint.activate([
            view.trailingAnchor.constraint(equalTo: cell.trailingAnchor, constant: -(cell.identifier == Self.groupCell ? Self.groupInset : Self.rowInset)),
            view.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
            name.trailingAnchor.constraint(lessThanOrEqualTo: view.leadingAnchor, constant: -6),
        ])
    }

    /// Small "↓behind ↑ahead" in the sync colours (pull blue, push orange).
    private static func syncCounts(_ b: Branch) -> NSAttributedString? {
        guard b.ahead > 0 || b.behind > 0 else { return nil }
        let font = NSFont.monospacedDigitSystemFont(ofSize: 10, weight: .medium)
        let out = NSMutableAttributedString()
        if b.behind > 0 { out.append(NSAttributedString(string: "↓\u{2009}\(b.behind)", attributes: [.font: font, .foregroundColor: NSColor.systemBlue])) }
        if b.ahead > 0 {
            if out.length > 0 { out.append(NSAttributedString(string: " ", attributes: [.font: font])) }
            out.append(NSAttributedString(string: "↑\u{2009}\(b.ahead)", attributes: [.font: font, .foregroundColor: NSColor.systemOrange]))
        }
        return out
    }

    // MARK: Selection and clicks

    func outlineViewSelectionDidChange(_ notification: Notification) {
        guard !rebuilding, let node = outline.item(atRow: outline.selectedRow) as? SidebarNode else { return }
        switch node.kind {
        case .localBranch, .remoteBranch, .tag:
            // Keyboard (arrow) selection navigates like a click, debounced so holding an arrow key doesn't flood the Graph.
            navigateWork?.cancel()
            let work = DispatchWorkItem { [weak self] in self?.navigate(to: node) }
            navigateWork = work
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.15, execute: work)
        default: break
        }
    }

    var clickedNode: SidebarNode? { outline.clickedRow >= 0 ? outline.item(atRow: outline.clickedRow) as? SidebarNode : nil }

    /// Show a ref's tip commit in the Graph.
    private func navigate(to node: SidebarNode) {
        guard let repo else { return }
        switch node.kind {
        case .localBranch(let b), .remoteBranch(let b): showInGraph(sha: b.sha, repo: repo)
        case .tag(let name):
            Task {
                guard let sha = try? await repo.git.run("rev-parse", "\(name)^{commit}").trimmingCharacters(in: .whitespacesAndNewlines) else { return }
                showInGraph(sha: sha, repo: repo)
            }
        default: break
        }
    }

    /// Single click: refs navigate (also when the row was already selected); a stash opens the Changes tab.
    @objc private func clicked() {
        guard let node = clickedNode else { return }
        if case .stash = node.kind, let wc = view.window?.windowController as? MainWindowController { wc.select(.changes); return }
        navigate(to: node)
    }

    /// Double click checks a branch out (SourceTree convention); `switchTo` handles remote branches and dirty trees.
    @objc private func doubleClicked() {
        guard let node = clickedNode, let repo else { return }
        switch node.kind {
        case .localBranch(let b), .remoteBranch(let b): Task { await BranchActions.switchTo(b, repo: repo, window: view.window) }
        case .worktree(let w) where !WorktreeActions.same(w.path, repo.path): Task { await BranchActions.openWorktree(w, window: view.window) }
        case .submodule(let m): Task { await SubmoduleActions.open(m, repo: repo, window: view.window) }
        default: break
        }
    }

    private func showInGraph(sha: String, repo: Repo) {
        guard let wc = view.window?.windowController as? MainWindowController else { return }
        wc.select(.graph)
        (wc.tabs.tabViewItems[MainTab.graph.rawValue].viewController as? GraphViewController)?.reveal(sha: sha)
    }
}

/// Coloured trailing marks (sync counts, modified dot, merged check) turn white on the accent selection, where blue/orange/green would clash.
final class SidebarCell: NSTableCellView {
    private var accents: [(normal: () -> Void, white: () -> Void)] = []

    func whitenWhenSelected(_ label: NSTextField) {
        let original = label.attributedStringValue
        let white = NSMutableAttributedString(attributedString: original)
        white.addAttribute(.foregroundColor, value: NSColor.alternateSelectedControlTextColor, range: NSRange(location: 0, length: white.length))
        accents.append((normal: { label.attributedStringValue = original }, white: { label.attributedStringValue = white }))
    }

    func whitenWhenSelected(_ image: NSImageView) {
        let original = image.contentTintColor
        accents.append((normal: { image.contentTintColor = original }, white: { image.contentTintColor = .alternateSelectedControlTextColor }))
    }

    override var backgroundStyle: NSView.BackgroundStyle {
        didSet { for a in accents { backgroundStyle == .emphasized ? a.white() : a.normal() } }
    }
}
