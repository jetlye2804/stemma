import AppKit

/// PR "Diff" mode: changed files (left) | the selected file's diff (right). The whole `gh pr diff` is fetched once and split
/// per file here, so a big PR only ever lays out and highlights one file at a time.
final class PRDiffPane: NSView, NSTableViewDataSource, NSTableViewDelegate {
    private let table = NSTableView()
    private let filesScroll = NSScrollView()
    private let diffView = DiffView()
    private let split = HistorySplitView()
    private var files: [(file: FileChange, diff: String)] = []

    override init(frame: NSRect) {
        super.init(frame: frame)
        table.addTableColumn(NSTableColumn(identifier: .init("f")))
        table.headerView = nil; table.style = .inset; table.rowHeight = 26
        table.usesAlternatingRowBackgroundColors = true
        table.columnAutoresizingStyle = .uniformColumnAutoresizingStyle
        table.dataSource = self; table.delegate = self
        filesScroll.documentView = table; filesScroll.hasVerticalScroller = true; filesScroll.drawsBackground = false
        filesScroll.widthAnchor.constraint(greaterThanOrEqualToConstant: 140).isActive = true
        diffView.widthAnchor.constraint(greaterThanOrEqualToConstant: 200).isActive = true
        split.isVertical = true; split.dividerStyle = .thin
        split.addArrangedSubview(filesScroll); split.addArrangedSubview(diffView)
        split.initialPositions = [180]
        split.translatesAutoresizingMaskIntoConstraints = false
        addSubview(split)
        NSLayoutConstraint.activate([
            split.topAnchor.constraint(equalTo: topAnchor), split.bottomAnchor.constraint(equalTo: bottomAnchor),
            split.leadingAnchor.constraint(equalTo: leadingAnchor), split.trailingAnchor.constraint(equalTo: trailingAnchor),
        ])
    }
    required init?(coder: NSCoder) { fatalError() }

    func show(message: String) {
        files = []; table.reloadData()
        table.usesAlternatingRowBackgroundColors = false   // an empty table would still draw zebra stripes
        diffView.show(message: message)
    }

    func show(diff: String) {
        files = Self.split(diff)
        table.reloadData()
        table.usesAlternatingRowBackgroundColors = !files.isEmpty
        if files.isEmpty { diffView.show(diff: diff) } else { table.selectRowIndexes([0], byExtendingSelection: false) }
    }

    /// Splits a multi-file unified diff at each `diff --git` header; status from the header lines.
    nonisolated static func split(_ diff: String) -> [(file: FileChange, diff: String)] {
        var out: [(FileChange, String)] = []
        var start: String.Index?
        func flush(_ end: String.Index) {
            guard let s = start else { return }
            let chunk = String(diff[s ..< end])
            let header = chunk.split(separator: "\n", maxSplits: 10, omittingEmptySubsequences: false).prefix(10)
                .prefix { !$0.hasPrefix("@@") }   // header lines before the first hunk
            let path = header.first.map { String($0.components(separatedBy: " b/").last ?? "") } ?? ""
            let status: Character = header.contains { $0.hasPrefix("new file") } ? "A"
                : header.contains { $0.hasPrefix("deleted file") } ? "D"
                : header.contains { $0.hasPrefix("rename from") } ? "R" : "M"
            let old = header.first { $0.hasPrefix("rename from ") }.map { String($0.dropFirst(12)) }
            out.append((FileChange(path: path, oldPath: old, index: status, worktree: "."), chunk))
        }
        var i = diff.startIndex
        while i < diff.endIndex {
            let lineEnd = diff[i...].firstIndex(of: "\n").map { diff.index(after: $0) } ?? diff.endIndex
            if diff[i ..< lineEnd].hasPrefix("diff --git ") { flush(i); start = i }
            i = lineEnd
        }
        flush(diff.endIndex)
        return out
    }

    func numberOfRows(in tableView: NSTableView) -> Int { files.count }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let id = NSUserInterfaceItemIdentifier("prFile")
        let cell = tableView.makeView(withIdentifier: id, owner: nil) as? ChangesFileCell ?? { let c = ChangesFileCell(); c.identifier = id; return c }()
        cell.checkbox.isHidden = true
        cell.configure(files[row].file, state: .off)
        return cell
    }

    func tableViewSelectionDidChange(_ notification: Notification) {
        guard files.indices.contains(table.selectedRow) else { return }
        diffView.show(diff: files[table.selectedRow].diff)
    }
}
