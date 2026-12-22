import AppKit

/// Conflict resolution for merge / rebase / cherry-pick / revert: per-file use current / incoming, editor,
/// FileMerge, mark resolved; Continue and Abort for the whole operation.
enum ConflictsSheet {
    /// Presents the conflict resolver for `repo` as a sheet on `window`.
    @MainActor static func present(repo: Repo, on window: NSWindow) {
        if let s = window.attachedSheet, let existing = s.contentViewController as? ConflictsViewController { existing.refresh(); return }
        BranchUI.presentSheet(ConflictsViewController(repo: repo), resizable: true, on: window)
    }
}

@MainActor private final class ConflictsViewController: NSViewController, NSTableViewDataSource, NSTableViewDelegate {
    private let repo: Repo
    private var files: [FileChange] = []
    private var state = GitClient.OperationState.none
    private var current = "HEAD", incoming = String(localized: "incoming", comment: "Placeholder name for the incoming side of a conflict")
    private var busy = false
    private let titleLabel = NSTextField(wrappingLabelWithString: "")
    private let sidesLabel = NSTextField(labelWithString: "")
    private let countLabel = NSTextField(labelWithString: "")
    private let table = NSTableView()
    private let empty = NSTextField(labelWithString: String(localized: "All conflicts resolved", comment: "Label text"))
    private let continueButton = NSButton()
    private let abortButton = NSButton()
    private let closeButton = NSButton(title: String(localized: "Close", comment: "Button or title text"), target: nil, action: nil)
    /// Conflicts with no merge/rebase/... in progress (stash pop): no Continue/Abort, just "Done".
    private var isStashVariant = false
    private var seenFirstRefresh = false
    private var generation = 0

    init(repo: Repo) {
        self.repo = repo
        super.init(nibName: nil, bundle: nil)
        let nc = NotificationCenter.default
        nc.addObserver(self, selector: #selector(refresh), name: NSApplication.didBecomeActiveNotification, object: nil)
    }
    required init?(coder: NSCoder) { fatalError() }

    /// During a rebase git's "ours" is the branch being rebased onto, "theirs" the commit being replayed.
    private var oursIsCurrent: Bool { state != .rebase }

    override func loadView() {
        titleLabel.font = .systemFont(ofSize: 15, weight: .semibold)
        sidesLabel.textColor = .secondaryLabelColor
        sidesLabel.lineBreakMode = .byTruncatingMiddle
        countLabel.textColor = .secondaryLabelColor

        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("c"))
        table.addTableColumn(column)
        table.headerView = nil
        table.style = .inset
        table.rowHeight = 48
        table.dataSource = self
        table.delegate = self
        table.allowsEmptySelection = true
        let scroll = NSScrollView()
        scroll.documentView = table
        scroll.hasVerticalScroller = true
        scroll.borderType = .noBorder
        scroll.drawsBackground = false
        let box = ChangesFieldBox(content: scroll)
        empty.textColor = .secondaryLabelColor
        empty.stringValue = String(localized: "All conflicts resolved", comment: "Label text")

        abortButton.title = String(localized: "Abort…", comment: "Button or title text")
        abortButton.target = self
        abortButton.action = #selector(abort)
        continueButton.title = String(localized: "Continue", comment: "Button or title text")
        continueButton.target = self
        continueButton.action = #selector(continueOp)
        continueButton.keyEquivalent = "\r"
        let spacer = NSView()
        spacer.setContentHuggingPriority(.init(1), for: .horizontal)
        closeButton.target = self
        closeButton.action = #selector(closeSheet)
        closeButton.keyEquivalent = "\u{1b}"
        let footer = NSStackView(views: [countLabel, spacer, closeButton, abortButton, continueButton])
        footer.spacing = 8

        let header = NSStackView(views: [titleLabel, sidesLabel])
        header.orientation = .vertical
        header.alignment = .leading
        header.spacing = 4
        for v in [header, box, empty, footer] { v.translatesAutoresizingMaskIntoConstraints = false }
        let root = NSView()
        [header, box, empty, footer].forEach(root.addSubview)
        let width = root.widthAnchor.constraint(equalToConstant: 700)
        let height = root.heightAnchor.constraint(equalToConstant: 420)
        width.priority = .init(999); height.priority = .init(999)
        NSLayoutConstraint.activate([
            width, height,
            root.widthAnchor.constraint(greaterThanOrEqualToConstant: 560), root.heightAnchor.constraint(greaterThanOrEqualToConstant: 300),
            header.topAnchor.constraint(equalTo: root.topAnchor, constant: 20),
            titleLabel.widthAnchor.constraint(lessThanOrEqualTo: header.widthAnchor),
            header.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 20), header.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -20),
            box.topAnchor.constraint(equalTo: header.bottomAnchor, constant: 12),
            box.leadingAnchor.constraint(equalTo: header.leadingAnchor), box.trailingAnchor.constraint(equalTo: header.trailingAnchor),
            box.bottomAnchor.constraint(equalTo: footer.topAnchor, constant: -12),
            empty.centerXAnchor.constraint(equalTo: box.centerXAnchor), empty.centerYAnchor.constraint(equalTo: box.centerYAnchor),
            footer.leadingAnchor.constraint(equalTo: header.leadingAnchor), footer.trailingAnchor.constraint(equalTo: header.trailingAnchor),
            footer.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -20),
        ])
        view = root
        refresh()
    }

    // MARK: Data

    @objc func refresh() {
        guard isViewLoaded else { return }
        generation += 1
        let g = generation
        Task {
            let git = repo.git
            let st = try? await git.status()
            let op = await git.operationState()
            let ctx = await Self.context(git, op)
            guard g == generation else { return }
            state = op
            (current, incoming) = ctx
            files = st?.conflicted ?? []
            if !seenFirstRefresh { seenFirstRefresh = true; isStashVariant = op == .none }
            if op == .none && !isStashVariant { endSheet(); repo.notifyChanged(); return }
            continueButton.isHidden = isStashVariant
            abortButton.isHidden = isStashVariant
            closeButton.title = isStashVariant ? String(localized: "Done", comment: "Button or title text") : String(localized: "Close", comment: "User-visible text in branch, sync or conflict UI")
            if isStashVariant { closeButton.keyEquivalent = "\r" }
            closeButton.toolTip = isStashVariant ? nil : String(localized: "Close; the operation stays in progress (click the branch button to reopen)", comment: "Tooltip")
            titleLabel.stringValue = isStashVariant ? (files.isEmpty ? String(localized: "All conflicts are resolved.", comment: "Label text") : String(localized: "Resolve the conflicts from applying the stash", comment: "User-visible text in branch, sync or conflict UI")) : Self.title(op, current, incoming, files.isEmpty)
            sidesLabel.stringValue = String(localized: "Current branch: \(current)    Incoming: \(incoming)", comment: "Label text")
            countLabel.stringValue = busy ? String(localized: "Working…", comment: "Label text") : files.isEmpty ? String(localized: "No conflicts left", comment: "User-visible text in branch, sync or conflict UI") : String(localized: "\(files.count) conflicted files", comment: "User-visible text in branch, sync or conflict UI")
            continueButton.isEnabled = files.isEmpty && !busy
            abortButton.isEnabled = !busy
            empty.isHidden = !files.isEmpty
            table.reloadData()
        }
    }

    private static func what(_ op: GitClient.OperationState, _ cur: String, _ inc: String) -> String {
        switch op {
        case .merge: String(localized: "the merge of \(inc) into \(cur)", comment: "User-visible text in branch, sync or conflict UI")
        case .rebase: String(localized: "the rebase of \(cur) onto \(inc)", comment: "User-visible text in branch, sync or conflict UI")
        case .cherryPick: String(localized: "the cherry-pick of \(inc) onto \(cur)", comment: "User-visible text in branch, sync or conflict UI")
        case .revert: String(localized: "the revert of \(inc) on \(cur)", comment: "User-visible text in branch, sync or conflict UI")
        case .none: String(localized: "the operation", comment: "User-visible text in branch, sync or conflict UI")
        }
    }

    private static func title(_ op: GitClient.OperationState, _ cur: String, _ inc: String, _ done: Bool) -> String {
        let what = Self.what(op, cur, inc)
        return done ? String(localized: "All conflicts are resolved. Continue \(what).", comment: "User-visible text in branch, sync or conflict UI") : String(localized: "Resolve conflicts to continue \(what)", comment: "User-visible text in branch, sync or conflict UI")
    }

    /// (current branch, incoming) display names.
    private static func context(_ git: GitClient, _ op: GitClient.OperationState) async -> (String, String) {
        guard let dir = try? await git.gitDir() else { return ("HEAD", String(localized: "incoming", comment: "Placeholder name for the incoming side of a conflict")) }
        func read(_ p: String) -> String? {
            (try? String(contentsOf: dir.appendingPathComponent(p), encoding: .utf8))?.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        let head = await git.currentBranch() ?? "HEAD"
        switch op {
        case .merge:
            if let msg = read("MERGE_MSG")?.split(separator: "\n").first, let a = msg.firstIndex(of: "'"),
               let b = msg[msg.index(after: a)...].firstIndex(of: "'") { return (head, String(msg[msg.index(after: a)..<b])) }
            return (head, await git.nameRev("MERGE_HEAD"))
        case .rebase:
            let name = (read("rebase-merge/head-name") ?? read("rebase-apply/head-name") ?? "").replacingOccurrences(of: "refs/heads/", with: "")
            let onto = read("rebase-merge/onto") ?? read("rebase-apply/onto")
            return (name.isEmpty ? head : name, onto == nil ? String(localized: "base", comment: "Placeholder name for the rebase base when unknown") : await git.nameRev(onto!))
        case .cherryPick: return (head, String((read("CHERRY_PICK_HEAD") ?? "commit").prefix(7)))
        case .revert: return (head, String((read("REVERT_HEAD") ?? "commit").prefix(7)))
        case .none: return (head, String(localized: "stash", comment: "Name of the incoming side when applying a stash"))
        }
    }

    private func describe(_ f: FileChange) -> String {
        let cur = String(localized: "current branch", comment: "User-visible text in branch, sync or conflict UI"), inc = String(localized: "incoming", comment: "Placeholder name for the incoming side of a conflict")
        let (ours, theirs) = oursIsCurrent ? (cur, inc) : (inc, cur)
        switch (f.index, f.worktree) {
        case ("U", "U"): return String(localized: "Modified in both", comment: "User-visible text in branch, sync or conflict UI")
        case ("A", "A"): return String(localized: "Added in both", comment: "User-visible text in branch, sync or conflict UI")
        case ("D", "D"): return String(localized: "Deleted in both", comment: "User-visible text in branch, sync or conflict UI")
        case ("D", "U"): return String(localized: "Deleted in \(ours), modified in \(theirs)", comment: "User-visible text in branch, sync or conflict UI")
        case ("U", "D"): return String(localized: "Modified in \(ours), deleted in \(theirs)", comment: "User-visible text in branch, sync or conflict UI")
        case ("A", "U"): return String(localized: "Added in \(ours)", comment: "User-visible text in branch, sync or conflict UI")
        case ("U", "A"): return String(localized: "Added in \(theirs)", comment: "User-visible text in branch, sync or conflict UI")
        default: return String(localized: "Conflicted", comment: "User-visible text in branch, sync or conflict UI")
        }
    }

    // MARK: Table

    func numberOfRows(in tableView: NSTableView) -> Int { files.count }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let f = files[row]
        let warn = NSImageView(image: NSImage(systemSymbolName: "exclamationmark.triangle.fill", accessibilityDescription: String(localized: "Conflicted", comment: "Accessibility description")) ?? NSImage())
        warn.contentTintColor = .systemRed
        let name = NSTextField(labelWithString: (f.path as NSString).lastPathComponent)
        name.font = .systemFont(ofSize: 13, weight: .medium)
        name.lineBreakMode = .byTruncatingMiddle
        let dir = (f.path as NSString).deletingLastPathComponent
        let sub = NSTextField(labelWithString: (dir.isEmpty ? "" : dir + " · ") + describe(f))
        sub.font = .systemFont(ofSize: 11)
        sub.textColor = .secondaryLabelColor
        sub.lineBreakMode = .byTruncatingMiddle
        let text = NSStackView(views: [name, sub])
        text.orientation = .vertical
        text.alignment = .leading
        text.spacing = 1
        text.setContentCompressionResistancePriority(.init(250), for: .horizontal)
        text.setContentHuggingPriority(.init(1), for: .horizontal)

        func button(_ t: String, _ a: Selector, tip: String) -> NSButton {
            let b = NSButton(title: t, target: self, action: a)
            b.controlSize = .small
            b.bezelStyle = .rounded
            b.tag = row
            b.toolTip = tip
            return b
        }
        let mine = button(String(localized: "Use Current", comment: "User-visible text in branch, sync or conflict UI"), #selector(useCurrent(_:)), tip: String(localized: "Keep the version from the current branch (\(current))", comment: "Tooltip"))
        let theirs = button(String(localized: "Use Incoming", comment: "User-visible text in branch, sync or conflict UI"), #selector(useIncoming(_:)), tip: String(localized: "Take the incoming version (\(incoming))", comment: "Tooltip"))
        let merge = button(String(localized: "Merge…", comment: "Conflict row button: open the built-in merge editor"), #selector(openMergeEditor(_:)), tip: String(localized: "Resolve the conflicts one by one in the merge editor", comment: "Tooltip"))
        merge.isEnabled = (f.index == "U" && f.worktree == "U") || (f.index == "A" && f.worktree == "A")   // both sides still have the file
        merge.setAccessibilityIdentifier("conflicts.merge.\(f.path)")
        let more = NSPopUpButton(frame: .zero, pullsDown: true)
        more.controlSize = .small
        more.addItem(withTitle: "")
        more.item(at: 0)?.image = NSImage(systemSymbolName: "ellipsis.circle", accessibilityDescription: String(localized: "More", comment: "Accessibility description"))
        for (t, a) in [(String(localized: "Open in Editor", comment: "User-visible text in branch, sync or conflict UI"), #selector(openEditor(_:))), (String(localized: "Open in FileMerge", comment: "User-visible text in branch, sync or conflict UI"), #selector(openMergeTool(_:))), (String(localized: "Mark as Resolved", comment: "User-visible text in branch, sync or conflict UI"), #selector(markResolved(_:)))] {
            let m = NSMenuItem(title: t, action: a, keyEquivalent: "")
            m.target = self
            m.tag = row
            if a == #selector(openMergeTool(_:)) { m.isEnabled = FileManager.default.isExecutableFile(atPath: "/usr/bin/opendiff") }
            more.menu?.addItem(m)
        }
        more.isBordered = false
        let cell = NSStackView(views: [warn, text, merge, mine, theirs, more])
        cell.spacing = 8
        cell.distribution = .fill
        cell.edgeInsets = NSEdgeInsets(top: 0, left: 4, bottom: 0, right: 4)
        return cell
    }

    // MARK: Per-file actions

    private func file(_ sender: Any?) -> FileChange? {
        let row = (sender as? NSControl)?.tag ?? (sender as? NSMenuItem)?.tag ?? -1
        return files.indices.contains(row) ? files[row] : nil
    }

    private func resolve(_ f: FileChange, side: String) {
        Task {
            let git = repo.git
            do {
                let r = try await git.runRaw(["checkout", side, "--", f.path])
                if r.status != 0 {
                    guard r.err.contains("does not have") else { throw GitError(args: ["checkout"], status: r.status, message: r.err) }
                    try await git.run("rm", "--", f.path)   // that side deleted the file: resolution is deletion
                } else {
                    try await git.run("add", "--", f.path)
                }
            } catch { await Alerts.fail(String(localized: "Couldn't resolve \(f.path)", comment: "Alert text"), error, on: view.window) }
            repo.notifyChanged()
            refresh()
        }
    }

    @objc private func useCurrent(_ s: Any?) { if let f = file(s) { resolve(f, side: oursIsCurrent ? "--ours" : "--theirs") } }
    @objc private func useIncoming(_ s: Any?) { if let f = file(s) { resolve(f, side: oursIsCurrent ? "--theirs" : "--ours") } }

    @objc private func openMergeEditor(_ s: Any?) {
        guard let f = file(s) else { return }
        Task {
            let shown = await MergeEditorViewController.present(repo: repo, path: f.path, oursIsCurrent: oursIsCurrent, current: current, incoming: incoming, on: view.window) { self.refresh() }
            if !shown {
                await Alerts.ask(String(localized: "“\((f.path as NSString).lastPathComponent)” can't be opened in the merge editor", comment: "Alert title; file name"),
                                   String(localized: "It is binary or not UTF-8 text. Use Current, Use Incoming or an external editor instead.", comment: "Alert detail"), on: view.window)
            }
        }
    }

    @objc private func openEditor(_ s: Any?) {
        guard let f = file(s) else { return }
        let url = repo.url.appendingPathComponent(f.path)
        let ws = NSWorkspace.shared
        if CustomEditor.isSelected { CustomEditor.open(url, window: view.window) }
        else if let id = AppSettings.editorBundleID, let app = ws.urlForApplication(withBundleIdentifier: id) {
            ws.open([url], withApplicationAt: app, configuration: NSWorkspace.OpenConfiguration())
        } else { ws.open(url) }
    }

    @objc private func openMergeTool(_ s: Any?) {
        guard let f = file(s) else { return }
        Task {
            do { try await repo.git.run(["-c", "mergetool.keepBackup=false", "mergetool", "--tool=opendiff", "-y", "--", f.path]) }
            catch { await Alerts.fail(String(localized: "FileMerge failed", comment: "Alert text"), error, on: view.window) }
            refresh()
        }
    }

    @objc private func markResolved(_ s: Any?) {
        guard let f = file(s) else { return }
        Task {
            let text = (try? String(contentsOf: repo.url.appendingPathComponent(f.path), encoding: .utf8)) ?? ""
            let lines = text.split(separator: "\n", omittingEmptySubsequences: false)
            let hasMarkers = lines.contains { $0.hasPrefix("<<<<<<<") || $0.hasPrefix(">>>>>>>") } && lines.contains { $0 == "=======" }
            if hasMarkers {
                let r = await Alerts.ask(String(localized: "“\((f.path as NSString).lastPathComponent)” still contains conflict markers", comment: "Alert text"),
                                           String(localized: "Edit the file to remove the <<<<<<<, ======= and >>>>>>> lines first. Marking it resolved now would commit the markers.", comment: "User-visible text in branch, sync or conflict UI"),
                                           buttons: [String(localized: "Mark as Resolved Anyway", comment: "Button or title text"), String(localized: "Keep Editing", comment: "User-visible text in branch, sync or conflict UI")], destructive: true, on: view.window)
                guard r == 0 else { return }
            }
            do { try await repo.git.run("add", "--", f.path) }
            catch { await Alerts.fail(String(localized: "Couldn't mark as resolved", comment: "Alert text"), error, on: view.window) }
            repo.notifyChanged()
            refresh()
        }
    }

    // MARK: Operation actions

    @objc private func closeSheet() { endSheet(); repo.notifyChanged() }

    @objc private func continueOp() {
        busy = true
        continueButton.isEnabled = false
        let st = state
        Task {
            do { try await repo.git.continueOperation(st) } catch {
                // a rebase stopping at the next conflict is normal; anything else is reported
                let conflicts = (try? await repo.git.status())?.conflicted ?? []
                if conflicts.isEmpty { await Alerts.fail(String(localized: "Couldn't continue", comment: "Alert text"), error, on: view.window) }
            }
            busy = false
            repo.notifyChanged()
            refresh()
        }
    }

    @objc private func abort() {
        let st = state
        Task {
            let r = await Alerts.ask(String(localized: "Abort \(Self.what(st, current, incoming))?", comment: "Confirm alert title; describes the operation being aborted, e.g. the merge of X into Y"),
                                       String(localized: "Everything done so far in this operation is undone, including your conflict resolutions.", comment: "User-visible text in branch, sync or conflict UI"),
                                       buttons: [String(localized: "Abort Operation", comment: "Button or title text"), String(localized: "Keep Resolving", comment: "User-visible text in branch, sync or conflict UI")], destructive: true, on: view.window)
            guard r == 0 else { return }
            do { try await repo.git.abortOperation(st) } catch { await Alerts.fail(String(localized: "Couldn't abort", comment: "Alert text"), error, on: view.window) }
            repo.notifyChanged()
            refresh()
        }
    }
}
