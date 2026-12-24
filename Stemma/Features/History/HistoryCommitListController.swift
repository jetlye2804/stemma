import AppKit

/// Shared machinery of History and Graph: paged `git log`, selection that survives reloads, stale-result
/// protection, empty states, context menu, and the commit detail pane. Subclasses supply the table's look.
class HistoryCommitListController: RepoViewController, NSTableViewDataSource, NSTableViewDelegate {
    let table = NSTableView()
    let scroll = NSScrollView()
    let detail: HistoryCommitDetailView
    private(set) var all: [Commit] = []
    var shown: [Commit] = []
    private(set) var remoteNames: Set<String> = []
    private(set) var unpushed: Set<String> = []   // SHAs a push would send; filled only when `marksUnpushed`
    private var hasMore = false
    private(set) var loading = false
    private var loadTask: Task<Void, Never>?   // cancelled by the next reload, which also stops its git process
    private var moreFailed = false
    private var loadedKey = ""
    private var refsFingerprint = ""   // `show-ref --head` output when `all` was loaded
    private var generation = 0
    private var split = HistorySplitView()
    private var noRepo: EmptyStateView?
    private var noCommits: EmptyStateView?
    private var commitMenu: HistoryCommitMenu?
    private var pendingReveal: String?
    private let detailToggle = NSButton()
    private var detailHidden = false
    private var splitBottom: NSLayoutConstraint?

    // MARK: Subclass hooks
    var pageSize: Int { 300 }
    var detailLayout: HistoryCommitDetailView.Layout { .headerOnTop }
    var sideBySide: Bool { true }                 // list | detail (true) or list over detail (false)
    var splitPosition: CGFloat { 340 }
    var emptyHistoryTitle: String { String(localized: "No commits yet", comment: "Empty state title when the repository has no commits") }
    func configureTable() {}
    func makeListPane() -> NSView { scroll }
    /// Identifies what the log query is about (scope etc.); a change clears the list at once.
    var loadKey: String { "" }
    func logArgs() -> (revs: [String], extra: [String]) { (["HEAD"], []) }
    func commitsReset() {}
    func commitsAppended(_ new: [Commit]) {}
    func rebuildShown() { shown = all }
    /// A git-side search is active: an empty result keeps the list pane (and its search field) instead of "No commits yet".
    var isSearching: Bool { false }
    /// Rows show the "not pushed" capsule (History; the Graph shows remote pills instead).
    var marksUnpushed: Bool { false }
    /// `shown` or `loading` may have changed.
    func listStateChanged() {}
    func cell(for column: NSTableColumn?, row: Int) -> NSView? { nil }
    func rowHeight(_ row: Int) -> CGFloat { 24 }
    /// UserDefaults key of the "detail pane hidden" state. Non-nil adds a bottom bar with a button that shows / hides the detail pane.
    var detailToggleKey: String? { nil }

    init(detail: HistoryCommitDetailView.Layout) {
        self.detail = HistoryCommitDetailView(layout: detail)
        super.init(nibName: nil, bundle: nil)
    }
    required init?(coder: NSCoder) { fatalError() }

    override func loadView() {
        let root = NSView()
        view = root
        table.dataSource = self; table.delegate = self
        table.allowsMultipleSelection = true
        scroll.documentView = table
        scroll.hasVerticalScroller = true
        scroll.drawsBackground = false
        configureTable()
        commitMenu = HistoryCommitMenu(owner: self, table: table) { [weak self] row in
            guard let self, row >= 0, row < shown.count else { return nil }
            return shown[row].sha.isEmpty ? nil : shown[row]   // the Graph's "Uncommitted changes" row is not a commit
        }
        split.isVertical = sideBySide
        split.dividerStyle = .thin
        split.addArrangedSubview(makeListPane()); split.addArrangedSubview(detail)
        split.initialPositions = [sideBySide ? splitPosition : -splitPosition]
        split.translatesAutoresizingMaskIntoConstraints = false
        var host = root
        if let key = detailToggleKey {
            let bar = NSView(), line = NSBox()
            line.boxType = .separator
            detailToggle.isBordered = false; detailToggle.imagePosition = .imageOnly
            detailToggle.target = self; detailToggle.action = #selector(toggleDetail)
            detailToggle.setAccessibilityIdentifier("commits.detailToggle")
            detail.setAccessibilityElement(true); detail.setAccessibilityRole(.group)   // lets UI tests see whether the pane shows
            detail.setAccessibilityIdentifier("commits.detail")
            for v in [bar, line, detailToggle] as [NSView] { v.translatesAutoresizingMaskIntoConstraints = false }
            bar.addSubview(line); bar.addSubview(detailToggle); root.addSubview(bar)
            NSLayoutConstraint.activate([
                bar.heightAnchor.constraint(equalToConstant: 24), bar.bottomAnchor.constraint(equalTo: root.bottomAnchor),
                bar.leadingAnchor.constraint(equalTo: root.leadingAnchor), bar.trailingAnchor.constraint(equalTo: root.trailingAnchor),
                line.topAnchor.constraint(equalTo: bar.topAnchor),
                line.leadingAnchor.constraint(equalTo: bar.leadingAnchor), line.trailingAnchor.constraint(equalTo: bar.trailingAnchor),
                detailToggle.trailingAnchor.constraint(equalTo: bar.trailingAnchor, constant: -20), detailToggle.centerYAnchor.constraint(equalTo: bar.centerYAnchor),
            ])
            // The hidden detail pane stays in the split, below the bottom edge of this clipping view.
            let clip = NSView()
            clip.clipsToBounds = true
            clip.translatesAutoresizingMaskIntoConstraints = false
            root.addSubview(clip)
            NSLayoutConstraint.activate([
                clip.topAnchor.constraint(equalTo: root.topAnchor), clip.bottomAnchor.constraint(equalTo: bar.topAnchor),
                clip.leadingAnchor.constraint(equalTo: root.leadingAnchor), clip.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            ])
            host = clip
            detailHidden = UserDefaults.standard.bool(forKey: key)
            if detailHidden { split.hiddenTail = splitPosition }
            updateDetailToggle()
        }
        host.addSubview(split)
        let bottom = split.bottomAnchor.constraint(equalTo: host.bottomAnchor, constant: split.hiddenTail.map { $0 + split.dividerThickness } ?? 0)
        splitBottom = bottom
        NSLayoutConstraint.activate([
            split.topAnchor.constraint(equalTo: host.topAnchor), bottom,
            split.leadingAnchor.constraint(equalTo: host.leadingAnchor), split.trailingAnchor.constraint(equalTo: host.trailingAnchor),
        ])
        let a = EmptyStateView(symbol: "folder", title: String(localized: "No repository selected", comment: "Empty state or section text"), subtitle: String(localized: "Choose or add a repository in the sidebar.", comment: "Empty state or section text"))
        let b = EmptyStateView(symbol: "clock.arrow.circlepath", title: emptyHistoryTitle, subtitle: String(localized: "Commits you make will show up here.", comment: "Empty state or section text"))
        a.center(in: root); b.center(in: root)
        noRepo = a; noCommits = b
        a.isHidden = true; b.isHidden = true
        scroll.contentView.postsBoundsChangedNotifications = true
        NotificationCenter.default.addObserver(self, selector: #selector(scrolled), name: NSView.boundsDidChangeNotification, object: scroll.contentView)
    }

    // MARK: Detail pane toggle

    @objc private func toggleDetail() {
        guard let key = detailToggleKey else { return }
        detailHidden.toggle()
        UserDefaults.standard.set(detailHidden, forKey: key)
        updateDetailToggle()
        if detailHidden, let r = view.window?.firstResponder as? NSView, r.isDescendant(of: detail) { view.window?.makeFirstResponder(table) }
        // The split grows below the bottom bar by the height of the detail pane, so the pane keeps its size and slides out.
        let tail = split.hiddenTail ?? detail.frame.height
        split.hiddenTail = tail   // also during the show animation: the split would resize its panes by proportion on each frame
        NSAnimationContext.runAnimationGroup({ ctx in
            ctx.duration = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? 0 : 0.25
            splitBottom?.animator().constant = detailHidden ? tail + split.dividerThickness : 0
        }, completionHandler: { [weak self] in
            MainActor.assumeIsolated { if let self, !self.detailHidden { self.split.hiddenTail = nil } }
        })
    }

    private func updateDetailToggle() {
        let hidden = detailHidden
        detail.setAccessibilityHidden(hidden)
        let title = hidden ? String(localized: "Show Commit Details", comment: "Tooltip of the button that shows the commit detail pane")
                           : String(localized: "Hide Commit Details", comment: "Tooltip of the button that hides the commit detail pane")
        detailToggle.image = NSImage(systemSymbolName: "rectangle.bottomthird.inset.filled", accessibilityDescription: title)
        detailToggle.toolTip = title
        detailToggle.setAccessibilityLabel(title)
        detailToggle.contentTintColor = hidden ? .secondaryLabelColor : .controlAccentColor
    }

    // MARK: Loading

    override func reload() {
        generation += 1
        let gen = generation
        loadTask?.cancel()
        guard let repo else {
            all = []; shown = []; hasMore = false; loading = false; loadedKey = ""
            commitsReset(); table.reloadData(); detail.showPlaceholder(String(localized: "Select a commit to see its changes", comment: "Diff or detail placeholder message")); showEmpty(noRepo: true)
            return
        }
        let key = repo.path + "|" + loadKey
        let keyChanged = key != loadedKey
        if keyChanged {   // other repo / scope: never keep the old rows (menu actions would hit the wrong repo)
            loadedKey = key
            all = []; shown = []; hasMore = false
            commitsReset(); table.reloadData(); detail.showPlaceholder(String(localized: "Select a commit to see its changes", comment: "Diff or detail placeholder message"))
        }
        moreFailed = false
        let (revs, extra) = logArgs()
        let limit = max(pageSize, all.count)
        loading = true
        loadTask = Task {
            let remotes = Set((try? await repo.git.remotes())?.map(\.name) ?? [])
            // Same HEAD + refs as the last load ⇒ same log: skip re-reading every loaded page (20k commits ≈ 0.3 s of git + parsing).
            let fingerprint = (try? await repo.git.runRaw(["show-ref", "--head"]))?.out ?? ""
            do {
                if gen == generation, !all.isEmpty, !fingerprint.isEmpty, fingerprint == refsFingerprint, !keyChanged {
                    loading = false; remoteNames = remotes
                    showEmpty(noRepo: false); checkMore(); revealPending()
                    return
                }
                let commits = try await repo.git.log(revs, limit: limit, extra: extra)
                // No remote: nothing can be pushed, so no row gets the capsule.
                let ahead = marksUnpushed && !remotes.isEmpty ? await repo.git.historyUnpushed() : []
                guard gen == generation else { return }
                loading = false
                refsFingerprint = fingerprint
                remoteNames = remotes
                let sameMarks = ahead == unpushed
                unpushed = ahead
                if commits == all, sameMarks { showEmpty(noRepo: false); checkMore(); revealPending(); return }   // unchanged: skip layout + reloadData
                let keep = selectedSHAs()
                all = commits; hasMore = commits.count == limit
                commitsReset(); commitsAppended(commits)
                rebuildShown()
                applyShown(keeping: keep)
                showEmpty(noRepo: false)
                checkMore()
            } catch {
                guard gen == generation else { return }
                loading = false
                listStateChanged()
                present(error: error)
            }
        }
    }

    private func loadMore() {
        guard hasMore, !loading, !moreFailed, let repo else { return }
        loading = true
        let gen = generation, skip = all.count
        let (revs, extra) = logArgs()
        loadTask = Task {
            let result = await historyAttempt { try await repo.git.log(revs, limit: pageSize, skip: skip, extra: extra) }
            guard gen == generation else { return }
            loading = false
            switch result {
            case .failure(let e):
                moreFailed = true   // keep hasMore; the next reload retries
                present(error: e)
            case .success(let page):
                hasMore = page.count == pageSize
                let keep = selectedSHAs()
                all += page
                commitsAppended(page)
                rebuildShown()
                applyShown(keeping: keep)
                checkMore()
            }
        }
    }

    /// Whether the (possibly filtered) list wants more pages; subclasses may widen it.
    var wantsMoreBeyondScroll: Bool { false }

    @objc private func scrolled() { checkMore() }

    private func checkMore() {
        defer { listStateChanged() }
        guard hasMore, !loading, !moreFailed else { return }
        let visible = scroll.contentView.bounds
        if visible.maxY > table.frame.height - 1000 || wantsMoreBeyondScroll { loadMore() }
    }

    func refilter() {
        let keep = selectedSHAs()
        rebuildShown(); applyShown(keeping: keep); checkMore()
    }

    private func showEmpty(noRepo repoMissing: Bool) {
        noRepo?.isHidden = !repoMissing
        let empty = !repoMissing && all.isEmpty && !loading && !isSearching
        noCommits?.isHidden = !empty
        split.isHidden = repoMissing || empty
    }

    private func selectedSHAs() -> [String] { table.selectedRowIndexes.compactMap { $0 < shown.count ? shown[$0].sha : nil } }

    private func applyShown(keeping shas: [String]) {
        table.reloadData()
        let rows = IndexSet(shown.indices.filter { shas.contains(shown[$0].sha) })
        table.selectRowIndexes(rows, byExtendingSelection: false)
        if rows.isEmpty { updateDetail() }
        revealPending()
    }

    // MARK: Reveal (sidebar navigation)

    /// Called when a revealed commit is in none of the loaded pages; the Graph widens its scope here.
    func revealMissing(_ sha: String) {}

    /// Selects and scrolls to `sha`; if it isn't loaded yet, pages until it is (or gives up).
    func reveal(sha: String) {
        pendingReveal = sha
        revealPending()
    }

    private func revealPending() {
        guard let sha = pendingReveal, !loading, !loadedKey.isEmpty else { return }
        if let row = shown.firstIndex(where: { $0.sha == sha }) {
            pendingReveal = nil
            table.selectRowIndexes([row], byExtendingSelection: false)
            table.scrollRowToVisible(row)
        } else if hasMore {
            loadMore()
        } else {
            pendingReveal = nil
            revealMissing(sha)
        }
    }

    // MARK: Table

    func numberOfRows(in tableView: NSTableView) -> Int { shown.count }
    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? { cell(for: tableColumn, row: row) }
    func tableView(_ tableView: NSTableView, heightOfRow row: Int) -> CGFloat { rowHeight(row) }
    func tableViewSelectionDidChange(_ notification: Notification) {
        updateDetail()
        let sel = selectedSHAs()
        if sel.count == 1, !sel[0].isEmpty { windowController?.focusedCommitSHA = sel[0] }   // History ⇄ Graph stay on the same commit
    }

    /// Esc clears the commit selection (and the History ⇄ Graph focus, so the other view doesn't select it again).
    override func cancelOperation(_ sender: Any?) {
        guard table.selectedRow >= 0 else { return super.cancelOperation(sender) }
        windowController?.focusedCommitSHA = nil
        table.deselectAll(nil)
    }

    private var windowController: MainWindowController? { view.window?.windowController as? MainWindowController }

    override func viewWillAppear() {
        super.viewWillAppear()
        // Follow the commit picked in the other view, but only if it's in this list (never widen scope / switch branch).
        if let sha = windowController?.focusedCommitSHA, selectedSHAs() != [sha],
           let row = shown.firstIndex(where: { $0.sha == sha }) {
            table.selectRowIndexes([row], byExtendingSelection: false)
            table.scrollRowToVisible(row)
        }
    }

    private func updateDetail() {
        let sel = table.selectedRowIndexes.filter { $0 < shown.count }
        if sel.count == 1, shown[sel[0]].sha.isEmpty { detail.showPlaceholder(String(localized: "Open the Changes tab to see and commit these changes.", comment: "Detail placeholder for the Uncommitted changes row of the graph")) }
        else if sel.count == 1, let repo { detail.show(shown[sel[0]], repo: repo) }
        else { detail.showPlaceholder(sel.isEmpty ? String(localized: "Select a commit to see its changes", comment: "Detail placeholder with no selection") : String(localized: "\(sel.count) commits selected", comment: "Detail placeholder; number of selected commits")) }
    }

    /// Plain text cell with the standard look.
    func textCell(_ text: String, id: String, font: NSFont = .systemFont(ofSize: 12), color: NSColor = .labelColor) -> NSTableCellView {
        let ident = NSUserInterfaceItemIdentifier(id)
        let cell: NSTableCellView
        if let c = table.makeView(withIdentifier: ident, owner: nil) as? NSTableCellView { cell = c }
        else {
            cell = NSTableCellView(); cell.identifier = ident
            let tf = NSTextField(labelWithString: ""); tf.lineBreakMode = .byTruncatingTail
            tf.translatesAutoresizingMaskIntoConstraints = false
            cell.addSubview(tf); cell.textField = tf
            NSLayoutConstraint.activate([
                tf.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 4), tf.trailingAnchor.constraint(equalTo: cell.trailingAnchor, constant: -4),
                tf.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
            ])
        }
        cell.textField?.stringValue = text; cell.textField?.font = font; cell.textField?.textColor = color
        return cell
    }
}

/// `Result(catching:)` for async work.
func historyAttempt<T>(_ f: () async throws -> T) async -> Result<T, Error> {
    do { return .success(try await f()) } catch { return .failure(error) }
}
