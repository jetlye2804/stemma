import AppKit

/// One line of `git blame --line-porcelain` output.
nonisolated struct BlameLine: Sendable {
    var sha = "", author = "", summary = "", text = ""
    var date = Date.distantPast
    var line = 0
    var isUncommitted: Bool { sha.allSatisfy { $0 == "0" } }
}

nonisolated enum BlameParser {
    /// `--line-porcelain` repeats the commit headers before every line, so each line parses on its own.
    static func parse(_ out: String) -> [BlameLine] {
        var res: [BlameLine] = [], cur = BlameLine()
        for l in out.split(separator: "\n", omittingEmptySubsequences: false) {
            if l.hasPrefix("\t") { cur.text = String(l.dropFirst()); res.append(cur); cur = BlameLine(); continue }
            let parts = l.split(separator: " ", maxSplits: 1)
            guard let key = parts.first else { continue }
            let value = parts.count > 1 ? String(parts[1]) : ""
            switch key {
            case "author": cur.author = value
            case "author-time": cur.date = Date(timeIntervalSince1970: TimeInterval(value) ?? 0)
            case "summary": cur.summary = value
            default:
                // header: "<sha> <orig-line> <final-line> [<group-size>]"
                if cur.sha.isEmpty, key.count >= 40, key.allSatisfy(\.isHexDigit) {
                    cur.sha = String(key)
                    cur.line = value.split(separator: " ").dropFirst().first.flatMap { Int($0) } ?? 0
                }
            }
        }
        return res
    }
}

nonisolated extension GitClient {
    /// `rev == nil` blames the working copy (uncommitted lines get the all-zero SHA).
    func historyBlame(path: String, rev: String?) async throws -> [BlameLine] {
        BlameParser.parse(try await run(["blame", "--line-porcelain"] + (rev.map { [$0] } ?? []) + ["--", path]))
    }
}

/// "Blame" sheet: who last changed each line of a file, at a commit or in the working copy.
@MainActor final class HistoryBlameSheet: NSViewController, NSTableViewDataSource, NSTableViewDelegate {
    private let git: GitClient
    private let path: String
    private let rev: String?
    private var lines: [BlameLine] = []
    private let table = NSTableView()
    private let summary = NSTextField(labelWithString: "")
    private let message = NSTextField(wrappingLabelWithString: "")
    private let scroll = NSScrollView()
    private var task: Task<Void, Never>?
    private var initialSize = NSSize(width: 860, height: 560)
    private let mono = NSFont.monospacedSystemFont(ofSize: 11, weight: .regular)

    static func present(repo: Repo, path: String, rev: String?, on window: NSWindow?) {
        let sheet = HistoryBlameSheet(repo: repo, path: path, rev: rev)
        // Fit inside the parent (820×500 minimum window) while defaulting to a roomy 860×560.
        if let c = window?.contentLayoutRect.size { sheet.initialSize = NSSize(width: min(860, max(640, c.width - 40)), height: min(560, max(400, c.height - 60))) }
        BranchUI.presentSheet(sheet, resizable: true, on: window)
    }

    private init(repo: Repo, path: String, rev: String?) {
        git = repo.git; self.path = path; self.rev = rev
        super.init(nibName: nil, bundle: nil)
    }
    required init?(coder: NSCoder) { fatalError() }

    override func loadView() {
        let title = NSTextField(labelWithString: String(localized: "Blame “\(path)”", comment: "Blame sheet title; file path"))
        title.font = .systemFont(ofSize: 15, weight: .bold)
        title.lineBreakMode = .byTruncatingMiddle
        title.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        summary.font = .systemFont(ofSize: 12); summary.textColor = .secondaryLabelColor
        summary.stringValue = String(localized: "Loading…", comment: "Blame sheet status while loading")
        message.textColor = .secondaryLabelColor; message.isHidden = true
        message.setContentHuggingPriority(.init(1), for: .vertical)   // fills the table's place on error, keeping Close at the bottom

        for (id, width) in [("commit", 250.0), ("author", 170.0), ("line", 44.0), ("code", 400.0)] {
            let c = NSTableColumn(identifier: .init(id)); c.width = width
            c.resizingMask = id == "code" ? .autoresizingMask : .userResizingMask
            table.addTableColumn(c)
        }
        table.headerView = nil
        table.style = .plain
        table.rowHeight = 18
        table.intercellSpacing = NSSize(width: 8, height: 0)
        table.columnAutoresizingStyle = .lastColumnOnlyAutoresizingStyle
        table.dataSource = self; table.delegate = self
        scroll.documentView = table; scroll.hasVerticalScroller = true; scroll.borderType = .lineBorder

        let close = NSButton(title: String(localized: "Close", comment: "Button title"), target: self, action: #selector(closeSheet))
        close.keyEquivalent = "\r"
        let spacer = NSView(); spacer.setContentHuggingPriority(.init(1), for: .horizontal)
        let buttons = NSStackView(views: [spacer, close])

        let header = NSStackView(views: [title, summary]); header.orientation = .vertical; header.alignment = .leading; header.spacing = 2
        let stack = NSStackView(views: [header, scroll, message, buttons])
        stack.orientation = .vertical; stack.alignment = .leading; stack.spacing = 14
        stack.setCustomSpacing(20, after: message)
        stack.translatesAutoresizingMaskIntoConstraints = false
        let root = NSView(frame: NSRect(origin: .zero, size: initialSize))
        root.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: root.topAnchor, constant: 20), stack.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -20),
            stack.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 20), stack.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -20),
            scroll.widthAnchor.constraint(equalTo: stack.widthAnchor), buttons.widthAnchor.constraint(equalTo: stack.widthAnchor),
            header.widthAnchor.constraint(lessThanOrEqualTo: stack.widthAnchor),
            message.widthAnchor.constraint(equalTo: stack.widthAnchor),
            root.widthAnchor.constraint(greaterThanOrEqualToConstant: 640), root.heightAnchor.constraint(greaterThanOrEqualToConstant: 400),
        ])
        view = root
        preferredContentSize = root.frame.size
        load()
    }

    private func load() {
        let git = git, path = path, rev = rev
        task = Task {
            do {
                let l = try await git.historyBlame(path: path, rev: rev)
                guard !Task.isCancelled else { return }
                lines = l
                let at = rev.map { String(localized: "at \(String($0.prefix(7)))", comment: "Blame sheet: file as of commit; short SHA") }
                    ?? String(localized: "Working copy", comment: "Blame sheet: file as it is on disk")
                let commits = Set(l.map(\.sha)).count
                summary.stringValue = "\(at)  ·  " + String(localized: "\(l.count) lines from \(commits) commits", comment: "Blame sheet summary; line count, commit count")
                if l.isEmpty { showMessage(String(localized: "This file is empty.", comment: "Blame sheet empty state")) }
                table.reloadData()
            } catch is CancellationError {
            } catch {
                summary.stringValue = ""
                showMessage(error.localizedDescription)
            }
        }
    }

    private func showMessage(_ text: String) { message.stringValue = text; message.isHidden = false; scroll.isHidden = true }

    @objc private func closeSheet() { task?.cancel(); endSheet() }

    // MARK: Table

    private func startsBlock(_ row: Int) -> Bool { row == 0 || lines[row - 1].sha != lines[row].sha }

    func numberOfRows(in tableView: NSTableView) -> Int { lines.count }

    func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? {
        let v = BlameRowView(); v.separatorAbove = row > 0 && startsBlock(row); return v
    }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard let id = tableColumn?.identifier else { return nil }
        let cell = tableView.makeView(withIdentifier: id, owner: nil) as? NSTextField ?? {
            let f = NSTextField(labelWithString: ""); f.identifier = id; f.lineBreakMode = .byTruncatingTail; f.font = mono
            if id.rawValue == "line" { f.alignment = .right }
            return f
        }()
        let l = lines[row], first = startsBlock(row)
        cell.toolTip = nil
        cell.textColor = .labelColor
        switch id.rawValue {
        case "commit":
            guard first else { cell.stringValue = ""; break }
            if l.isUncommitted {
                cell.stringValue = String(localized: "Not Committed Yet", comment: "Blame: line changed in the working copy")
                cell.textColor = .systemOrange
            } else {
                let s = NSMutableAttributedString(string: String(l.sha.prefix(7)) + "  ", attributes: [.font: mono, .foregroundColor: NSColor.secondaryLabelColor])
                s.append(NSAttributedString(string: l.summary, attributes: [.font: NSFont.systemFont(ofSize: 11), .foregroundColor: NSColor.labelColor]))
                cell.attributedStringValue = s
                cell.toolTip = "\(l.sha)\n\(l.author), \(HistoryFormat.absolute.string(from: l.date))\n\n\(l.summary)"
            }
        case "author":
            cell.stringValue = first && !l.isUncommitted ? "\(l.author) · \(HistoryFormat.ago(l.date))" : ""
            cell.font = .systemFont(ofSize: 11); cell.textColor = .secondaryLabelColor
        case "line":
            cell.stringValue = String(l.line); cell.textColor = .tertiaryLabelColor
        default:
            cell.stringValue = l.text.replacingOccurrences(of: "\t", with: "    ")
        }
        return cell
    }
}

/// Thin line above the first row of each commit's run of lines.
private final class BlameRowView: NSTableRowView {
    var separatorAbove = false
    override func drawBackground(in dirtyRect: NSRect) {
        super.drawBackground(in: dirtyRect)
        guard separatorAbove else { return }
        NSColor.separatorColor.setFill()
        NSRect(x: 0, y: 0, width: bounds.width, height: 1).fill()
    }
    override var isFlipped: Bool { true }
}
