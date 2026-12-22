import AppKit

extension BranchActions {
    /// Sheet to reorder / reword / squash / drop the commits from `commit` up to HEAD; runs `git rebase -i` with that plan.
    static func interactiveRebase(repo: Repo, window: NSWindow?, from commit: Commit) async {
        let git = repo.git
        guard let current = await git.currentBranch() else {
            await Alerts.ask(String(localized: "Check out a branch first", comment: "Alert text"), String(localized: "HEAD is detached.", comment: "User-visible text in branch, sync or conflict UI"), on: window); return
        }
        if await git.operationState() != .none {   // finish the merge/rebase in progress first
            if let w = window ?? BranchUI.mainWindow { ConflictsSheet.present(repo: repo, on: w) }
            return
        }
        let status = try? await git.status()
        if status?.files.contains(where: { !$0.isUntracked }) == true {
            await Alerts.ask(String(localized: "Commit or stash your changes first", comment: "Alert title"),
                               String(localized: "An interactive rebase needs a working tree without uncommitted changes.", comment: "Alert detail"), on: window); return
        }
        guard (try? await git.runRaw(["merge-base", "--is-ancestor", commit.sha, "HEAD"]))?.status == 0 else {
            await Alerts.ask(String(localized: "“\(commit.shortSHA)” is not on “\(BranchUI.short(current))”", comment: "Alert title; short commit SHA, branch name"),
                               String(localized: "Only commits of the current branch can be rebased interactively.", comment: "Alert detail"), on: window); return
        }
        let base = commit.parents.first   // nil: from the root commit
        let range = base.map { "\($0)..HEAD" } ?? "HEAD"
        let merges = (try? await git.run("rev-list", "--count", "--merges", range))?.trimmingCharacters(in: .whitespacesAndNewlines)
        guard merges == "0" else {
            await Alerts.ask(String(localized: "Can't rebase across a merge commit", comment: "Alert title"),
                               String(localized: "There is a merge commit between this commit and the tip of “\(BranchUI.short(current))”. Start from a commit after the merge.", comment: "Alert detail; branch name"), on: window); return
        }
        let steps: [RebaseStep]
        do { steps = try await git.branchRebaseSteps(base: base) }
        catch { await Alerts.fail(String(localized: "Rebase failed", comment: "Alert title when a rebase fails"), error, on: window); return }
        guard let oldest = steps.first else { return }
        var pushedTo: String?
        if let up = status?.upstream, (try? await git.runRaw(["merge-base", "--is-ancestor", oldest.sha, up]))?.status == 0 { pushedTo = up }

        let sheet = BranchSheet(heading: String(localized: "Rebase “\(BranchUI.short(current, 30))” Interactively", comment: "Sheet title; branch name"),
                                primary: String(localized: "Rebase", comment: "Sheet title or primary button"), width: 640)
        let list = RebaseStepsList(steps: steps)
        list.onChange = { [weak sheet] in sheet?.changed(nil) }
        sheet.addRow(String(localized: "Commits:", comment: "Form label"), list.box)
        if let row = sheet.grid.cell(for: list.box)?.row, let label = row.cell(at: 0).contentView {
            row.yPlacement = .top
            row.rowAlignment = .none
            row.cell(at: 0).customPlacementConstraints = [label.topAnchor.constraint(equalTo: list.box.topAnchor, constant: 8)]   // centred on the first table row
        }
        sheet.addRow("", list.footer)
        let original = steps.map(\.sha)
        sheet.validate = {
            switch RebaseTodo.problem(list.steps, original: original) {
            case .unchanged: return .init(text: "", level: .error)
            case .allDropped: return .init(text: String(localized: "Keep at least one commit.", comment: "Validation message in a sheet"), level: .error)
            case .squashFirst: return .init(text: String(localized: "The first commit can't be squashed or fixed up: there is no commit above it.", comment: "Validation message in a sheet"), level: .error)
            case .emptySubject: return .init(text: String(localized: "A reworded commit needs a message.", comment: "Validation message in a sheet"), level: .error)
            case nil:
                guard let pushedTo else { return nil }
                return .init(text: String(localized: "Some of these commits are already on “\(pushedTo)”. Pushing afterwards will require a force push (with lease).", comment: "Validation message in a sheet; upstream branch name"), level: .warn)
            }
        }
        sheet.onPrimary = {
            let plan = list.steps, dropped = plan.filter { $0.action == .drop }.count
            Task {
                if dropped > 0 {
                    let r = await Alerts.ask(String(localized: "Drop \(dropped) commits?", comment: "Alert title; number of commits"),
                                               String(localized: "Their changes are removed from “\(BranchUI.short(current))”.", comment: "Alert detail; branch name"),
                                               buttons: [String(localized: "Drop and Rebase", comment: "Destructive alert button"), String(localized: "Cancel", comment: "Alert button")], destructive: true, on: window)
                    guard r == 0 else { return }
                }
                do {
                    try await busy(String(localized: "Rebasing…", comment: "User-visible text in branch, sync or conflict UI"), repo: repo) { try await git.branchRebaseInteractive(base: base, steps: plan) }
                    repo.notifyChanged()
                } catch { await handleFailure(String(localized: "Rebase failed", comment: "Alert title when a rebase fails"), error, repo: repo, window: window) }
            }
        }
        BranchUI.presentSheet(sheet, on: window)
    }
}

/// The commit table of the interactive-rebase sheet: an action popup per row, an editable subject for "Reword",
/// reorder by drag or with the Move Up / Move Down buttons. Oldest commit first, like git's own todo list.
@MainActor private final class RebaseStepsList: NSObject, NSTableViewDataSource, NSTableViewDelegate, NSTextFieldDelegate {
    private(set) var steps: [RebaseStep]
    var onChange: (() -> Void)?
    let box: NSView
    let footer = NSStackView()
    private let table = NSTableView()
    private let up = NSButton(), down = NSButton()
    private static let rowType = NSPasteboard.PasteboardType("com.jetlye.stemma.rebase-row")
    private static let rowHeight: CGFloat = 28

    init(steps: [RebaseStep]) {
        self.steps = steps
        #if DEBUG
        // snapshot runs: `-snapshotRebase 1,0,2,4` presets the actions (RebaseStep.Action raw values) row by row
        for (i, a) in (UserDefaults.standard.string(forKey: "snapshotRebase") ?? "").split(separator: ",").enumerated() where i < steps.count {
            self.steps[i].action = RebaseStep.Action(rawValue: Int(a) ?? 0) ?? .pick
        }
        #endif
        let scroll = NSScrollView()
        box = ChangesFieldBox(content: scroll)
        super.init()
        for (id, width) in [("action", 104), ("sha", 64), ("subject", 100)] as [(String, CGFloat)] {
            let c = NSTableColumn(identifier: .init(id))
            c.width = width
            c.resizingMask = id == "subject" ? .autoresizingMask : []
            table.addTableColumn(c)
        }
        table.headerView = nil
        table.style = .inset
        table.rowHeight = Self.rowHeight
        table.columnAutoresizingStyle = .lastColumnOnlyAutoresizingStyle
        table.dataSource = self
        table.delegate = self
        table.registerForDraggedTypes([Self.rowType])
        table.setAccessibilityIdentifier("rebase.table")
        scroll.documentView = table
        scroll.hasVerticalScroller = true
        scroll.borderType = .noBorder
        scroll.drawsBackground = false
        box.heightAnchor.constraint(equalToConstant: min(max(CGFloat(steps.count), 4), 10) * (Self.rowHeight + 2) + 8).isActive = true

        let hint = NSTextField(wrappingLabelWithString: String(localized: "Oldest first. Drag to reorder; Squash and Fixup fold a commit into the one above it.", comment: "Hint under the interactive rebase commit list"))
        hint.font = .systemFont(ofSize: 11)
        hint.textColor = .secondaryLabelColor
        hint.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        func arrow(_ b: NSButton, _ symbol: String, _ label: String, _ action: Selector) {
            b.image = NSImage(systemSymbolName: symbol, accessibilityDescription: label)
            b.bezelStyle = .glass
            b.controlSize = .small
            b.toolTip = label
            b.setAccessibilityLabel(label)
            b.target = self
            b.action = action
            b.setContentHuggingPriority(.required, for: .horizontal)
        }
        arrow(up, "chevron.up", String(localized: "Move Up", comment: "Button: move the selected commit earlier"), #selector(moveUp))
        arrow(down, "chevron.down", String(localized: "Move Down", comment: "Button: move the selected commit later"), #selector(moveDown))
        footer.setViews([hint, up, down], in: .leading)
        footer.spacing = 8
        footer.alignment = .top
        updateButtons()
    }

    // MARK: Table

    func numberOfRows(in tableView: NSTableView) -> Int { steps.count }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let step = steps[row]
        let control: NSView
        switch tableColumn?.identifier.rawValue {
        case "action":
            let p = NSPopUpButton(frame: .zero, pullsDown: false)
            p.addItems(withTitles: RebaseStep.Action.allCases.map(Self.title))
            p.selectItem(at: step.action.rawValue)
            p.controlSize = .small
            p.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
            p.tag = row
            p.target = self
            p.action = #selector(actionChanged(_:))
            p.setAccessibilityIdentifier("rebase.action.\(row)")
            control = p
        case "sha":
            let l = NSTextField(labelWithString: step.shortSHA)
            l.font = .monospacedSystemFont(ofSize: 11, weight: .regular)
            l.textColor = .secondaryLabelColor
            control = l
        default:
            let editable = step.action == .reword
            let f = editable ? NSTextField(string: step.subject) : NSTextField(labelWithString: step.subject)
            f.lineBreakMode = .byTruncatingTail
            f.cell?.usesSingleLineMode = true
            if editable {
                f.delegate = self
                f.tag = row
                f.placeholderString = String(localized: "Commit message", comment: "Text field placeholder")
            } else if step.action == .drop {
                f.attributedStringValue = NSAttributedString(string: step.subject, attributes: [
                    .strikethroughStyle: NSUnderlineStyle.single.rawValue, .foregroundColor: NSColor.tertiaryLabelColor])
            }
            f.setAccessibilityIdentifier("rebase.subject.\(row)")
            control = f
        }
        let cell = NSView()
        control.translatesAutoresizingMaskIntoConstraints = false
        cell.addSubview(control)
        NSLayoutConstraint.activate([
            control.leadingAnchor.constraint(equalTo: cell.leadingAnchor), control.trailingAnchor.constraint(equalTo: cell.trailingAnchor),
            control.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
        ])
        return cell
    }

    private static func title(_ a: RebaseStep.Action) -> String {
        switch a {
        case .pick: String(localized: "Pick", comment: "Interactive rebase action: keep the commit")
        case .reword: String(localized: "Reword", comment: "Interactive rebase action: keep the commit, change its message")
        case .squash: String(localized: "Squash", comment: "Interactive rebase action: fold into the commit above, keep both messages")
        case .fixup: String(localized: "Fixup", comment: "Interactive rebase action: fold into the commit above, discard this message")
        case .drop: String(localized: "Drop", comment: "Interactive rebase action: remove the commit")
        }
    }

    @objc private func actionChanged(_ sender: NSPopUpButton) {
        let row = sender.tag
        guard steps.indices.contains(row), let a = RebaseStep.Action(rawValue: sender.indexOfSelectedItem) else { return }
        steps[row].action = a
        if a != .reword { steps[row].subject = steps[row].originalSubject }
        table.reloadData(forRowIndexes: [row], columnIndexes: [2])
        if a == .reword, let f = table.view(atColumn: 2, row: row, makeIfNecessary: true)?.subviews.first { table.window?.makeFirstResponder(f) }
        onChange?()
    }

    func controlTextDidChange(_ obj: Notification) {
        guard let f = obj.object as? NSTextField, steps.indices.contains(f.tag) else { return }
        steps[f.tag].subject = f.stringValue
        onChange?()
    }

    func tableViewSelectionDidChange(_ notification: Notification) { updateButtons() }

    // MARK: Reorder

    private func move(_ from: Int, to: Int) {
        guard steps.indices.contains(from), steps.indices.contains(to), from != to else { return }
        table.window?.makeFirstResponder(table)   // commit a subject being edited before rows (and their tags) shift
        steps.insert(steps.remove(at: from), at: to)
        table.reloadData()
        table.selectRowIndexes([to], byExtendingSelection: false)
        table.scrollRowToVisible(to)
        onChange?()
    }

    private func updateButtons() {
        let r = table.selectedRow
        up.isEnabled = r > 0
        down.isEnabled = r >= 0 && r < steps.count - 1
    }

    @objc private func moveUp() { move(table.selectedRow, to: table.selectedRow - 1) }
    @objc private func moveDown() { move(table.selectedRow, to: table.selectedRow + 1) }

    func tableView(_ tableView: NSTableView, pasteboardWriterForRow row: Int) -> NSPasteboardWriting? {
        let item = NSPasteboardItem()
        item.setString(String(row), forType: Self.rowType)
        return item
    }

    func tableView(_ tableView: NSTableView, validateDrop info: NSDraggingInfo, proposedRow row: Int, proposedDropOperation op: NSTableView.DropOperation) -> NSDragOperation {
        op == .above ? .move : []
    }

    func tableView(_ tableView: NSTableView, acceptDrop info: NSDraggingInfo, row: Int, dropOperation: NSTableView.DropOperation) -> Bool {
        guard let from = info.draggingPasteboard.string(forType: Self.rowType).flatMap(Int.init) else { return false }
        move(from, to: from < row ? row - 1 : row)
        return true
    }
}
