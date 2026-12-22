import AppKit

/// Read-only "<default>...<branch>" comparison: changed files (left) and their diff (right). Close with Esc / Return.
@MainActor final class WorktreeCompareSheet: NSViewController, NSTableViewDataSource, NSTableViewDelegate {
    private let git: GitClient
    private let base: String
    private let ref: String
    private let refTitle: String
    private var files: [FileChange] = []
    private let table = NSTableView()
    private let diffView = DiffView()
    private let summary = NSTextField(labelWithString: "")
    private var task: Task<Void, Never>?

    init(repo: Repo, base: String, ref: String, refTitle: String) {
        git = repo.git
        (self.base, self.ref, self.refTitle) = (base, ref, refTitle)
        super.init(nibName: nil, bundle: nil)
        preferredContentSize = NSSize(width: 860, height: 560)
    }
    required init?(coder: NSCoder) { fatalError() }

    override func loadView() {
        let title = NSTextField(labelWithString: String(localized: "Compare “\(base)” with “\(refTitle)”", comment: "Compare sheet title; default branch and worktree branch"))
        title.font = .systemFont(ofSize: 15, weight: .bold)
        summary.textColor = .secondaryLabelColor
        summary.font = .systemFont(ofSize: 12)
        summary.stringValue = String(localized: "Loading…", comment: "Compare sheet status while loading")

        table.addTableColumn(NSTableColumn(identifier: .init("f")))
        table.headerView = nil
        table.style = .inset
        table.rowHeight = 26
        table.dataSource = self
        table.delegate = self
        let list = NSScrollView()
        list.documentView = table
        list.hasVerticalScroller = true
        list.drawsBackground = false
        list.widthAnchor.constraint(greaterThanOrEqualToConstant: 220).isActive = true

        let split = NSSplitView()
        split.isVertical = true
        split.dividerStyle = .thin
        split.addArrangedSubview(list)
        split.addArrangedSubview(diffView)
        split.setHoldingPriority(.init(260), forSubviewAt: 0)

        let close = NSButton(title: String(localized: "Close", comment: "Button title"), target: self, action: #selector(closeSheet))
        close.keyEquivalent = "\r"
        let spacer = NSView()
        spacer.setContentHuggingPriority(.init(1), for: .horizontal)
        let buttons = NSStackView(views: [spacer, close])

        let header = NSStackView(views: [title, summary])
        header.orientation = .vertical
        header.alignment = .leading
        header.spacing = 2
        let stack = NSStackView(views: [header, split, buttons])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 14
        stack.setCustomSpacing(20, after: split)
        stack.translatesAutoresizingMaskIntoConstraints = false
        let root = NSView()
        root.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: root.topAnchor, constant: 20), stack.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -20),
            stack.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 20), stack.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -20),
            split.widthAnchor.constraint(equalTo: stack.widthAnchor), buttons.widthAnchor.constraint(equalTo: stack.widthAnchor),
            root.widthAnchor.constraint(equalToConstant: 860), root.heightAnchor.constraint(equalToConstant: 560),
        ])
        view = root
        diffView.show(message: String(localized: "Loading…", comment: "Compare sheet status while loading"))
        Task {
            let range = "\(base)...\(ref)"
            do { files = try await git.files(inRange: range) } catch { diffView.show(message: error.localizedDescription); summary.stringValue = ""; return }
            summary.stringValue = files.isEmpty
                ? String(localized: "No differences", comment: "Compare sheet summary")
                : String(localized: "\(files.count) changed files since the common ancestor", comment: "Compare sheet summary; number of files")
            table.reloadData()
            if files.isEmpty { diffView.show(message: String(localized: "“\(refTitle)” has nothing that isn't already in “\(base)”.", comment: "Compare sheet empty state")) }
            else { table.selectRowIndexes([0], byExtendingSelection: false) }
        }
    }

    @objc private func closeSheet() { task?.cancel(); endSheet() }

    func numberOfRows(in tableView: NSTableView) -> Int { files.count }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let cell = ChangesFileCell()
        cell.checkbox.isHidden = true
        cell.configure(files[row], state: .off)
        return cell
    }

    func tableViewSelectionDidChange(_ notification: Notification) {
        guard files.indices.contains(table.selectedRow) else { return }
        let path = files[table.selectedRow].path
        task?.cancel()
        task = Task {
            let text = (try? await git.diff(range: "\(base)...\(ref)", path: path)) ?? ""
            guard !Task.isCancelled else { return }
            diffView.show(diff: text)
        }
    }
}
