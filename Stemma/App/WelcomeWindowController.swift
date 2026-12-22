import AppKit

/// "Welcome to Stemma": app identity + Clone / Create / Add actions on the left, every saved repository on the
/// right (filterable). Shown at launch with nothing to restore, after the last tab closes, from Window › Welcome
/// (⇧⌘1) and from the tab bar's "+" / ⌘T. Opening a repo here opens it as a tab and closes this window.
final class WelcomeWindowController: NSWindowController {
    static let shared = WelcomeWindowController()

    private init() {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 760, height: 460),
                              styleMask: [.titled, .closable, .resizable, .fullSizeContentView],
                              backing: .buffered, defer: false)
        window.title = String(localized: "Welcome to Stemma", comment: "Welcome window title (Window menu item and accessibility title)")
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.isMovableByWindowBackground = true
        window.isReleasedWhenClosed = false
        window.tabbingMode = .disallowed
        window.standardWindowButton(.miniaturizeButton)?.isHidden = true
        window.standardWindowButton(.zoomButton)?.isHidden = true
        super.init(window: window)
        window.contentViewController = WelcomeViewController()
        window.contentMinSize = NSSize(width: 680, height: 420)
        if !window.setFrameUsingName("WelcomeWindow") {
            window.setContentSize(NSSize(width: 760, height: 460))
            window.center()
        }
        window.setFrameAutosaveName("WelcomeWindow")
    }

    required init?(coder: NSCoder) { fatalError() }

    func show() {
        guard let window else { return }
        (window.contentViewController as? WelcomeViewController)?.reload()
        NSApp.activate()
        window.makeKeyAndOrderFront(nil)
    }

    func closeIfVisible() { if window?.isVisible == true { window?.close() } }

    // The same menu actions as the main window, so File › Clone/New/Add work from here.
    @objc func cloneRepository(_ sender: Any?) { AddRepoFlow.clone(on: window) }
    @objc func newRepository(_ sender: Any?) { AddRepoFlow.create(on: window) }
    @objc func addExistingRepository(_ sender: Any?) { AddRepoFlow.addExisting(on: window) }
}

/// Icon + title row with hover highlight; keyboard accessible (Space / Return), 8pt icon–text gap.
private final class WelcomeActionRow: NSControl {
    private let icon = NSImageView()
    private let label = NSTextField(labelWithString: "")
    private var hovering = false { didSet { needsDisplay = true } }

    init(symbol: String, title: String, target: AnyObject, action: Selector) {
        super.init(frame: .zero)
        self.target = target
        self.action = action
        wantsLayer = true
        layer?.cornerRadius = 8
        focusRingType = .exterior
        icon.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
        icon.symbolConfiguration = .init(pointSize: 18, weight: .regular)
        icon.contentTintColor = .controlAccentColor
        icon.imageAlignment = .alignCenter
        icon.imageScaling = .scaleNone
        label.stringValue = title
        label.font = .systemFont(ofSize: 14)
        label.lineBreakMode = .byTruncatingTail
        for v in [icon, label] { v.translatesAutoresizingMaskIntoConstraints = false; addSubview(v) }
        NSLayoutConstraint.activate([
            heightAnchor.constraint(equalToConstant: 36),
            icon.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 10),
            icon.widthAnchor.constraint(equalToConstant: 26),
            icon.centerYAnchor.constraint(equalTo: centerYAnchor),
            label.leadingAnchor.constraint(equalTo: icon.trailingAnchor, constant: 8),
            label.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -10),
            label.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
        setAccessibilityRole(.button)
        setAccessibilityLabel(title)
    }

    required init?(coder: NSCoder) { fatalError() }

    override var acceptsFirstResponder: Bool { true }
    override var wantsUpdateLayer: Bool { true }

    override func updateLayer() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            layer?.backgroundColor = hovering ? NSColor.labelColor.withAlphaComponent(0.08).cgColor : nil
        }
    }

    override func drawFocusRingMask() { NSBezierPath(roundedRect: bounds, xRadius: 8, yRadius: 8).fill() }
    override var focusRingMaskBounds: NSRect { bounds }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self))
    }

    override func mouseEntered(with event: NSEvent) { hovering = true }
    override func mouseExited(with event: NSEvent) { hovering = false }

    override func mouseUp(with event: NSEvent) {
        if bounds.contains(convert(event.locationInWindow, from: nil)) { sendAction(action, to: target) }
    }

    override func keyDown(with event: NSEvent) {
        if [36, 76, 49].contains(event.keyCode) { sendAction(action, to: target) } else { super.keyDown(with: event) }
    }
}

/// Return opens the selected repository, like a double-click.
private final class WelcomeTable: NSTableView {
    override func keyDown(with event: NSEvent) {
        if [36, 76].contains(event.keyCode), selectedRow >= 0 { sendAction(doubleAction, to: target) } else { super.keyDown(with: event) }
    }
}

final class WelcomeViewController: NSViewController, NSTableViewDataSource, NSTableViewDelegate, NSSearchFieldDelegate, NSMenuDelegate {
    private let table = WelcomeTable()
    private let filter = NSSearchField()
    private let listArea = NSView()
    private var empty: EmptyStateView?
    private var shown: [Repo] = []

    override func loadView() {
        view = NSView()
        let left = makeLeftPane()
        let right = NSVisualEffectView()
        right.material = .sidebar
        right.blendingMode = .behindWindow
        right.state = .followsWindowActiveState
        for v in [left, right] { v.translatesAutoresizingMaskIntoConstraints = false; view.addSubview(v) }

        // Right pane: repository list with the filter field pinned at the bottom.
        table.style = .sourceList
        table.headerView = nil
        table.rowSizeStyle = .custom
        table.rowHeight = 44
        table.addTableColumn(NSTableColumn(identifier: .init("repo")))
        table.dataSource = self
        table.delegate = self
        table.target = self
        table.doubleAction = #selector(openClicked)
        let menu = NSMenu()
        menu.delegate = self
        table.menu = menu
        let scroll = NSScrollView()
        scroll.documentView = table
        scroll.hasVerticalScroller = true
        scroll.drawsBackground = false
        listArea.translatesAutoresizingMaskIntoConstraints = false
        scroll.translatesAutoresizingMaskIntoConstraints = false
        listArea.addSubview(scroll)

        filter.placeholderString = String(localized: "Filter Repositories", comment: "Welcome window search field placeholder")
        filter.controlSize = .large
        filter.delegate = self
        filter.sendsSearchStringImmediately = true
        filter.translatesAutoresizingMaskIntoConstraints = false

        right.addSubview(listArea)
        right.addSubview(filter)
        NSLayoutConstraint.activate([
            view.widthAnchor.constraint(greaterThanOrEqualToConstant: 680),
            view.heightAnchor.constraint(greaterThanOrEqualToConstant: 420),
            left.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            left.topAnchor.constraint(equalTo: view.topAnchor),
            left.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            left.trailingAnchor.constraint(equalTo: right.leadingAnchor),
            right.topAnchor.constraint(equalTo: view.topAnchor),
            right.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            right.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            right.widthAnchor.constraint(equalTo: view.widthAnchor, multiplier: 0.45),   // list grows with the window
            right.widthAnchor.constraint(greaterThanOrEqualToConstant: 320),
            listArea.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
            listArea.leadingAnchor.constraint(equalTo: right.leadingAnchor),
            listArea.trailingAnchor.constraint(equalTo: right.trailingAnchor),
            listArea.bottomAnchor.constraint(equalTo: filter.topAnchor, constant: -6),
            scroll.topAnchor.constraint(equalTo: listArea.topAnchor),
            scroll.leadingAnchor.constraint(equalTo: listArea.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: listArea.trailingAnchor),
            scroll.bottomAnchor.constraint(equalTo: listArea.bottomAnchor),
            filter.leadingAnchor.constraint(equalTo: right.leadingAnchor, constant: 10),
            filter.trailingAnchor.constraint(equalTo: right.trailingAnchor, constant: -10),
            filter.bottomAnchor.constraint(equalTo: right.bottomAnchor, constant: -10),
        ])
        NotificationCenter.default.addObserver(self, selector: #selector(reloadNotification), name: .repoListDidChange, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(branchesLoaded), name: .worktreeStatusDidChange, object: nil)
        reload()
    }

    override func viewDidAppear() {
        super.viewDidAppear()
        view.window?.makeFirstResponder(table)   // Return opens the first repo; no focus ring in the filter field
    }

    private func makeLeftPane() -> NSView {
        let pane = NSView()
        let icon = NSImageView(image: NSApp.applicationIconImage)
        icon.imageScaling = .scaleProportionallyUpOrDown
        icon.widthAnchor.constraint(equalToConstant: 128).isActive = true
        icon.heightAnchor.constraint(equalToConstant: 128).isActive = true
        let title = NSTextField(labelWithString: String(localized: "Stemma", comment: "App name on the Welcome window"))
        title.font = .systemFont(ofSize: 34, weight: .bold)
        let info = Bundle.main.infoDictionary
        let version = info?["CFBundleShortVersionString"] as? String ?? "1.0"
        let build = info?["CFBundleVersion"] as? String ?? "1"
        let versionLabel = NSTextField(labelWithString: String(localized: "Version \(version) (\(build))", comment: "Welcome window; app version and build number"))
        versionLabel.font = .systemFont(ofSize: 13)
        versionLabel.textColor = .secondaryLabelColor

        let rows = NSStackView(views: [
            WelcomeActionRow(symbol: "arrow.down.circle", title: String(localized: "Clone Repository…", comment: "Welcome window action"), target: self, action: #selector(clone)),
            WelcomeActionRow(symbol: "plus.square", title: String(localized: "Create New Repository…", comment: "Welcome window action"), target: self, action: #selector(create)),
            WelcomeActionRow(symbol: "folder.badge.plus", title: String(localized: "Add Existing Repository…", comment: "Welcome window action"), target: self, action: #selector(addExisting)),
        ])
        rows.orientation = .vertical
        rows.alignment = .leading
        rows.spacing = 2
        rows.arrangedSubviews.forEach { $0.widthAnchor.constraint(equalToConstant: 270).isActive = true }

        let column = NSStackView(views: [icon, title, versionLabel, rows])
        column.orientation = .vertical
        column.alignment = .centerX
        column.spacing = 4
        column.setCustomSpacing(12, after: icon)
        column.setCustomSpacing(28, after: versionLabel)
        column.translatesAutoresizingMaskIntoConstraints = false

        pane.addSubview(column)
        NSLayoutConstraint.activate([
            column.centerXAnchor.constraint(equalTo: pane.centerXAnchor),
            column.centerYAnchor.constraint(equalTo: pane.centerYAnchor),
        ])
        return pane
    }

    // MARK: Actions

    @objc private func clone() { AddRepoFlow.clone(on: view.window) }
    @objc private func create() { AddRepoFlow.create(on: view.window) }
    @objc private func addExisting() { AddRepoFlow.addExisting(on: view.window) }

    @objc private func openClicked() {
        guard table.clickedRow >= 0 || table.selectedRow >= 0 else { return }
        open(shown[table.clickedRow >= 0 ? table.clickedRow : table.selectedRow])
    }

    private func open(_ repo: Repo) {
        guard FileManager.default.fileExists(atPath: repo.path) else {
            guard let w = view.window else { return }
            Task {
                let r = await Alerts.ask(String(localized: "“\(repo.name)” can't be found", comment: "Alert title; repository name"),
                                         String(localized: "The folder no longer exists at \((repo.path as NSString).abbreviatingWithTildeInPath).", comment: "Alert text; folder path"),
                                         buttons: [String(localized: "Cancel", comment: "Alert button"), String(localized: "Remove from List", comment: "Alert button")], on: w)
                if r == 1 { RepoStore.shared.remove(repo) }
            }
            return
        }
        Workspace.shared.open(repo)
    }

    private func remove(_ repo: Repo) { RepoRemoval.confirm(repo, window: view.window) }

    override func cancelOperation(_ sender: Any?) { view.window?.close() }

    // MARK: List

    @objc private func reloadNotification() { reload() }

    /// Worktree branch names arrived: redraw rows (no re-sort, no new git calls).
    @objc private func branchesLoaded() {
        let row = table.selectedRow
        table.reloadData()
        if row >= 0 { table.selectRowIndexes([row], byExtendingSelection: false) }
    }

    /// Worktrees directly under their main repo (when both are listed); everything else keeps its order.
    private static func nest(_ list: [Repo]) -> [Repo] {
        let ids = Set(list.map(\.id))
        let tops = list.filter { $0.worktreeOf.map(ids.contains) != true }
        return tops.flatMap { top in [top] + list.filter { $0.worktreeOf == top.id } }
    }

    /// Most recently opened first, then by name; filtered by the search field.
    func reload() {
        guard isViewLoaded else { return }
        let keep = table.selectedRow >= 0 ? shown[table.selectedRow].id : nil
        let q = filter.stringValue.trimmingCharacters(in: .whitespaces)
        let all = RepoStore.shared.repos.sorted {
            switch ($0.lastOpened, $1.lastOpened) {
            case let (a?, b?) where a != b: return a > b
            case (_?, nil): return true
            case (nil, _?): return false
            default: return $0.name.localizedStandardCompare($1.name) == .orderedAscending
            }
        }
        shown = q.isEmpty ? all : all.filter {
            $0.name.localizedCaseInsensitiveContains(q) || ($0.githubSlug?.localizedCaseInsensitiveContains(q) ?? false) || $0.path.localizedCaseInsensitiveContains(q)
        }
        shown = Self.nest(shown)
        WorktreeStatusCache.shared.loadMeta(mains: all.filter { r in all.contains { $0.worktreeOf == r.id } })
        table.reloadData()
        let row = shown.firstIndex { $0.id == keep } ?? (shown.isEmpty ? -1 : 0)
        if row >= 0 { table.selectRowIndexes([row], byExtendingSelection: false) }

        empty?.removeFromSuperview()
        empty = nil
        if shown.isEmpty {
            let state = all.isEmpty
                ? EmptyStateView(symbol: "tray", title: String(localized: "No repositories yet", comment: "Welcome window empty state"),
                                 subtitle: String(localized: "Clone, create or add a repository to get started.", comment: "Welcome window empty state hint"))
                : EmptyStateView(symbol: "magnifyingglass", title: String(localized: "No Results", comment: "Welcome window empty search state"))
            state.center(in: listArea)
            empty = state
        }
    }

    func controlTextDidChange(_ obj: Notification) { reload() }

    /// Arrow keys in the filter field move the list selection.
    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        switch selector {
        case #selector(NSResponder.moveDown(_:)): move(1)
        case #selector(NSResponder.moveUp(_:)): move(-1)
        case #selector(NSResponder.insertNewline(_:)): if table.selectedRow >= 0 { open(shown[table.selectedRow]) }
        default: return false
        }
        return true
    }

    private func move(_ delta: Int) {
        guard !shown.isEmpty else { return }
        let row = min(max(table.selectedRow + delta, 0), shown.count - 1)
        table.selectRowIndexes([row], byExtendingSelection: false)
        table.scrollRowToVisible(row)
    }

    func numberOfRows(in tableView: NSTableView) -> Int { shown.count }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let repo = shown[row]
        let nested = repo.worktreeOf.map { id in shown.contains { $0.id == id } } ?? false
        let cell = NSTableCellView()
        let icon = NSImageView(image: repo.isWorktree ? NSImage(systemSymbolName: "square.stack.3d.up", accessibilityDescription: repo.projectType.title) ?? NSImage() : repo.projectType.icon(side: 16))
        icon.contentTintColor = repo.isWorktree ? .systemIndigo : .secondaryLabelColor   // tints only the folder symbol of an unknown type
        icon.imageAlignment = .alignCenter
        icon.imageScaling = .scaleNone
        icon.symbolConfiguration = .init(pointSize: 15, weight: .regular)
        icon.toolTip = repo.projectType.title
        let branch = repo.isWorktree ? WorktreeStatusCache.shared.meta[WorktreeStatusCache.key(repo.path)].map(WorktreeText.title) : nil
        let name = NSTextField(labelWithString: branch ?? repo.name)
        name.font = .systemFont(ofSize: NSFont.systemFontSize, weight: .semibold)
        name.lineBreakMode = .byTruncatingTail
        let detail = NSTextField(labelWithString: (repo.isWorktree ? nil : repo.githubSlug) ?? (repo.path as NSString).abbreviatingWithTildeInPath)
        detail.font = .systemFont(ofSize: 11)
        detail.textColor = .secondaryLabelColor
        detail.lineBreakMode = .byTruncatingMiddle
        let text = NSStackView(views: [name, detail])
        text.orientation = .vertical
        text.alignment = .leading
        text.spacing = 1
        text.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        for v in [icon, text] { v.translatesAutoresizingMaskIntoConstraints = false; cell.addSubview(v) }
        cell.imageView = icon
        cell.textField = name
        NSLayoutConstraint.activate([
            icon.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: nested ? 22 : 2),   // nested worktrees are indented
            icon.widthAnchor.constraint(equalToConstant: 20),
            icon.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
            text.leadingAnchor.constraint(equalTo: icon.trailingAnchor, constant: 6),
            text.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
            text.trailingAnchor.constraint(lessThanOrEqualTo: cell.trailingAnchor, constant: -4),
        ])
        if repo.isPrivate == true {
            let lock = NSImageView(image: NSImage(systemSymbolName: "lock.fill", accessibilityDescription: String(localized: "Private", comment: "Accessibility label for the private-repository lock"))!)
            lock.symbolConfiguration = .init(scale: .small)
            lock.contentTintColor = .tertiaryLabelColor
            lock.translatesAutoresizingMaskIntoConstraints = false
            lock.setContentCompressionResistancePriority(.defaultHigh, for: .horizontal)
            cell.addSubview(lock)
            NSLayoutConstraint.activate([
                lock.trailingAnchor.constraint(equalTo: cell.trailingAnchor, constant: -4),
                lock.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
                text.trailingAnchor.constraint(lessThanOrEqualTo: lock.leadingAnchor, constant: -6),
            ])
        }
        cell.toolTip = repo.path
        return cell
    }

    // MARK: Context menu

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        guard table.clickedRow >= 0 else { return }
        let open = menu.addItem(withTitle: String(localized: "Open", comment: "Welcome list menu item"), action: #selector(menuOpen), keyEquivalent: "")
        open.image = NSImage(systemSymbolName: "arrow.up.forward.app", accessibilityDescription: nil)
        let finder = menu.addItem(withTitle: String(localized: "Show in Finder", comment: "Welcome list menu item"), action: #selector(menuShowInFinder), keyEquivalent: "")
        finder.image = NSImage(systemSymbolName: "folder", accessibilityDescription: nil)
        menu.addItem(.separator())
        let rm = menu.addItem(withTitle: String(localized: "Remove from List…", comment: "Welcome list menu item"), action: #selector(menuRemove), keyEquivalent: "")
        rm.image = NSImage(systemSymbolName: "minus.circle", accessibilityDescription: nil)
        menu.items.forEach { $0.target = self }
    }

    private var clicked: Repo? { table.clickedRow >= 0 ? shown[table.clickedRow] : nil }
    @objc private func menuOpen() { if let r = clicked { open(r) } }
    @objc private func menuShowInFinder() { if let r = clicked { NSWorkspace.shared.activateFileViewerSelecting([r.url]) } }
    @objc private func menuRemove() { if let r = clicked { remove(r) } }
}
