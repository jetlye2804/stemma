import AppKit

enum MainTab: Int, CaseIterable {
    case changes, history, graph, issues, pullRequests

    var title: String {
        switch self {
        case .changes: String(localized: "Changes", comment: "Main tab title")
        case .history: String(localized: "History", comment: "Main tab title")
        case .graph: String(localized: "Graph", comment: "Main tab title")
        case .issues: String(localized: "Issues", comment: "Main tab title")
        case .pullRequests: String(localized: "Pull Requests", comment: "Main tab title")
        }
    }

    var symbol: String {
        switch self {
        case .changes: "square.and.pencil"
        case .history: "clock.arrow.circlepath"
        case .graph: "point.3.connected.trianglepath.dotted"
        case .issues: "smallcircle.filled.circle"
        case .pullRequests: "arrow.triangle.pull"
        }
    }

    func makeViewController() -> NSViewController {
        switch self {
        case .changes: ChangesViewController()
        case .history: HistoryViewController()
        case .graph: GraphViewController()
        case .issues: IssuesViewController()
        case .pullRequests: PullRequestsViewController()
        }
    }
}

/// One main window = one repo, shown as a native window tab: repo sidebar | tab content, with a glass toolbar.
/// Feature modules add menu actions (`push:`, `newBranch:`…) in `extension MainWindowController` files.
final class MainWindowController: NSWindowController, NSWindowDelegate, NSToolbarDelegate {
    let tabs = NSTabViewController()
    private var tabPicker: NSToolbarItemGroup?
    private let repoID: UUID
    private let initialRepo: Repo

    /// The repo this window shows (fresh from `RepoStore` so late metadata such as the GitHub slug is picked up).
    var repo: Repo? { RepoStore.shared.repos.first { $0.id == repoID } ?? initialRepo }
    /// The commit last selected in History or Graph; the other view selects it too when shown (per tab).
    var focusedCommitSHA: String?

    /// The repo of the main window that owns `window` (or the sheet's parent); falls back to the key window's repo.
    static func repo(in window: NSWindow?) -> Repo? {
        var w = window
        while let parent = w?.sheetParent { w = parent }
        return (w?.windowController as? MainWindowController)?.repo ?? AppState.repo
    }

    var selectedTab: MainTab { MainTab(rawValue: tabs.selectedTabViewItemIndex) ?? .changes }

    init(repo: Repo, tab: MainTab = .changes) {
        repoID = repo.id
        initialRepo = repo
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1200, height: 760),
                              styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                              backing: .buffered, defer: false)
        window.title = repo.name
        window.tab.toolTip = repo.path
        window.minSize = NSSize(width: 820, height: 500)
        window.toolbarStyle = .unified
        window.titleVisibility = .hidden   // toolbar carries repo/branch context, like GitHub Desktop
        window.tabbingMode = .preferred
        window.tabbingIdentifier = "Stemma.main"
        super.init(window: window)
        window.delegate = self

        tabs.tabStyle = .unspecified
        for tab in MainTab.allCases {
            let vc = tab.makeViewController()
            (vc as? RepoViewController)?.mainWindow = self
            let item = NSTabViewItem(viewController: vc)
            item.label = tab.title
            tabs.addTabViewItem(item)
        }
        tabs.selectedTabViewItemIndex = tab.rawValue

        let split = NSSplitViewController()
        let sidebar = NSSplitViewItem(sidebarWithViewController: SidebarViewController(owner: self))
        sidebar.minimumThickness = 220
        sidebar.maximumThickness = 360
        split.addSplitViewItem(sidebar)
        split.addSplitViewItem(NSSplitViewItem(viewController: tabs))
        split.splitView.autosaveName = "MainSplit"
        window.contentViewController = split   // note: resizes the window to the content's fitting size
        window.setContentSize(NSSize(width: 1200, height: 760))
        window.center()

        let toolbar = NSToolbar(identifier: "MainToolbar")
        toolbar.delegate = self
        toolbar.displayMode = .iconOnly
        window.toolbar = toolbar

        NotificationCenter.default.addObserver(self, selector: #selector(repoChanged(_:)), name: .repoDidChange, object: nil)
        watchLensDrags()
        updateTitle()
    }

    required init?(coder: NSCoder) { fatalError() }

    private var lastRefresh = Date()

    @objc private func repoChanged(_ n: Notification) {
        if (n.object as? String) == repo?.path { lastRefresh = Date(); updateTitle(); refreshChangesBadge() }
    }

    private var badgeTask: Task<Void, Never>?
    private var changesCount = 0

    /// Uncommitted-changes count on the Changes toolbar icon (like GitHub Desktop's "Changes 2").
    private func refreshChangesBadge() {
        guard let repo else { return }
        badgeTask?.cancel()
        badgeTask = Task { [weak self] in
            var count = (try? await repo.git.status().files.count) ?? 0
            #if DEBUG
            if let n = UserDefaults.standard.string(forKey: "snapshotChanges").flatMap(Int.init) { count = n }   // -snapshotChanges 150
            #endif
            guard !Task.isCancelled, let self, let item = tabPicker?.subitems.first else { return }
            // Toolbar-group subitems don't draw NSItemBadge, so the count is part of the icon itself.
            changesCount = count
            refreshTabIcons()
            item.toolTip = count > 0
                ? String(localized: "Changes — \(count) uncommitted files (⌘1)", comment: "Toolbar tooltip with number of changed files")
                : String(localized: "Changes (⌘1)", comment: "Toolbar tooltip")
        }
    }

    /// Active tab icon in the accent colour (like an iOS tab bar); the others stay template so the toolbar tints them.
    private func refreshTabIcons() {
        guard let group = tabPicker else { return }
        // While the glass lens is dragged, the accent colour follows the lens and not the selection (see "Lens tint" below).
        var lens: (lo: CGFloat, hi: CGFloat, segment: CGFloat, height: CGFloat)?
        if let d = lensDrag, let x = lensX, let c = tabControl, c.bounds.width > 0 {
            let seg = c.bounds.width / CGFloat(MainTab.allCases.count)
            // Measured on macOS 27: the lens starts centred on the pressed tab and then moves by the drag distance (it keeps the
            // offset of the press point), it stops at the first and the last tab, and it is 1.25 times the size of a tab while lifted.
            let mid = min(max(d.startMid + x - d.downX, seg / 2), c.bounds.width - seg / 2)
            let half = seg * Self.lensScale / 2 - 1.5   // 1.5 pt in from the rim, where the glass bends the picture
            lens = (mid - half, mid + half, seg, c.bounds.height * Self.lensScale - 3)
        }
        for (i, (item, tab)) in zip(group.subitems, MainTab.allCases).enumerated() {
            let badge = tab == .changes ? changesCount : nil
            let under = lens.map { (lo: $0.lo - CGFloat(i) * $0.segment, hi: $0.hi - CGFloat(i) * $0.segment, segment: $0.segment, height: $0.height) }
            let active = lens == nil && tab.rawValue == group.selectedIndex
            let key = "\(active)|\(badge ?? -1)|\(under.map { "\(Int(($0.lo * 2).rounded()))" } ?? "-")"   // half-point steps
            if i < tabIconKeys.count, tabIconKeys[i] == key { continue }   // unchanged: a new image would only make the toolbar redraw
            if i < tabIconKeys.count { tabIconKeys[i] = key } else { tabIconKeys.append(key) }
            let icon = NSImage(systemSymbolName: tab.symbol, accessibilityDescription: tab.title)!.withSymbolConfiguration(.init(pointSize: 17, weight: .regular))!
            item.image = Self.tabIcon(icon, active: active, badge: badge, lens: under)
        }
    }
    private var tabIconKeys: [String] = []

    // MARK: Lens tint

    /// The icon under the glass lens takes the accent colour while the lens is dragged, like an iOS tab bar. AppKit moves the lens
    /// but does not say where it is, and its drag is a tracking loop that event monitors do not see. So a mouse-down on the tab
    /// control starts a timer that reads the pointer position until the button is up.
    private var lensX: CGFloat?   // pointer x in the tab control's coordinates, while the lens is dragged
    private var lensDrag: (downX: CGFloat, startMid: CGFloat)?   // where the press was, and the centre of the pressed tab
    private static let lensScale: CGFloat = 1.25
    private var lensTimer: Timer?
    private var lensMonitor: Any?

    /// The control AppKit builds for the tab toolbar group (nil when the item is in the overflow menu).
    var tabControl: NSSegmentedControl? {
        func find(_ v: NSView) -> NSSegmentedControl? {
            if let c = v as? NSSegmentedControl, c.segmentCount == MainTab.allCases.count { return c }
            for sub in v.subviews { if let c = find(sub) { return c } }
            return nil
        }
        return window?.contentView?.superview.flatMap(find)
    }

    private func watchLensDrags() {
        guard #available(macOS 27.0, *) else { return }   // only the macOS 27 tab group has a glass lens to follow
        lensMonitor = NSEvent.addLocalMonitorForEvents(matching: .leftMouseDown) { [weak self] e in
            if let self, e.window === window, let c = tabControl, c.bounds.contains(c.convert(e.locationInWindow, from: nil)) {
                let x = c.convert(e.locationInWindow, from: nil).x, seg = c.bounds.width / CGFloat(MainTab.allCases.count)
                lensDrag = (x, (min(max((x / seg).rounded(.down), 0), CGFloat(MainTab.allCases.count - 1)) + 0.5) * seg)
                lensTimer?.invalidate()
                let t = Timer(timeInterval: 1.0 / 60, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.lensTick() } }
                RunLoop.main.add(t, forMode: .common)   // .common: it must also fire inside the control's tracking loop
                lensTimer = t
            }
            return e
        }
    }

    private func lensTick() {
        guard NSEvent.pressedMouseButtons & 1 == 1, let c = tabControl, let w = window else {
            lensTimer?.invalidate(); lensTimer = nil; lensDrag = nil
            if lensX != nil { lensX = nil; refreshTabIcons() }
            return
        }
        let x = c.convert(w.convertPoint(fromScreen: NSEvent.mouseLocation), from: nil).x
        if lensX.map({ abs($0 - x) >= 0.5 }) ?? true { lensX = x; refreshTabIcons() }
    }

    /// Accent colour of the active tab icon, for the appearance that is drawing. Dark mode mixes in white: the plain accent
    /// on the grey selection pill measured a contrast of 1.6 to 1 (1.1 to 1 in an inactive window), and the mix gives about 3 to 1.
    static func tabAccent() -> NSColor {
        let accent = NSColor.controlAccentColor
        guard NSAppearance.currentDrawing().bestMatch(from: [.aqua, .darkAqua]) == .darkAqua else { return accent }
        return accent.usingColorSpace(.sRGB)?.blended(withFraction: 0.5, of: .white) ?? accent
    }

    /// `lens` (only while the glass lens is dragged) is the x range the lens covers, measured from the leading edge of this
    /// icon's segment: the part of the glyph inside it is drawn in the accent colour.
    /// Redraws `image` as a plain bitmap-backed image: accent-coloured when active, template otherwise. Both states go through
    /// here because the toolbar draws a symbol image larger than the same glyph redrawn, which made the active icon look smaller.
    /// `badge` (Changes tab only) > 0 adds a red count pill (max "99+") that hangs off the glyph's top-right corner. A template image can't keep
    /// the red, so a badged icon draws its glyph in labelColor itself.
    static func tabIcon(_ image: NSImage, active: Bool, badge: Int? = nil, lens: (lo: CGFloat, hi: CGFloat, segment: CGFloat, height: CGFloat)? = nil) -> NSImage {
        let font = NSFont.monospacedDigitSystemFont(ofSize: 9, weight: .bold)
        func pillSize(_ s: String) -> NSSize { NSSize(width: max(13, ceil((s as NSString).size(withAttributes: [.font: font]).width) + 7), height: 13) }
        let count = badge ?? 0
        let text = count > 99 ? "99+" : "\(count)"
        let textSize = (text as NSString).size(withAttributes: [.font: font])
        let pill = count > 0 ? pillSize(text) : .zero
        let overlap: CGFloat = 6   // how far the pill reaches over the glyph
        // A badgeable icon (badge != nil) is always as wide as glyph + "99+" pill: the toolbar sizes all tab segments to the widest
        // icon, so a varying width would move every tab button whenever the count appears or changes.
        // Same height as the glyph so the toolbar doesn't scale it down.
        let size = badge == nil ? image.size : NSSize(width: image.size.width + pillSize("99+").width - overlap, height: image.size.height)
        // Glyph + pill centred together, so a glyph without a badge sits in the middle of its segment.
        let glyphX = ((size.width - image.size.width - max(0, pill.width - overlap)) / 2).rounded()
        // The icon sits centred in its segment: the lens range in this image's own coordinates, or nil when the lens does not touch it.
        // The lens is a capsule, vertically centred on the icon; only the part of it that crosses this image matters.
        let tinted: NSRect? = lens.flatMap { l in
            let origin = (l.segment - size.width) / 2
            let r = NSRect(x: l.lo - origin, y: (size.height - l.height) / 2, width: l.hi - l.lo, height: l.height)
            return r.maxX > 0 && r.minX < size.width ? r : nil
        }
        let out = NSImage(size: size, flipped: false) { rect in
            image.draw(in: NSRect(origin: NSPoint(x: glyphX, y: 0), size: image.size))
            if active || count > 0 || tinted != nil {
                let accent = Self.tabAccent()
                (active ? accent : NSColor.labelColor).set()
                rect.fill(using: .sourceAtop)
                if let tinted {
                    accent.set()
                    NSGraphicsContext.current?.compositingOperation = .sourceAtop
                    NSBezierPath(roundedRect: tinted, xRadius: tinted.height / 2, yRadius: tinted.height / 2).fill()
                    NSGraphicsContext.current?.compositingOperation = .sourceOver
                }
            }
            guard count > 0 else { return true }
            let r = NSRect(x: glyphX + image.size.width - overlap, y: size.height - pill.height, width: pill.width, height: pill.height)
            let ctx = NSGraphicsContext.current
            ctx?.compositingOperation = .destinationOut   // clear a ring around the pill so it doesn't merge with the glyph
            NSBezierPath(roundedRect: r.insetBy(dx: -1.5, dy: -1.5), xRadius: 8, yRadius: 8).fill()
            ctx?.compositingOperation = .sourceOver
            NSColor.systemRed.setFill()
            NSBezierPath(roundedRect: r, xRadius: pill.height / 2, yRadius: pill.height / 2).fill()
            (text as NSString).draw(at: NSPoint(x: r.midX - textSize.width / 2, y: r.midY - textSize.height / 2),
                                    withAttributes: [.font: font, .foregroundColor: NSColor.white])
            return true
        }
        out.isTemplate = !active && count == 0 && tinted == nil
        out.accessibilityDescription = count > 0
            ? String(localized: "Changes, \(count) uncommitted files", comment: "Accessibility label for the Changes toolbar icon with a count")
            : image.accessibilityDescription
        return out
    }

    private func updateTitle() {
        guard let repo else { return }
        window?.title = repo.name
        Task {
            let branch = await repo.git.currentBranch()
            window?.subtitle = branch ?? String(localized: "Detached HEAD", comment: "Window subtitle when HEAD is not on a branch")
            await updateWorktreeTab(repo, branch: branch)
        }
    }

    /// Worktree tabs read "<main repo> · <branch>" (detached: short sha) with the worktree symbol; tooltip = path.
    private func updateWorktreeTab(_ repo: Repo, branch: String?) async {
        guard let window, let parent = RepoStore.shared.repos.first(where: { $0.id == repo.worktreeOf }) else { return }
        let label: String
        if let branch { label = branch }
        else { label = (try? await repo.git.run("rev-parse", "--short", "HEAD"))?.trimmingCharacters(in: .whitespacesAndNewlines) ?? String(localized: "Detached HEAD", comment: "Window subtitle when HEAD is not on a branch") }
        let title = "\(parent.name) · \(label)"
        window.title = title
        window.tab.toolTip = repo.path
        let attachment = NSTextAttachment()
        attachment.image = NSImage(systemSymbolName: "square.stack.3d.up", accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(paletteColors: [.systemIndigo]))   // worktree colour
        let text = NSMutableAttributedString(attachment: attachment)
        text.append(NSAttributedString(string: " " + title))
        window.tab.attributedTitle = text
    }

    // MARK: Window lifecycle

    func windowDidBecomeKey(_ notification: Notification) {
        AppState.repo = repo
        if -lastRefresh.timeIntervalSinceNow > 2 { repo?.notifyChanged() }   // a window tab brought to the front catches up
        Workspace.shared.becameKey(self)
    }

    /// The repo tab bar (and its + button) stays even with a single repo, so the layout doesn't shift when a second one opens.
    /// View ▸ Hide Tab Bar still hides it for the session.
    func showTabBar() {
        if window?.tabGroup?.isTabBarVisible == false { window?.toggleTabBar(nil) }
    }

    func windowDidMove(_ notification: Notification) { Workspace.shared.save() }
    func windowDidEndLiveResize(_ notification: Notification) { Workspace.shared.save() }

    func windowWillClose(_ notification: Notification) {
        lensTimer?.invalidate()
        if let lensMonitor { NSEvent.removeMonitor(lensMonitor) }
        lensMonitor = nil
        Workspace.shared.closed(self)
    }

    /// The tab bar's "+" button and ⌘T: pick a repository to open as a new tab.
    @objc override func newWindowForTab(_ sender: Any?) { WelcomeWindowController.shared.show() }

    // MARK: - Tabs

    func select(_ tab: MainTab) {
        tabs.selectedTabViewItemIndex = tab.rawValue
        tabPicker?.selectedIndex = tab.rawValue
        refreshTabIcons()
        Workspace.shared.save()
    }

    @objc func showTab(_ sender: Any?) {
        let tag = (sender as? NSMenuItem)?.tag ?? (sender as? NSToolbarItemGroup)?.selectedIndex ?? 0
        select(MainTab(rawValue: tag) ?? .changes)
    }

    // MARK: - Repository actions owned by the shell

    @objc func removeRepository(_ sender: Any?) {
        guard let repo, let window else { return }
        RepoRemoval.confirm(repo, window: window)   // closes this window via Workspace.close
    }

    /// Single validation point for every action implemented on this controller (including module extensions —
    /// modules must NOT add their own validateMenuItem). Repo actions need a selected repo; GitHub actions a GitHub repo.
    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        guard let action = item.action else { return true }
        if action == #selector(showTab(_:)) {
            item.state = item.tag == tabs.selectedTabViewItemIndex ? .on : .off
            return true
        }
        if Self.alwaysEnabled.contains(action) { return true }
        if Self.githubOnly.contains(action) { return repo?.githubSlug != nil }
        return repo != nil
    }

    private static let alwaysEnabled = Set(["cloneRepository:", "newRepository:", "addExistingRepository:"].map { Selector($0) })
    private static let githubOnly = Set(["viewOnGitHub:", "previewPullRequest:", "createPullRequest:"].map { Selector($0) })

    // MARK: - Toolbar

    static let branchItem = NSToolbarItem.Identifier("branch")
    static let syncItem = NSToolbarItem.Identifier("sync")
    static let tabsItem = NSToolbarItem.Identifier("tabs")
    static let openInItem = NSToolbarItem.Identifier("openIn")

    func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        // View switcher sits next to the branch/sync controls (left), Open In on the far right.
        [.toggleSidebar, .sidebarTrackingSeparator, Self.branchItem, .space, Self.syncItem, Self.tabsItem, .flexibleSpace, Self.openInItem]
    }

    func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        toolbarDefaultItemIdentifiers(toolbar)
    }

    func toolbar(_ toolbar: NSToolbar, itemForItemIdentifier id: NSToolbarItem.Identifier,
                 willBeInsertedIntoToolbar flag: Bool) -> NSToolbarItem? {
        switch id {
        case Self.tabsItem:
            let group = NSToolbarItemGroup(
                itemIdentifier: id,
                images: MainTab.allCases.map { NSImage(systemSymbolName: $0.symbol, accessibilityDescription: $0.title)! },
                selectionMode: .selectOne,
                labels: MainTab.allCases.map(\.title),
                target: self, action: #selector(showTab(_:)))
            group.controlRepresentation = .expanded
            if #available(macOS 27.0, *) { group.role = .tabs }   // Liquid Glass tab treatment (sliding/interactive selection); older systems show the plain group
            group.selectedIndex = tabs.selectedTabViewItemIndex
            for (sub, tab) in zip(group.subitems, MainTab.allCases) { sub.toolTip = String(localized: "\(tab.title) (⌘\(tab.rawValue + 1))", comment: "Tab toolbar tooltip; tab name and shortcut number") }
            group.visibilityPriority = .high   // primary navigation overflows last
            tabPicker = group
            refreshTabIcons()
            refreshChangesBadge()
            return group
        case Self.branchItem:
            return viewItem(id, BranchToolbarButton(controller: self), label: String(localized: "Current Branch", comment: "Window or toolbar title"))
        case Self.syncItem:
            return viewItem(id, SyncToolbarButton(controller: self), label: String(localized: "Sync", comment: "Window or toolbar title"))
        case Self.openInItem:
            return OpenInToolbarItem(controller: self)
        default:
            return nil
        }
    }

    private func viewItem(_ id: NSToolbarItem.Identifier, _ view: NSView, label: String) -> NSToolbarItem {
        let item = NSToolbarItem(itemIdentifier: id)
        item.view = view
        item.label = label
        return item
    }
}
