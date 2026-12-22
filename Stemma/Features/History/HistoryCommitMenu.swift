import AppKit

/// Commit context menu shared by History and Graph. Attach to the table; `commitAt` maps a row to its commit.
final class HistoryCommitMenu: NSObject, NSMenuDelegate {
    private unowned let owner: RepoViewController
    private unowned let table: NSTableView
    private let commitAt: (Int) -> Commit?
    private var commits: [Commit] = []   // selected, in row order (newest first)

    init(owner: RepoViewController, table: NSTableView, commitAt: @escaping (Int) -> Commit?) {
        self.owner = owner; self.table = table; self.commitAt = commitAt
        super.init()
        let menu = NSMenu(); menu.delegate = self
        table.menu = menu
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        let clicked = table.clickedRow
        if clicked >= 0, !table.selectedRowIndexes.contains(clicked) { table.selectRowIndexes([clicked], byExtendingSelection: false) }
        commits = table.selectedRowIndexes.compactMap(commitAt)
        guard let first = commits.first, owner.repo != nil else { return }
        let single = commits.count == 1
        func add(_ title: String, _ symbol: String?, _ action: Selector, to m: NSMenu = menu) {
            let i = NSMenuItem(title: title, action: action, keyEquivalent: ""); i.target = self
            if let symbol { i.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil) }
            m.addItem(i)
        }
        if single { addRefItems(for: first, to: menu) }
        if single {
            add(String(localized: "Checkout This Commit", comment: "Commit context menu item"), "arrow.uturn.backward.circle", #selector(checkout))
            add(String(localized: "Create Branch Here…", comment: "Commit context menu item"), "arrow.triangle.branch", #selector(createBranch))
            add(String(localized: "Create Tag Here…", comment: "Commit context menu item"), "tag", #selector(createTag))
            menu.addItem(.separator())
        }
        add(single ? String(localized: "Cherry-pick", comment: "Commit context menu item") : String(localized: "Cherry-pick \(commits.count) Commits", comment: "Commit context menu item; number of commits"), "arrow.triangle.pull", #selector(cherryPick))
        add(single ? String(localized: "Revert", comment: "Commit context menu item") : String(localized: "Revert \(commits.count) Commits", comment: "Commit context menu item; number of commits"), "arrow.uturn.backward", #selector(revert))
        if single {
            let reset = NSMenuItem(title: String(localized: "Reset Current Branch to Here", comment: "Empty state or section text"), action: nil, keyEquivalent: "")
            reset.image = NSImage(systemSymbolName: "arrow.counterclockwise", accessibilityDescription: nil)
            let sub = NSMenu()
            add(String(localized: "Soft — keep index and working tree", comment: "Reset mode submenu item"), nil, #selector(resetSoft), to: sub)
            add(String(localized: "Mixed — keep working tree", comment: "Reset mode submenu item"), nil, #selector(resetMixed), to: sub)
            add(String(localized: "Hard — discard all changes", comment: "Reset mode submenu item"), nil, #selector(resetHard), to: sub)
            reset.submenu = sub
            menu.addItem(reset)
            add(String(localized: "Rebase Interactively from Here…", comment: "Commit context menu item"), "arrow.up.arrow.down", #selector(interactiveRebase))
        }
        menu.addItem(.separator())
        add(single ? String(localized: "Copy SHA", comment: "Commit context menu item") : String(localized: "Copy SHAs", comment: "Commit context menu item"), "doc.on.doc", #selector(copySHA))
        add(single ? String(localized: "Copy Short SHA", comment: "Commit context menu item") : String(localized: "Copy Short SHAs", comment: "Commit context menu item"), "number", #selector(copyShort))
        if single, owner.repo?.githubSlug != nil { add(String(localized: "View on GitHub", comment: "Commit context menu item"), "arrow.up.right.square", #selector(viewOnGitHub)) }
        _ = first
    }

    // MARK: Branch / tag decorations of the clicked commit

    private enum RefKind { case local(current: Bool), remote, tag }

    private func refs(of c: Commit) -> [(name: String, kind: RefKind)] {
        let remotes = (owner as? HistoryCommitListController)?.remoteNames ?? []
        return c.refs.compactMap { r in
            if r.hasPrefix("tag: ") { return (String(r.dropFirst(5)), .tag) }
            let current = r.hasPrefix("HEAD -> ")
            let name = current ? String(r.dropFirst(8)) : r
            guard name != "HEAD", !name.hasPrefix("refs/"), !name.hasSuffix("/HEAD") else { return nil }
            if !current, let remote = name.split(separator: "/").first, remotes.contains(String(remote)) { return (name, .remote) }
            return (name, .local(current: current))
        }
    }

    /// One submenu per branch/tag on the commit, reusing the Branches module's actions.
    private func addRefItems(for c: Commit, to menu: NSMenu) {
        let list = refs(of: c)
        guard !list.isEmpty else { return }
        func item(_ title: String, _ symbol: String, _ action: Selector, _ name: String, enabled: Bool = true, to m: NSMenu) {
            let i = NSMenuItem(title: title, action: enabled ? action : nil, keyEquivalent: ""); i.target = self
            i.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil); i.representedObject = name
            m.addItem(i)
        }
        for (name, kind) in list {
            let parent = NSMenuItem(title: name, action: nil, keyEquivalent: "")
            let sub = NSMenu()
            switch kind {
            case .tag:
                parent.image = Self.symbol("tag", .systemOrange)
                item(String(localized: "Checkout “\(name)”", comment: "Commit menu: ref submenu item"), "checkmark.circle", #selector(refCheckoutTag(_:)), name, to: sub)
                sub.addItem(.separator())
                item(String(localized: "Delete Tag “\(name)”…", comment: "Commit menu: ref submenu item"), "trash", #selector(refDeleteTag(_:)), name, to: sub)
            case .local(let current):
                parent.image = Self.symbol("arrow.triangle.branch", current ? .controlAccentColor : .systemGreen)
                item(String(localized: "Checkout “\(name)”", comment: "Commit menu: ref submenu item"), "checkmark.circle", #selector(refCheckout(_:)), name, enabled: !current, to: sub)
                item(String(localized: "Merge “\(name)” into Current Branch…", comment: "Commit menu: ref submenu item"), "arrow.triangle.merge", #selector(refMerge(_:)), name, enabled: !current, to: sub)
                item(String(localized: "Rebase Current Branch onto “\(name)”…", comment: "Commit menu: ref submenu item"), "arrow.triangle.swap", #selector(refRebase(_:)), name, enabled: !current, to: sub)
                sub.addItem(.separator())
                item(String(localized: "Delete “\(name)”…", comment: "Commit menu: ref submenu item"), "trash", #selector(refDelete(_:)), name, enabled: !current, to: sub)
            case .remote:
                parent.image = Self.symbol("arrow.triangle.branch", .systemPurple)
                item(String(localized: "Checkout as Local Branch", comment: "Commit menu: ref submenu item"), "checkmark.circle", #selector(refCheckout(_:)), name, to: sub)
                item(String(localized: "Merge “\(name)” into Current Branch…", comment: "Commit menu: ref submenu item"), "arrow.triangle.merge", #selector(refMerge(_:)), name, to: sub)
                item(String(localized: "Rebase Current Branch onto “\(name)”…", comment: "Commit menu: ref submenu item"), "arrow.triangle.swap", #selector(refRebase(_:)), name, to: sub)
            }
            parent.submenu = sub
            menu.addItem(parent)
        }
        menu.addItem(.separator())
    }

    private static func symbol(_ name: String, _ tint: NSColor) -> NSImage? {
        NSImage(systemSymbolName: name, accessibilityDescription: nil)?.withSymbolConfiguration(.init(paletteColors: [tint]))
    }

    private func onRef(_ sender: NSMenuItem, _ body: @escaping (Repo, String) async -> Void) {
        guard let repo = owner.repo, let name = sender.representedObject as? String else { return }
        Task { await body(repo, name) }
    }

    private func onBranch(_ sender: NSMenuItem, _ body: @escaping (Repo, Branch) async -> Void) {
        onRef(sender) { repo, name in
            guard let b = (try? await repo.git.branches())?.first(where: { $0.name == name }) else { return }
            await body(repo, b)
        }
    }

    @objc private func refCheckout(_ s: NSMenuItem) { onBranch(s) { await BranchActions.switchTo($1, repo: $0, window: self.window) } }
    @objc private func refDelete(_ s: NSMenuItem) { onBranch(s) { await BranchActions.delete(repo: $0, window: self.window, branch: $1) } }
    @objc private func refMerge(_ s: NSMenuItem) { onRef(s) { await BranchActions.merge(repo: $0, window: self.window, preselect: $1) } }
    @objc private func refRebase(_ s: NSMenuItem) { onRef(s) { await BranchActions.rebase(repo: $0, window: self.window, base: $1) } }
    @objc private func refCheckoutTag(_ s: NSMenuItem) {
        onRef(s) { repo, tag in
            let r = await Alerts.ask(String(localized: "Checkout tag “\(tag)”?", comment: "Alert title"),
                                       String(localized: "HEAD will be detached at this tag.", comment: "Alert message"),
                                       buttons: [String(localized: "Checkout", comment: "Alert button"), String(localized: "Cancel", comment: "Alert button")], on: self.window)
            if r == 0 { await BranchActions.checkoutTag(tag, repo: repo, window: self.window) }
        }
    }
    @objc private func refDeleteTag(_ s: NSMenuItem) { onRef(s) { await BranchActions.deleteTag($1, repo: $0, window: self.window) } }

    // MARK: Actions

    private var window: NSWindow? { owner.view.window }

    @objc private func copySHA() { copy(commits.map(\.sha)) }
    @objc private func copyShort() { copy(commits.map(\.shortSHA)) }
    private func copy(_ items: [String]) {
        NSPasteboard.copy(items.joined(separator: "\n"))
    }

    @objc private func viewOnGitHub() {
        guard let base = owner.repo?.githubURL, let c = commits.first else { return }
        NSWorkspace.shared.open(base.appendingPathComponent("commit/\(c.sha)"))
    }

    @objc private func checkout() {
        guard let c = commits.first else { return }
        Task {
            guard await confirm(String(localized: "Checkout \(c.shortSHA)?", comment: "Alert title; short commit SHA"), String(localized: "HEAD will be detached at this commit. Uncommitted changes that conflict will block the checkout.", comment: "Checkout alert detail"), String(localized: "Checkout", comment: "Alert button"), destructive: false)
            else { return }
            await mutate { try await $0.checkoutDetached(c.sha) }
        }
    }

    @objc private func createBranch() {
        guard let c = commits.first else { return }
        Task {
            guard let v = await Alerts.prompt(String(localized: "Create Branch", comment: "Alert title"), String(localized: "New branch starting at \(c.shortSHA); it will be checked out.", comment: "Alert detail; short commit SHA"), fields: [String(localized: "Branch name", comment: "Text field placeholder")], action: String(localized: "Create", comment: "Alert button"), on: window),
                  let name = v.first?.trimmingCharacters(in: .whitespaces), !name.isEmpty else { return }
            await mutate { try await $0.createBranch(name, from: c.sha, checkout: true) }
        }
    }

    @objc private func createTag() {
        guard let c = commits.first else { return }
        Task {
            guard let v = await Alerts.prompt(String(localized: "Create Tag", comment: "Alert title"), String(localized: "Tag \(c.shortSHA). Add a message to create an annotated tag.", comment: "Alert detail; short commit SHA"), fields: [String(localized: "Tag name", comment: "Text field placeholder"), String(localized: "Message (optional)", comment: "Text field placeholder")], action: String(localized: "Create", comment: "Alert button"), on: window),
                  let name = v.first?.trimmingCharacters(in: .whitespaces), !name.isEmpty else { return }
            let msg = v[1].trimmingCharacters(in: .whitespacesAndNewlines)
            await mutate { try await $0.createTag(name, at: c.sha, message: msg.isEmpty ? nil : msg) }
        }
    }

    @objc private func cherryPick() {
        let shas = commits.reversed().map(\.sha)   // oldest first
        Task { await mutate(conflicts: true) { try await $0.cherryPick(shas) } }
    }

    @objc private func revert() {
        let shas = commits.map(\.sha)               // newest first
        if shas.count > 1, commits.contains(where: \.isMerge) {
            Alerts.show(String(localized: "Can't revert several commits including a merge", comment: "Alert title"),
                        String(localized: "Revert the merge commit on its own, then the others.", comment: "Alert detail"), on: window)
            return
        }
        Task { await mutate(conflicts: true) { shas.count == 1 ? try await $0.revert(shas[0]) : try await $0.historyRevertMany(shas) } }
    }

    @objc private func interactiveRebase() {
        guard let c = commits.first, let repo = owner.repo else { return }
        Task { await BranchActions.interactiveRebase(repo: repo, window: window, from: c) }
    }

    @objc private func resetSoft() { reset(.soft) }
    @objc private func resetMixed() { reset(.mixed) }
    @objc private func resetHard() { reset(.hard) }
    private func reset(_ mode: ResetMode) {
        guard let c = commits.first else { return }
        Task {
            if mode == .hard {
                guard await confirm(String(localized: "Hard reset to \(c.shortSHA)?", comment: "Alert title; short commit SHA"), String(localized: "All uncommitted changes in the working tree and index will be lost, and commits after this one leave the current branch.", comment: "Hard reset alert detail"), String(localized: "Hard Reset", comment: "Destructive alert button"), destructive: true) else { return }
            }
            await mutate { try await $0.reset(to: c.sha, mode: mode) }
        }
    }

    // MARK: Helpers

    private func mutate(conflicts: Bool = false, _ op: @escaping @Sendable (GitClient) async throws -> Void) async {
        guard let repo = owner.repo else { return }
        do { try await op(repo.git); repo.notifyChanged() }
        catch {
            repo.notifyChanged()
            if conflicts, await repo.git.operationState() != .none, let w = window { ConflictsSheet.present(repo: repo, on: w) }
            else { owner.present(error: error) }
        }
    }

    private func confirm(_ title: String, _ info: String, _ button: String, destructive: Bool) async -> Bool {
        await Alerts.confirm(title, info, action: button, destructive: destructive, on: window)
    }
}
