import AppKit

/// "Clean Up Merged Worktrees": lists worktrees whose branch is merged into the local default branch and that have no
/// uncommitted changes (untracked files count). Never lists the main worktree, this window's worktree, detached or
/// locked worktrees, missing folders (use Prune), or worktrees still sitting on the default branch's tip (just created).
@MainActor final class WorktreeCleanupSheet: NSViewController, NSTableViewDataSource, NSTableViewDelegate {
    struct Candidate { var worktree: Worktree; var info: WorktreeInfo; var checked = true }

    private let repo: Repo
    private weak var host: NSWindow?
    private var items: [Candidate]
    private let defaultBranch: String
    private let skippedFresh: Int
    private let table = NSTableView()
    private let deleteBranches = NSButton(checkboxWithTitle: String(localized: "Also delete their branches", comment: "Checkbox in the worktree cleanup sheet"), target: nil, action: nil)
    private let primary = NSButton()

    /// Scans first (cheap, concurrency-limited), then presents; shows an alert when there is nothing to clean up.
    static func present(repo: Repo, window: NSWindow?) async {
        let git = repo.git
        guard let def = await git.localDefaultBranch(), let all = try? await git.worktrees() else {
            await Alerts.ask(String(localized: "No default branch found", comment: "Alert title"),
                               String(localized: "This repository has neither a “main” nor a “master” branch to compare with.", comment: "Alert message"), on: window)
            return
        }
        let locked = await git.lockedWorktreePaths()
        var found: [Candidate] = []
        var fresh = 0
        for w in all where !w.isMain && !w.isBare && w.branch != nil && w.branch != def && !locked.contains(w.path) && !WorktreeActions.same(w.path, repo.path) {
            let info = await git.worktreeInfo(w, defaultBranch: def)
            guard !info.missing, info.merged, info.changes == 0 else { continue }
            if info.atDefaultTip { fresh += 1; continue }   // nothing committed yet: likely a just-started agent, not finished work
            found.append(Candidate(worktree: w, info: info))
        }
        guard !found.isEmpty else {
            await Alerts.ask(String(localized: "No merged worktrees to clean up", comment: "Alert title"),
                               String(localized: "Worktrees show up here when their branch is merged into “\(def)” and they have no uncommitted changes.", comment: "Alert message; default branch name"),
                               style: .informational, on: window)
            return
        }
        BranchUI.presentSheet(WorktreeCleanupSheet(repo: repo, window: window, items: found, defaultBranch: def, skippedFresh: fresh), on: window)
    }

    init(repo: Repo, window: NSWindow?, items: [Candidate], defaultBranch: String, skippedFresh: Int) {
        self.repo = repo
        host = window
        self.items = items
        self.defaultBranch = defaultBranch
        self.skippedFresh = skippedFresh
        super.init(nibName: nil, bundle: nil)
    }
    required init?(coder: NSCoder) { fatalError() }

    override func loadView() {
        let title = NSTextField(labelWithString: String(localized: "Clean Up Merged Worktrees", comment: "Sheet title"))
        title.font = .systemFont(ofSize: 15, weight: .bold)
        let sub = NSTextField(wrappingLabelWithString: String(localized: "Branches merged into “\(defaultBranch)”, with no uncommitted changes.", comment: "Cleanup sheet subtitle; default branch name"))
        sub.font = .systemFont(ofSize: 12)
        sub.textColor = .secondaryLabelColor
        sub.preferredMaxLayoutWidth = 480
        let header = NSStackView(views: [title, sub])
        header.orientation = .vertical
        header.alignment = .leading
        header.spacing = 2

        table.addTableColumn(NSTableColumn(identifier: .init("w")))
        table.headerView = nil
        table.style = .inset
        table.rowHeight = 36
        table.dataSource = self
        table.delegate = self
        let scroll = NSScrollView()
        scroll.documentView = table
        scroll.hasVerticalScroller = true
        scroll.borderType = .bezelBorder
        scroll.heightAnchor.constraint(equalToConstant: CGFloat(min(items.count, 7)) * 36 + 12).isActive = true

        var rows: [NSView] = [header, scroll, deleteBranches]
        if skippedFresh > 0 {
            let note = BranchUI.iconLabel("info.circle.fill", String(localized: "\(skippedFresh) worktrees without commits of their own were skipped.", comment: "Cleanup sheet note; count of just-created worktrees"), size: 12)
            (note.arrangedSubviews.first as? NSImageView)?.contentTintColor = .systemBlue
            (note.arrangedSubviews.last as? NSTextField)?.font = .systemFont(ofSize: 12)
            rows.append(note)
        }
        let cancel = NSButton(title: String(localized: "Cancel", comment: "Button title"), target: self, action: #selector(cancel))
        cancel.keyEquivalent = "\u{1b}"
        primary.target = self
        primary.action = #selector(run)
        primary.keyEquivalent = "\r"
        let spacer = NSView()
        spacer.setContentHuggingPriority(.init(1), for: .horizontal)
        let buttons = NSStackView(views: [spacer, cancel, primary])
        buttons.spacing = 10
        rows.append(buttons)
        let stack = NSStackView(views: rows)
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 14
        stack.setCustomSpacing(20, after: rows[rows.count - 2])
        stack.setCustomSpacing(10, after: header)
        stack.translatesAutoresizingMaskIntoConstraints = false
        let root = NSView()
        root.addSubview(stack)
        var constraints = [
            stack.topAnchor.constraint(equalTo: root.topAnchor, constant: 20), stack.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -20),
            stack.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 20), stack.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -20),
            root.widthAnchor.constraint(equalToConstant: 520),
        ]
        for v in [scroll, buttons, header] { constraints.append(v.widthAnchor.constraint(equalTo: stack.widthAnchor)) }
        NSLayoutConstraint.activate(constraints)
        view = root
        updatePrimary()
    }

    private var checkedCount: Int { items.filter(\.checked).count }

    private func updatePrimary() {
        primary.title = String(localized: "Remove \(checkedCount) Worktrees", comment: "Cleanup sheet primary button; number of checked worktrees")
        primary.isEnabled = checkedCount > 0
    }

    func numberOfRows(in tableView: NSTableView) -> Int { items.count }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let item = items[row]
        let w = item.worktree
        let box = NSButton(checkboxWithTitle: "", target: self, action: #selector(toggled(_:)))
        box.tag = row
        box.state = item.checked ? .on : .off
        let icon = NSImageView(image: NSImage(systemSymbolName: "square.stack.3d.up", accessibilityDescription: nil) ?? NSImage())
        icon.contentTintColor = .systemIndigo
        icon.imageScaling = .scaleNone
        icon.symbolConfiguration = .init(pointSize: 13, weight: .regular)
        let name = NSTextField(labelWithString: WorktreeText.title(w))
        name.font = .systemFont(ofSize: 13, weight: .semibold)
        name.lineBreakMode = .byTruncatingTail
        let folder = NSTextField(labelWithString: (w.path as NSString).abbreviatingWithTildeInPath)
        folder.font = .systemFont(ofSize: 11)
        folder.textColor = .secondaryLabelColor
        folder.lineBreakMode = .byTruncatingMiddle
        let text = NSStackView(views: [name, folder])
        text.orientation = .vertical
        text.alignment = .leading
        text.spacing = 0
        text.setContentCompressionResistancePriority(.init(1), for: .horizontal)
        let check = NSImageView(image: NSImage(systemSymbolName: "checkmark.circle.fill", accessibilityDescription: String(localized: "Merged", comment: "Accessibility label for the merged checkmark")) ?? NSImage())
        check.contentTintColor = .systemGreen
        let cell = NSTableCellView()
        let stack = NSStackView(views: [box, icon, text, check])
        stack.spacing = 6
        stack.translatesAutoresizingMaskIntoConstraints = false
        cell.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 4), stack.trailingAnchor.constraint(equalTo: cell.trailingAnchor, constant: -4),
            stack.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
        ])
        cell.toolTip = w.path
        return cell
    }

    func tableView(_ tableView: NSTableView, shouldSelectRow row: Int) -> Bool { false }

    @objc private func toggled(_ sender: NSButton) {
        guard items.indices.contains(sender.tag) else { return }
        items[sender.tag].checked = sender.state == .on
        updatePrimary()
    }

    @objc private func cancel() { endSheet() }

    /// Sequential removals; each one is re-verified (still merged, still clean) right before it runs.
    @objc private func run() {
        let picked = items.filter(\.checked).map(\.worktree)
        let alsoBranches = deleteBranches.state == .on
        let (repo, host, def) = (repo, host, defaultBranch)
        endSheet()
        Task {
            let git = repo.git
            var removed = 0
            var problems: [String] = []
            for w in picked {
                let name = WorktreeActions.folderName(w)
                let info = await git.worktreeInfo(w, defaultBranch: def)
                guard info.merged, info.changes == 0, !info.missing else {
                    problems.append(String(localized: "\(name): changed since the scan, skipped", comment: "Cleanup result line; worktree folder name"))
                    continue
                }
                do {
                    try await git.removeWorktree(path: w.path)   // never forced
                    WorktreeActions.forget(path: w.path)
                    removed += 1
                    if alsoBranches, let b = w.branch { try await git.deleteBranch(b, force: true) }   // verified merged above
                } catch {
                    problems.append("\(name): \(error.localizedDescription)")
                }
            }
            repo.notifyChanged()
            await Alerts.ask(String(localized: "Removed \(removed) of \(picked.count) worktrees", comment: "Cleanup result alert title"),
                               problems.joined(separator: "\n"), style: problems.isEmpty ? .informational : .warning, on: host)
        }
    }
}
