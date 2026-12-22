import AppKit

/// SourceTree-style graph: lanes | description (ref badges + subject) | commit | author | date, detail below.
final class GraphViewController: HistoryCommitListController {
    private let scopePopup = NSPopUpButton(frame: .zero, pullsDown: false)
    private let remotesToggle = NSButton(checkboxWithTitle: String(localized: "Show remote branches", comment: "Checkbox title"), target: nil, action: nil)
    private var scope = "all"          // "all" | "head" | branch name
    private var layout = GraphLayout()
    private var rows: [GraphRow] = []
    private var maxLanes = 1
    private var branchesGen = 0
    private var cachedBranches: [Branch] = []

    init() { super.init(detail: .sideBySide) }
    required init?(coder: NSCoder) { fatalError() }

    override var loadKey: String { scope + (showRemotes ? "|r" : "") }
    override var pageSize: Int { 1000 }
    override var sideBySide: Bool { false }
    override var splitPosition: CGFloat { 220 }
    override var detailToggleKey: String? { "Graph.detailHidden" }
    override var emptyHistoryTitle: String { String(localized: "No commits yet", comment: "Empty state title when the repository has no commits") }

    private var showRemotes: Bool { remotesToggle.state == .on }

    override func configureTable() {
        func col(_ id: String, _ title: String, _ w: CGFloat, min: CGFloat) {
            let c = NSTableColumn(identifier: .init(id)); c.width = w; c.minWidth = min
            c.headerCell = GraphHeaderCell(textCell: title)
            table.addTableColumn(c)
        }
        col("graph", String(localized: "Graph", comment: "Column header"), 80, min: 40); col("desc", String(localized: "Description", comment: "Column header"), 310, min: 160); col("sha", String(localized: "Commit", comment: "Column header"), 78, min: 60)
        col("author", String(localized: "Author", comment: "Column header"), 240, min: 70); col("date", String(localized: "Date", comment: "Column header"), 140, min: 100)
        table.tableColumns[1].resizingMask = [.autoresizingMask, .userResizingMask]
        table.columnAutoresizingStyle = .uniformColumnAutoresizingStyle
        table.style = .inset
        table.usesAlternatingRowBackgroundColors = true
        table.intercellSpacing = .zero
        table.usesAutomaticRowHeights = false
        table.rowHeight = 24
    }

    override func makeListPane() -> NSView {
        let pane = NSView()
        scopePopup.target = self; scopePopup.action = #selector(scopeChanged)
        scopePopup.controlSize = .small; scopePopup.font = .systemFont(ofSize: 11)
        remotesToggle.target = self; remotesToggle.action = #selector(remotesChanged)
        remotesToggle.state = .on; remotesToggle.controlSize = .small; remotesToggle.font = .systemFont(ofSize: 11)
        let label = NSTextField(labelWithString: String(localized: "Show:", comment: "Label text")); label.textColor = .secondaryLabelColor; label.font = .systemFont(ofSize: 11)
        let strip = NSStackView(views: [label, scopePopup, remotesToggle]); strip.spacing = 8
        scopePopup.widthAnchor.constraint(equalToConstant: 200).isActive = true
        strip.translatesAutoresizingMaskIntoConstraints = false
        scroll.translatesAutoresizingMaskIntoConstraints = false
        pane.addSubview(strip); pane.addSubview(scroll)
        pane.heightAnchor.constraint(greaterThanOrEqualToConstant: 120).isActive = true
        NSLayoutConstraint.activate([
            strip.topAnchor.constraint(equalTo: pane.safeAreaLayoutGuide.topAnchor, constant: 8),
            strip.leadingAnchor.constraint(equalTo: pane.leadingAnchor, constant: 20),
            strip.trailingAnchor.constraint(lessThanOrEqualTo: pane.trailingAnchor, constant: -20),
            scroll.topAnchor.constraint(equalTo: strip.bottomAnchor, constant: 8),
            scroll.bottomAnchor.constraint(equalTo: pane.bottomAnchor),
            scroll.leadingAnchor.constraint(equalTo: pane.leadingAnchor), scroll.trailingAnchor.constraint(equalTo: pane.trailingAnchor),
        ])
        populateScope(branches: [])
        return pane
    }

    // MARK: Scope

    override func logArgs() -> (revs: [String], extra: [String]) {
        switch scope {
        case "all": (["--branches", "--tags"] + (showRemotes ? ["--remotes"] : []) + ["HEAD"], ["--topo-order"])   // not --all: it drags in refs/stash
        case "head": (["HEAD"], ["--topo-order"])
        default: ([scope], ["--topo-order"])
        }
    }

    private func populateScope(branches: [Branch]) {
        let m = NSMenu()
        func item(_ title: String, _ value: String) {
            let i = NSMenuItem(title: title, action: nil, keyEquivalent: ""); i.representedObject = value; m.addItem(i)
        }
        item(String(localized: "All Branches", comment: "Graph scope popup item"), "all"); item(String(localized: "Current Branch", comment: "Graph scope popup item"), "head")
        let local = branches.filter { !$0.isRemote }, remote = branches.filter { $0.isRemote && !$0.name.hasSuffix("/HEAD") }
        if !local.isEmpty { m.addItem(.separator()); m.addItem(.sectionHeader(title: String(localized: "Local", comment: "Empty state or section text"))); local.forEach { item($0.name, $0.name) } }
        if showRemotes, !remote.isEmpty { m.addItem(.separator()); m.addItem(.sectionHeader(title: String(localized: "Remote", comment: "Empty state or section text"))); remote.forEach { item($0.name, $0.name) } }
        scopePopup.menu = m
        if let i = m.items.firstIndex(where: { ($0.representedObject as? String) == scope }) { scopePopup.selectItem(at: i) }
        else { scope = "all"; scopePopup.selectItem(at: 0) }
    }

    @objc private func scopeChanged() {
        scope = scopePopup.selectedItem?.representedObject as? String ?? "all"
        reload()
    }

    @objc private func remotesChanged() {
        // Decide the scope synchronously so the popup and the list can never disagree.
        if !showRemotes, cachedBranches.contains(where: { $0.isRemote && $0.name == scope }) { scope = "all" }
        populateScope(branches: cachedBranches)
        reload()
    }

    private func refreshBranches() {
        guard let repo else { return }
        branchesGen += 1
        let g = branchesGen
        Task {
            let b = (try? await repo.git.branches()) ?? []
            guard g == branchesGen else { return }
            cachedBranches = b
            let before = scope
            populateScope(branches: b)
            if scope != before { reload() }   // branch vanished: fall back to All Branches
        }
    }

    override func reload() {
        refreshBranches()
        super.reload()
    }

    override func revealMissing(_ sha: String) {
        guard scope != "all" || !showRemotes else { return }   // already the widest view: the commit isn't reachable
        scope = "all"; remotesToggle.state = .on
        populateScope(branches: cachedBranches)
        reload()
        reveal(sha: sha)
    }

    // MARK: Layout

    override func commitsReset() { layout = GraphLayout(); rows = []; maxLanes = 1 }

    override func commitsAppended(_ new: [Commit]) {
        // ponytail: layout runs on the main thread (microseconds per row); move to a Task if 50k+ commits matter
        let added = layout.append(new)
        rows += added
        let m = added.map(\.laneCount).max() ?? 1
        guard m > maxLanes || rows.count == added.count else { return }
        maxLanes = max(m, maxLanes)
        if let c = table.tableColumns.first {   // lanes width, but never narrower than the "Graph" header; user can widen, overflow lanes are cropped
            let header = ceil(c.headerCell.cellSize.width) + 24   // + inset-style header padding
            c.minWidth = header
            c.width = max(header, min(CGFloat(maxLanes), 8) * GraphLaneCell.laneWidth + GraphLaneCell.leftPad + 6)
        }
    }

    // MARK: Cells

    override func cell(for column: NSTableColumn?, row: Int) -> NSView? {
        let c = shown[row]
        switch column?.identifier.rawValue {
        case "graph":
            let id = NSUserInterfaceItemIdentifier("graphCell")
            let v = table.makeView(withIdentifier: id, owner: nil) as? GraphLaneCell ?? { let n = GraphLaneCell(); n.identifier = id; return n }()
            v.row = row < rows.count ? rows[row] : nil
            v.isHead = c.refs.contains { $0 == "HEAD" || $0.hasPrefix("HEAD ->") }
            v.needsDisplay = true
            return v
        case "desc":
            let id = NSUserInterfaceItemIdentifier("graphDesc")
            let v = table.makeView(withIdentifier: id, owner: nil) as? HistoryCommitCell ?? { let n = HistoryCommitCell(); n.identifier = id; return n }()
            v.configure(commit: c, badges: HistoryBadge.parse(c.refs, remoteNames: remoteNames, showRemotes: showRemotes), twoLine: false)
            return v
        case "sha": return textCell(c.shortSHA, id: "gSha", font: .monospacedSystemFont(ofSize: 11.5, weight: .regular), color: .secondaryLabelColor)
        case "author":   // name, then the email in a quieter colour; the tooltip shows "Name <email>" in full when the column is narrow
            let cell = textCell(c.author, id: "gAuthor")
            cell.toolTip = c.email.isEmpty ? c.author : "\(c.author) <\(c.email)>"
            if !c.email.isEmpty {
                let style = NSMutableParagraphStyle(); style.lineBreakMode = .byTruncatingTail
                let text = NSMutableAttributedString(string: c.author, attributes: [.foregroundColor: NSColor.labelColor])
                text.append(NSAttributedString(string: "  \(c.email)", attributes: [.foregroundColor: NSColor.secondaryLabelColor]))
                text.addAttributes([.font: NSFont.systemFont(ofSize: 12), .paragraphStyle: style], range: NSRange(location: 0, length: text.length))
                cell.textField?.attributedStringValue = text
            }
            return cell
        default: return textCell(HistoryFormat.compact.string(from: c.date), id: "gDate", color: .secondaryLabelColor)
        }
    }
}

/// Header title inset from the column divider so the text doesn't touch the separator line,
/// and lines up with the cell content below.
final class GraphHeaderCell: NSTableHeaderCell {
    override func drawInterior(withFrame cellFrame: NSRect, in controlView: NSView) {
        super.drawInterior(withFrame: cellFrame.insetBy(dx: 6, dy: 0).offsetBy(dx: 4, dy: 0), in: controlView)
    }
}
