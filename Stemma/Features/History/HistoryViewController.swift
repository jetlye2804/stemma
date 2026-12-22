import AppKit

/// GitHub-Desktop-style History: commit list for the current branch | commit detail.
final class HistoryViewController: HistoryCommitListController, NSSearchFieldDelegate {
    /// `.loaded` filters the loaded commits as you type; the others ask git to search the whole branch history on Return.
    private enum SearchMode: Int { case loaded, message, author, content }
    private let filterField = NSSearchField()
    private let statusLabel = NSTextField(labelWithString: "")
    private var mode = SearchMode.loaded
    private var filter = ""   // .loaded: live filter text
    private var query = ""    // other modes: the submitted search

    init() { super.init(detail: .headerOnTop) }
    required init?(coder: NSCoder) { fatalError() }

    override var splitPosition: CGFloat { 330 }
    override var wantsMoreBeyondScroll: Bool { !filter.isEmpty && shown.count < 40 && all.count < 5000 }   // live filter auto-pages up to 5000 commits; beyond that, the Search Entire History modes ask git

    override var isSearching: Bool { !query.isEmpty }
    override var marksUnpushed: Bool { true }
    override var loadKey: String { query.isEmpty ? "" : "\(mode.rawValue)|\(query)" }
    override func logArgs() -> (revs: [String], extra: [String]) {
        guard !query.isEmpty else { return (["HEAD"], []) }
        let match = ["--regexp-ignore-case", "--fixed-strings"]
        return switch mode {
        case .loaded: (["HEAD"], [])
        case .message: (["HEAD"], match + ["--grep=\(query)"])
        case .author: (["HEAD"], match + ["--author=\(query)"])
        case .content: (["HEAD"], match + ["-S\(query)"])   // commits that add or remove the text
        }
    }

    override func configureTable() {
        let col = NSTableColumn(identifier: .init("commit")); col.resizingMask = .autoresizingMask
        table.addTableColumn(col)
        table.headerView = nil
        table.style = .inset
        table.usesAlternatingRowBackgroundColors = true
        table.usesAutomaticRowHeights = false
    }

    override func makeListPane() -> NSView {
        let pane = NSView()
        filterField.delegate = self
        filterField.sendsWholeSearchString = true   // action on Return (and on clear), not per keystroke
        filterField.target = self; filterField.action = #selector(searchSubmitted)
        filterField.setAccessibilityIdentifier("history.search")
        #if DEBUG
        // snapshot runs: `-snapshotSearch 3:text` starts in that SearchMode (raw value) with the search submitted
        if let p = UserDefaults.standard.string(forKey: "snapshotSearch")?.split(separator: ":", maxSplits: 1), p.count == 2 {
            mode = SearchMode(rawValue: Int(p[0]) ?? 0) ?? .loaded
            filterField.stringValue = String(p[1])
            if mode == .loaded { filter = String(p[1]) } else { query = String(p[1]) }
        }
        #endif
        updateSearchField()
        statusLabel.textColor = .secondaryLabelColor
        statusLabel.alignment = .center
        statusLabel.isHidden = true
        statusLabel.translatesAutoresizingMaskIntoConstraints = false
        filterField.translatesAutoresizingMaskIntoConstraints = false
        scroll.translatesAutoresizingMaskIntoConstraints = false
        pane.addSubview(filterField); pane.addSubview(scroll); pane.addSubview(statusLabel)
        pane.widthAnchor.constraint(greaterThanOrEqualToConstant: 260).isActive = true
        NSLayoutConstraint.activate([
            filterField.topAnchor.constraint(equalTo: pane.safeAreaLayoutGuide.topAnchor, constant: 8),
            filterField.leadingAnchor.constraint(equalTo: pane.leadingAnchor, constant: 20),
            filterField.trailingAnchor.constraint(equalTo: pane.trailingAnchor, constant: -20),
            scroll.topAnchor.constraint(equalTo: filterField.bottomAnchor, constant: 8),
            scroll.bottomAnchor.constraint(equalTo: pane.bottomAnchor),
            scroll.leadingAnchor.constraint(equalTo: pane.leadingAnchor), scroll.trailingAnchor.constraint(equalTo: pane.trailingAnchor),
            statusLabel.centerYAnchor.constraint(equalTo: scroll.centerYAnchor),
            statusLabel.leadingAnchor.constraint(equalTo: pane.leadingAnchor, constant: 20),
            statusLabel.trailingAnchor.constraint(equalTo: pane.trailingAnchor, constant: -20),
        ])
        return pane
    }

    // MARK: Search

    /// Placeholder + the magnifier menu (rebuilt so the checkmark follows `mode`).
    private func updateSearchField() {
        filterField.placeholderString = switch mode {
        case .loaded: String(localized: "Filter by message, author or SHA", comment: "Text field placeholder")
        case .message: String(localized: "Search messages, press Return", comment: "History search field placeholder")
        case .author: String(localized: "Search authors, press Return", comment: "History search field placeholder")
        case .content: String(localized: "Search changed text, press Return", comment: "History search field placeholder")
        }
        let m = NSMenu()
        func item(_ title: String, _ value: SearchMode) {
            let i = NSMenuItem(title: title, action: #selector(modeChanged(_:)), keyEquivalent: "")
            i.target = self; i.tag = value.rawValue; i.state = value == mode ? .on : .off
            m.addItem(i)
        }
        item(String(localized: "Filter Loaded Commits", comment: "History search mode: live filter by message, author or SHA"), .loaded)
        m.addItem(.separator())
        m.addItem(.sectionHeader(title: String(localized: "Search Entire History", comment: "History search menu section")))
        item(String(localized: "Message", comment: "History search mode: commit messages"), .message)
        item(String(localized: "Author", comment: "History search mode: author name or email"), .author)
        item(String(localized: "Changed Text", comment: "History search mode: text added or removed by a commit"), .content)
        filterField.searchMenuTemplate = m
    }

    @objc private func modeChanged(_ sender: NSMenuItem) {
        mode = SearchMode(rawValue: sender.tag) ?? .loaded
        updateSearchField()
        applySearch(submitted: true)
        view.window?.makeFirstResponder(filterField)
    }

    @objc private func searchSubmitted() { applySearch(submitted: true) }

    private func applySearch(submitted: Bool) {
        let text = filterField.stringValue.trimmingCharacters(in: .whitespaces), oldKey = loadKey
        if mode == .loaded { filter = text; query = "" }
        else if submitted || text.isEmpty { filter = ""; query = text }   // history searches wait for Return; clearing applies at once
        else { return }
        if loadKey != oldKey { reload(); listStateChanged() } else { refilter() }
    }

    override func listStateChanged() {
        let searching = !filter.isEmpty || !query.isEmpty
        statusLabel.isHidden = !(searching && shown.isEmpty)
        statusLabel.stringValue = loading ? String(localized: "Searching…", comment: "History list placeholder while a search runs")
            : String(localized: "No matching commits", comment: "History list placeholder when a search finds nothing")
    }

    override func rebuildShown() {
        let q = filter
        shown = q.isEmpty ? all : all.filter {
            $0.subject.localizedCaseInsensitiveContains(q) || $0.author.localizedCaseInsensitiveContains(q)
                || $0.sha.hasPrefix(q.lowercased()) || $0.shortSHA.hasPrefix(q.lowercased())
        }
    }

    func controlTextDidChange(_ obj: Notification) { applySearch(submitted: false) }

    override func rowHeight(_ row: Int) -> CGFloat { 44 }

    override func cell(for column: NSTableColumn?, row: Int) -> NSView? {
        let id = NSUserInterfaceItemIdentifier("historyCell")
        let cell = table.makeView(withIdentifier: id, owner: nil) as? HistoryCommitCell ?? { let c = HistoryCommitCell(); c.identifier = id; return c }()
        let c = shown[row]
        // Tags only: branch pills are left to the Graph (GitHub Desktop style).
        cell.configure(commit: c, badges: HistoryBadge.parse(c.refs, remoteNames: remoteNames).filter { $0.kind == .tag }, twoLine: true, unpushed: unpushed.contains(c.sha))
        return cell
    }
}
