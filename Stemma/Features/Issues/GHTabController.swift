import AppKit

/// Shared list | detail machinery of the Issues and Pull Requests tabs: state screens (N/A, sign in, loading, error,
/// empty), filter strip, paged list, selection, stale-result protection and the scrolling detail pane.
class GHTabController: RepoViewController, NSTableViewDataSource, NSTableViewDelegate, NSSearchFieldDelegate {
    enum Screen { case list, notGitHub, signIn(installed: Bool), error(String) }

    // MARK: Subclass hooks
    var filterTitles: [String] { [] }
    func emptyTitle(filter: Int) -> String { "" }
    var emptySymbol: String { "tray" }
    var usesModeControl: Bool { false }
    var shownCount: Int { 0 }
    func rowHeight(shown: Int) -> CGFloat { 52 }
    func rowView(shown: Int) -> NSView { NSView() }
    func number(shown: Int) -> Int { 0 }
    /// Synchronous read of the disk cache; the closure installs the items and returns their count.
    func cachedList(slug: String, filter: Int, limit: Int) -> (() -> Int)? { nil }
    /// Revalidates the list off-main (conditional / time-based, see GHDiskCache). nil = unchanged; otherwise a closure that
    /// installs the new items (only called when the result is still current) and returns their count.
    func fetch(slug: String, filter: Int, limit: Int, force: Bool) async throws -> (() -> Int)? { nil }
    /// Redraws the selected item's detail (after the Rendered | Raw switch).
    func rerenderDetail() {}
    func clearItems() {}
    func applyFilter(_ query: String) {}
    func showSelection(number: Int, slug: String) {}
    func modeChanged(diff: Bool) {}

    // MARK: State
    let table = NSTableView()
    let scroll = NSScrollView()
    let detailStack = NSStackView()
    let detailScroll = NSScrollView()
    let diffView = PRDiffPane()   // PR "Diff" mode: file list | one file's diff
    private let segmented = NSSegmentedControl()
    private let search = NSSearchField()
    private let refreshButton = NSButton()
    private let spinner = NSProgressIndicator()
    private let strip = NSStackView()
    /// Subclasses can append controls to the filter strip (e.g. "New Pull Request").
    func extraStripViews() -> [NSView] { [] }
    private let split = HistorySplitView()
    private let modeControl = NSSegmentedControl()
    private var overlay: NSView?
    private var emptyView: NSView?
    private var limit = GitHubAPI.defaultLimit
    private var hasMore = false
    private var loadedKey = ""
    private var lastLoad: Date?
    private var generation = 0
    private var listTask: Task<Void, Never>?
    private(set) var detailTask: Task<Void, Never>?
    private var selected: Int?
    private var query = ""
    private var isLoading = false
    private let listPane = NSView()
    private var noticeBox: GHBox?
    private static var pruned = false
    private let placeholder = GHKit.label(String(localized: "Select an item to see its details", comment: "Detail placeholder"), size: 13, color: .secondaryLabelColor)

    override func loadView() {
        let root = NSView()
        view = root
        segmented.segmentCount = filterTitles.count
        for (i, t) in filterTitles.enumerated() { segmented.setLabel(t, forSegment: i) }
        segmented.selectedSegment = 0
        segmented.target = self; segmented.action = #selector(filterChanged)
        GHKit.liquidSegmented(segmented)
        search.placeholderString = String(localized: "Filter by title, number or author", comment: "Text field placeholder")
        search.delegate = self
        search.setContentHuggingPriority(.init(1), for: .horizontal)
        search.widthAnchor.constraint(greaterThanOrEqualToConstant: 140).isActive = true
        refreshButton.image = NSImage(systemSymbolName: "arrow.clockwise", accessibilityDescription: String(localized: "Refresh", comment: "Accessibility description"))
        refreshButton.bezelStyle = .glass
        refreshButton.toolTip = String(localized: "Refresh", comment: "Tooltip")
        refreshButton.target = self; refreshButton.action = #selector(manualRefresh)
        spinner.style = .spinning; spinner.controlSize = .small; spinner.isDisplayedWhenStopped = false
        strip.setViews([segmented, search, spinner, refreshButton] + extraStripViews(), in: .leading)
        strip.orientation = .horizontal; strip.spacing = 8; strip.alignment = .centerY
        strip.translatesAutoresizingMaskIntoConstraints = false

        table.dataSource = self; table.delegate = self
        let col = NSTableColumn(identifier: .init("gh")); col.resizingMask = .autoresizingMask
        table.addTableColumn(col)
        table.headerView = nil
        table.style = .inset
        table.usesAlternatingRowBackgroundColors = true
        scroll.documentView = table
        scroll.hasVerticalScroller = true
        scroll.drawsBackground = false

        split.isVertical = true; split.dividerStyle = .thin
        scroll.translatesAutoresizingMaskIntoConstraints = false
        listPane.addSubview(scroll)
        NSLayoutConstraint.activate([
            scroll.topAnchor.constraint(equalTo: listPane.topAnchor), scroll.bottomAnchor.constraint(equalTo: listPane.bottomAnchor),
            scroll.leadingAnchor.constraint(equalTo: listPane.leadingAnchor), scroll.trailingAnchor.constraint(equalTo: listPane.trailingAnchor),
        ])
        listPane.widthAnchor.constraint(greaterThanOrEqualToConstant: 280).isActive = true
        split.addArrangedSubview(listPane); split.addArrangedSubview(makeDetailPane())
        split.initialPositions = [340]
        split.translatesAutoresizingMaskIntoConstraints = false

        root.addSubview(strip); root.addSubview(split)
        NSLayoutConstraint.activate([
            strip.topAnchor.constraint(equalTo: root.safeAreaLayoutGuide.topAnchor, constant: 8),
            strip.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 20),
            strip.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -20),
            split.topAnchor.constraint(equalTo: strip.bottomAnchor, constant: 8),
            split.bottomAnchor.constraint(equalTo: root.bottomAnchor),
            split.leadingAnchor.constraint(equalTo: root.leadingAnchor), split.trailingAnchor.constraint(equalTo: root.trailingAnchor),
        ])
        segmented.heightAnchor.constraint(equalTo: search.heightAnchor).isActive = true
        NotificationCenter.default.addObserver(self, selector: #selector(accountChanged), name: .githubAccountDidChange, object: nil)
        if !Self.pruned { Self.pruned = true; Task.detached(priority: .background) { GHDiskCache.prune() } }
        clearDetail()
    }

    private func makeDetailPane() -> NSView {
        let pane = NSView()
        pane.widthAnchor.constraint(greaterThanOrEqualToConstant: 300).isActive = true
        let doc = GHFlippedView()
        detailStack.orientation = .vertical; detailStack.alignment = .leading; detailStack.spacing = 12
        detailStack.translatesAutoresizingMaskIntoConstraints = false
        doc.addSubview(detailStack)
        detailScroll.documentView = doc
        detailScroll.hasVerticalScroller = true
        detailScroll.drawsBackground = false
        doc.translatesAutoresizingMaskIntoConstraints = false
        let clip = detailScroll.contentView
        NSLayoutConstraint.activate([
            doc.topAnchor.constraint(equalTo: clip.topAnchor), doc.leadingAnchor.constraint(equalTo: clip.leadingAnchor),
            doc.trailingAnchor.constraint(equalTo: clip.trailingAnchor),
            detailStack.topAnchor.constraint(equalTo: doc.topAnchor, constant: 16),
            detailStack.leadingAnchor.constraint(equalTo: doc.leadingAnchor, constant: 20),
            detailStack.trailingAnchor.constraint(equalTo: doc.trailingAnchor, constant: -20),
            detailStack.bottomAnchor.constraint(equalTo: doc.bottomAnchor, constant: -20),
        ])
        diffView.isHidden = true
        placeholder.translatesAutoresizingMaskIntoConstraints = false
        pane.addSubview(placeholder)
        NSLayoutConstraint.activate([placeholder.centerXAnchor.constraint(equalTo: pane.centerXAnchor), placeholder.centerYAnchor.constraint(equalTo: pane.centerYAnchor)])
        for v in [detailScroll, diffView] as [NSView] { v.translatesAutoresizingMaskIntoConstraints = false; pane.addSubview(v) }
        var top = pane.topAnchor, gap: CGFloat = 0
        if usesModeControl {
            modeControl.segmentCount = 2
            modeControl.setLabel(String(localized: "Overview", comment: "Segment title in PR detail"), forSegment: 0)
            modeControl.setLabel(String(localized: "Diff", comment: "Segment title in PR detail"), forSegment: 1)
            modeControl.selectedSegment = 0
            GHKit.liquidSegmented(modeControl)
            modeControl.target = self; modeControl.action = #selector(modeSwitched)
            modeControl.translatesAutoresizingMaskIntoConstraints = false
            pane.addSubview(modeControl)
            NSLayoutConstraint.activate([
                modeControl.topAnchor.constraint(equalTo: pane.topAnchor, constant: 8),
                modeControl.leadingAnchor.constraint(equalTo: pane.leadingAnchor, constant: 20),
            ])
            top = modeControl.bottomAnchor; gap = 8
        }
        NSLayoutConstraint.activate([
            detailScroll.topAnchor.constraint(equalTo: top, constant: gap), detailScroll.bottomAnchor.constraint(equalTo: pane.bottomAnchor),
            detailScroll.leadingAnchor.constraint(equalTo: pane.leadingAnchor), detailScroll.trailingAnchor.constraint(equalTo: pane.trailingAnchor),
            diffView.topAnchor.constraint(equalTo: top, constant: gap), diffView.bottomAnchor.constraint(equalTo: pane.bottomAnchor),
            diffView.leadingAnchor.constraint(equalTo: pane.leadingAnchor), diffView.trailingAnchor.constraint(equalTo: pane.trailingAnchor),
        ])
        return pane
    }

    // MARK: Loading
    override func viewWillAppear() {
        super.viewWillAppear()
        if let t = lastLoad, Date().timeIntervalSince(t) > 60 { refresh(force: true) }
    }

    override func reload() { refresh(force: false) }
    @objc private func manualRefresh() { refresh(force: true, detail: true) }
    @objc private func accountChanged() { refresh(force: true) }
    @objc private func filterChanged() {
        limit = GitHubAPI.defaultLimit; selected = nil; hasMore = false
        clearItems(); table.reloadData(); clearDetail()
        lastLoad = nil   // the 10 s throttle is for the same list; a new filter must load (disk cache + ETag still apply)
        refresh(force: false)
    }

    private func refresh(force: Bool, detail: Bool = false) {
        guard isViewLoaded else { return }
        guard let repo, let slug = repo.githubSlug else {
            cancelAll(); loadedKey = ""; show(.notGitHub); return
        }
        let key = "\(repo.path)|\(slug)"
        if key != loadedKey {
            loadedKey = key; limit = GitHubAPI.defaultLimit; selected = nil; hasMore = false
            clearItems(); table.reloadData(); clearDetail()
        } else if !force, let t = lastLoad, Date().timeIntervalSince(t) < 10 { return }
        generation += 1
        let gen = generation, filter = max(0, segmented.selectedSegment), lim = limit
        listTask?.cancel()
        spinner.startAnimation(nil)
        isLoading = true
        if shownCount == 0 {   // stale-while-revalidate: paint the disk cache at once
            if let cached = cachedList(slug: slug, filter: filter, limit: lim) {
                hasMore = cached() >= lim
                show(.list); refilter()
            } else { table.isHidden = true; emptyView?.removeFromSuperview(); emptyView = nil }
        }
        lastLoad = Date()
        listTask = Task {
            guard GH.isInstalled else { return finish(gen) { self.show(.signIn(installed: false)) } }
            do {
                let apply = try await fetch(slug: slug, filter: filter, limit: lim, force: force)
                finish(gen) {
                    self.hideNotice()
                    if let apply { self.hasMore = apply() >= lim }
                    self.show(.list)
                    self.refilter(detail: detail)
                }
            } catch is CancellationError {
            } catch {
                let limited = error is GHRateLimited
                let signedIn = limited ? true : await GH.isLoggedIn()   // only checked after a failure: saves a gh call per refresh
                finish(gen) {
                    self.lastLoad = nil
                    if !signedIn { self.show(.signIn(installed: true)) }
                    else if self.shownCount > 0 { self.show(.list); self.refilter(); self.showNotice(for: error) }   // keep showing the cache
                    else { self.show(.error(error.localizedDescription)) }
                }
            }
        }
    }

    private func finish(_ gen: Int, _ body: () -> Void) {
        guard gen == generation else { return }
        isLoading = false
        spinner.stopAnimation(nil)
        body()
    }

    private func cancelAll() {
        generation += 1; listTask?.cancel(); detailTask?.cancel(); spinner.stopAnimation(nil)
        clearItems(); table.reloadData(); selected = nil
    }

    // MARK: Screens
    private func show(_ s: Screen) {
        overlay?.removeFromSuperview(); overlay = nil
        let e: EmptyStateView?
        switch s {
        case .list: e = nil
        case .notGitHub:
            e = EmptyStateView(symbol: "xmark.circle", title: String(localized: "N/A — not a GitHub repository", comment: "Empty state title in Issues/Pull Requests for a repo without a GitHub remote"),
                               subtitle: String(localized: "Issues and pull requests are only available for repositories hosted on GitHub.", comment: "Empty state explanation"))
        case .signIn(let installed):
            let v = EmptyStateView(symbol: "person.crop.circle.badge.exclamationmark",
                                   title: installed ? String(localized: "Sign in to GitHub", comment: "Empty state title")
                                                    : String(localized: "GitHub CLI not found", comment: "Empty state title"),
                                   subtitle: installed ? String(localized: "Stemma uses your GitHub CLI account to read issues and pull requests.", comment: "Empty state explanation")
                                                       : String(localized: "Install the GitHub CLI (brew install gh), then sign in from Settings.", comment: "Empty state explanation"))
            v.addArrangedSubview(NSButton(title: String(localized: "Sign in…", comment: "Button; opens Settings > Account"), target: self, action: #selector(openAccount)))
            e = v
        case .error(let msg):
            let v = EmptyStateView(symbol: "exclamationmark.triangle.fill", title: String(localized: "Couldn’t load from GitHub", comment: "Empty state title"), subtitle: msg)
            v.addArrangedSubview(NSButton(title: String(localized: "Retry", comment: "Button"), target: self, action: #selector(manualRefresh)))
            e = v
        }
        var isNA = false
        if case .notGitHub = s { isNA = true }
        if case .signIn = s { isNA = true }
        strip.isHidden = isNA
        split.isHidden = e != nil
        overlay = e
        e?.center(in: view)
    }

    @objc private func openAccount() { SettingsWindowController.shared.show(paneIndex: 2) }

    /// Re-applies the search to the loaded items and restores selection.
    func refilter(detail: Bool = false) {
        applyFilter(query)
        emptyView?.removeFromSuperview(); emptyView = nil
        table.reloadData()
        // An empty NSTableView still draws zebra stripes, so hide it unless there are rows (also while loading).
        table.isHidden = shownCount == 0 && !hasMore
        if shownCount == 0 && !hasMore && !isLoading {
            let e = EmptyStateView(symbol: emptySymbol, title: emptyTitle(filter: max(0, segmented.selectedSegment)),
                                   subtitle: query.isEmpty ? nil : String(localized: "No results match your filter.", comment: "Empty state text when the search matches nothing"))
            e.center(in: listPane); emptyView = e
        }
        if let n = selected, let row = (0..<shownCount).first(where: { number(shown: $0) == n }) {
            table.selectRowIndexes([row], byExtendingSelection: false)
            if detail { showSelection(number: n, slug: repo?.githubSlug ?? "") }
        } else {
            selected = nil; clearDetail()
        }
    }

    func controlTextDidChange(_ obj: Notification) { query = search.stringValue.trimmingCharacters(in: .whitespaces); refilter() }

    // MARK: Table
    func numberOfRows(in tableView: NSTableView) -> Int { shownCount + (hasMore ? 1 : 0) }
    func tableView(_ tableView: NSTableView, heightOfRow row: Int) -> CGFloat { row < shownCount ? rowHeight(shown: row) : 40 }
    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        if row < shownCount { return rowView(shown: row) }
        let b = NSButton(title: String(localized: "Load more…", comment: "Button at the end of a list"), target: self, action: #selector(loadMore))
        b.bezelStyle = .accessoryBarAction
        let host = NSView(); b.translatesAutoresizingMaskIntoConstraints = false; host.addSubview(b)
        NSLayoutConstraint.activate([b.centerXAnchor.constraint(equalTo: host.centerXAnchor), b.centerYAnchor.constraint(equalTo: host.centerYAnchor)])
        return host
    }
    func tableView(_ tableView: NSTableView, shouldSelectRow row: Int) -> Bool { row < shownCount }
    func tableViewSelectionDidChange(_ notification: Notification) {
        let row = table.selectedRow
        guard row >= 0, row < shownCount else { return }
        let n = number(shown: row)
        guard n != selected else { return }
        selected = n
        showSelection(number: n, slug: repo?.githubSlug ?? "")
    }

    /// Esc clears the selection and the detail pane (same as History and Graph).
    override func cancelOperation(_ sender: Any?) {
        guard table.selectedRow >= 0 else { return super.cancelOperation(sender) }
        selected = nil
        table.deselectAll(nil)
        clearDetail()
    }

    @objc private func loadMore() { limit += GitHubAPI.defaultLimit; refresh(force: true) }

    func reloadRow(number n: Int) {
        if let r = (0..<shownCount).first(where: { number(shown: $0) == n }) { table.reloadData(forRowIndexes: [r], columnIndexes: [0]) }
    }

    // MARK: Notice (non-blocking, e.g. rate limit while showing cached data)
    func showNotice(for error: Error) {
        let text: String
        if let r = error as? GHRateLimited {
            if let at = r.resetAt {
                let f = DateFormatter(); f.timeStyle = .short; f.dateStyle = .none
                text = String(localized: "GitHub rate limit reached. Showing cached data; resets at \(f.string(from: at)).", comment: "Notice; time when the limit resets")
            } else { text = String(localized: "GitHub rate limit reached. Showing cached data.", comment: "Notice") }
        } else {
            text = String(localized: "Couldn’t refresh from GitHub. Showing cached data. \(error.localizedDescription)", comment: "Notice; error text")
        }
        hideNotice()
        let icon = GHKit.symbolView(.init(name: "exclamationmark.triangle.fill", color: .systemOrange), size: 12)
        let l = GHKit.label(text, size: 11, color: .secondaryLabelColor)
        let row = NSStackView(views: [icon, l]); row.spacing = 6; row.alignment = .centerY
        let box = GHBox(content: row, fill: .windowBackgroundColor, insets: .init(top: 6, left: 10, bottom: 6, right: 10), pill: true)
        box.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(box)
        NSLayoutConstraint.activate([
            box.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 20),
            box.trailingAnchor.constraint(lessThanOrEqualTo: view.trailingAnchor, constant: -20),
            box.bottomAnchor.constraint(equalTo: view.bottomAnchor, constant: -12),
        ])
        noticeBox = box
    }

    func hideNotice() { noticeBox?.removeFromSuperview(); noticeBox = nil }

    // MARK: Detail
    func clearDetail() {
        detailTask?.cancel()
        setDetail([])
        switchMode(diff: false); modeControl.selectedSegment = 0
        modeControl.isHidden = true; detailScroll.isHidden = true; placeholder.isHidden = false
    }

    /// `showLoading: false` when the caller paints cached content right away.
    func startDetail(showLoading: Bool = true, _ work: @escaping () async -> Void) {
        detailTask?.cancel()
        modeControl.isHidden = false; placeholder.isHidden = true; modeControl.selectedSegment = 0; switchMode(diff: false)
        detailScroll.isHidden = false
        if showLoading { setDetail([GHKit.label(String(localized: "Loading…", comment: "Loading placeholder"), size: 13, color: .secondaryLabelColor)]) }
        detailTask = Task { await work() }
    }

    /// Replaces the detail content; views in `fill` (text, cards, flow) are pinned to the stack width.
    /// Views in `atMost` keep their natural width, left-aligned, but never exceed the stack.
    func setDetail(_ views: [NSView], fill: [NSView] = [], atMost: [NSView] = []) {
        detailStack.arrangedSubviews.forEach { detailStack.removeArrangedSubview($0); $0.removeFromSuperview() }
        for v in views { detailStack.addArrangedSubview(v) }
        for v in fill { v.widthAnchor.constraint(equalTo: detailStack.widthAnchor).isActive = true }
        for v in atMost { v.widthAnchor.constraint(lessThanOrEqualTo: detailStack.widthAnchor).isActive = true }
        detailScroll.contentView.scroll(to: NSPoint(x: 0, y: -detailScroll.contentInsets.top))   // respect the toolbar inset
        detailScroll.reflectScrolledClipView(detailScroll.contentView)
    }

    @objc private func modeSwitched() { let d = modeControl.selectedSegment == 1; switchMode(diff: d); modeChanged(diff: d) }
    private func switchMode(diff: Bool) { diffView.isHidden = !diff; detailScroll.isHidden = diff }
}
