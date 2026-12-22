import AppKit

/// Target for a menu item's closure (`NSMenuItem.target` is weak, so the item also keeps it as `representedObject`).
final class SidebarMenuAction: NSObject {
    let run: () -> Void
    init(_ run: @escaping () -> Void) { self.run = run }
    @objc func fire() { run() }

    static func item(_ title: String, symbol: String, enabled: Bool, _ run: @escaping () -> Void) -> NSMenuItem {
        let a = SidebarMenuAction(run)
        let i = NSMenuItem(title: title, action: enabled ? #selector(fire) : nil, keyEquivalent: "")   // nil action = disabled
        i.target = a
        i.representedObject = a
        i.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
        return i
    }
}

/// Right-click menus for the sidebar. Branch / tag / worktree logic is reused from `BranchActions`.
extension SidebarViewController: NSMenuDelegate {
    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        if menu === headerMenu { fillHeaderMenu(menu); return }
        guard let node = clickedNode, let repo else { return }
        let cur = snapshot?.current?.name
        let window = view.window
        func add(_ title: String, _ symbol: String, enabled: Bool = true, _ run: @escaping () -> Void) {
            menu.addItem(SidebarMenuAction.item(title, symbol: symbol, enabled: enabled, run))
        }
        func task(_ run: @escaping () async -> Void) -> () -> Void { { Task { await run() } } }
        func copy(_ s: String) -> () -> Void { { NSPasteboard.copy(s) } }
        let current = cur ?? String(localized: "Current Branch", comment: "Sidebar menu: fallback name when no branch is checked out")

        func merge(_ name: String, enabled: Bool) {
            add(String(localized: "Merge “\(name)” into “\(current)”…", comment: "Sidebar menu item"), "arrow.triangle.merge", enabled: enabled,
                task { await BranchActions.merge(repo: repo, window: window, preselect: name) })
        }
        func rebase(_ name: String, enabled: Bool) {
            add(String(localized: "Rebase “\(current)” onto “\(name)”…", comment: "Sidebar menu item"), "arrow.triangle.swap", enabled: enabled,
                task { await BranchActions.rebase(repo: repo, window: window, base: name) })
        }
        func pick(_ b: Branch, enabled: Bool) {
            add(String(localized: "Cherry-pick Latest Commit of “\(b.name)” onto “\(current)”", comment: "Sidebar menu item"), "arrow.triangle.pull", enabled: enabled,
                task { await Self.cherryPick(b, repo, window) })
        }

        switch node.kind {
        case .localBranch(let b):
            let other = !b.isCurrent && cur != nil
            add(String(localized: "Checkout", comment: "Sidebar menu item: check out a branch"), "checkmark.circle", enabled: !b.isCurrent,
                task { await BranchActions.switchTo(b, repo: repo, window: window) })
            menu.addItem(.separator())
            merge(b.name, enabled: other)
            rebase(b.name, enabled: other)
            pick(b, enabled: other)
            menu.addItem(.separator())
            add(String(localized: "New Branch from “\(b.name)”…", comment: "Sidebar menu item"), "plus.circle",
                task { await BranchActions.newBranch(repo: repo, window: window, from: b.name) })
            add(String(localized: "Push “\(b.name)”", comment: "Sidebar menu item"), "arrow.up.circle", task { await Self.push(b, repo, window) })
            add(String(localized: "Rename…", comment: "Sidebar menu item"), "pencil",
                task { await BranchActions.rename(repo: repo, window: window, branch: b.name) })
            add(String(localized: "Copy Branch Name", comment: "Sidebar menu item"), "doc.on.doc", copy(b.name))
            menu.addItem(.separator())
            add(String(localized: "Delete…", comment: "Sidebar menu item: delete a branch"), "trash", enabled: !b.isCurrent,
                task { await BranchActions.delete(repo: repo, window: window, branch: b) })

        case .remoteBranch(let b):
            let hasCur = cur != nil
            add(String(localized: "Checkout as Local Branch", comment: "Sidebar menu item"), "checkmark.circle",
                task { await BranchActions.switchTo(b, repo: repo, window: window) })
            menu.addItem(.separator())
            merge(b.name, enabled: hasCur)
            rebase(b.name, enabled: hasCur)
            pick(b, enabled: hasCur)
            menu.addItem(.separator())
            add(String(localized: "Copy Name", comment: "Sidebar menu item"), "doc.on.doc", copy(b.name))
            menu.addItem(.separator())
            add(String(localized: "Delete Remote Branch…", comment: "Sidebar menu item"), "trash", task { await Self.deleteRemote(b, repo, window) })

        case .tag(let name):
            add(String(localized: "Checkout…", comment: "Sidebar menu item: check out a tag"), "checkmark.circle", task {
                let r = await Alerts.ask(String(localized: "Checkout tag “\(name)”?", comment: "Alert title"),
                                           String(localized: "HEAD will be detached at this tag.", comment: "Alert message"),
                                           buttons: [String(localized: "Checkout", comment: "Alert button"), String(localized: "Cancel", comment: "Alert button")], on: window)
                if r == 0 { await BranchActions.checkoutTag(name, repo: repo, window: window) }
            })
            add(String(localized: "Merge into “\(current)”…", comment: "Sidebar menu item: merge a tag"), "arrow.triangle.merge", enabled: cur != nil,
                task { await Self.mergeTag(name, repo, window) })
            menu.addItem(.separator())
            add(String(localized: "Push Tag", comment: "Sidebar menu item"), "arrow.up.circle",
                task { await BranchActions.pushTag(name, repo: repo, window: window) })
            add(String(localized: "Copy Name", comment: "Sidebar menu item"), "doc.on.doc", copy(name))
            menu.addItem(.separator())
            add(String(localized: "Delete Tag…", comment: "Sidebar menu item"), "trash",
                task { await BranchActions.deleteTag(name, repo: repo, window: window) })

        case .stash(let st):
            add(String(localized: "Apply", comment: "Sidebar menu item: apply a stash"), "arrow.down.doc", task { await Self.applyStash(st, repo, window) })
            add(String(localized: "Pop", comment: "Sidebar menu item: pop a stash"), "tray.and.arrow.up",
                task { await ChangesStash.pop(repo: repo, stash: st, window: window) })
            menu.addItem(.separator())
            add(String(localized: "Drop…", comment: "Sidebar menu item: drop a stash"), "trash",
                task { await ChangesStash.drop(repo: repo, stash: st, window: window) })

        case .worktree(let w):
            fill(menu, WorktreeMenu.entries(for: w, repo: repo, window: window))

        case .section(.worktrees):
            fill(menu, WorktreeMenu.sectionEntries(repo: repo, window: window))

        case .submodule(let m):
            fill(menu, SubmoduleActions.entries(for: m, repo: repo, window: window))

        case .section(.submodules):
            fill(menu, SubmoduleActions.sectionEntries(repo: repo, window: window, hasAny: snapshot?.submodules.isEmpty == false))

        case .subtree(let s):
            fill(menu, SubtreeActions.entries(for: s, repo: repo, window: window))

        case .section(.subtrees):
            fill(menu, SubtreeActions.sectionEntries(repo: repo, window: window))

        case .section, .remoteGroup, .folder, .placeholder:
            break
        }
    }

    private func fill(_ menu: NSMenu, _ entries: [WorktreeMenu.Entry]) {
        for e in entries {
            switch e {
            case .item(let title, let symbol, let enabled, let run): menu.addItem(SidebarMenuAction.item(title, symbol: symbol, enabled: enabled, run))
            case .separator: menu.addItem(.separator())
            }
        }
    }

    // MARK: Actions not covered by BranchActions

    /// Cherry-picks the tip of `b` onto the current branch; conflicts open the conflicts sheet.
    private static func cherryPick(_ b: Branch, _ repo: Repo, _ window: NSWindow?) async {
        do { try await repo.git.cherryPick([b.sha]); repo.notifyChanged() }
        catch { await BranchActions.handleFailure(String(localized: "Cherry-pick failed", comment: "Alert title"), error, repo: repo, window: window) }
    }

    /// Pushes a local branch to its upstream, or publishes it (never forced). The current branch uses the toolbar's push.
    private static func push(_ b: Branch, _ repo: Repo, _ window: NSWindow?) async {
        if b.isCurrent { SyncActions.push(window: window); return }
        do {
            let remotes = try await repo.git.remotes()
            var remote = remotes.first { $0.name == "origin" }?.name ?? remotes.first?.name
            var refspec = b.name
            let upstream = b.upstream.map { $0.split(separator: "/", maxSplits: 1).map(String.init) }
            if let up = upstream, up.count == 2 { remote = up[0]; if up[1] != b.name { refspec = "\(b.name):\(up[1])" } }
            guard let remote else { await Alerts.ask(String(localized: "This repository has no remote", comment: "Alert title"), on: window); return }
            let publish = upstream == nil
            try await SyncCoordinator.shared.perform(String(localized: "Pushing…", comment: "Sync progress title"), repo: repo) { g, p in
                try await g.push(remote: remote, branch: refspec, setUpstream: publish, onProgress: p)
            }
        } catch { await Alerts.fail(String(localized: "Push failed", comment: "Alert title"), error, on: window) }
    }

    private static func deleteRemote(_ b: Branch, _ repo: Repo, _ window: NSWindow?) async {
        let parts = b.name.split(separator: "/", maxSplits: 1).map(String.init)
        guard parts.count == 2 else { return }
        let name = BranchUI.short(b.name, 30)
        let r = await Alerts.ask(String(localized: "Delete “\(name)” on the remote?", comment: "Alert title"),
                                   String(localized: "This removes the branch from “\(parts[0])” for everyone. Local branches are kept.", comment: "Alert message"),
                                   buttons: [String(localized: "Delete", comment: "Alert button"), String(localized: "Cancel", comment: "Alert button")],
                                   destructive: true, on: window)
        guard r == 0 else { return }
        do { try await repo.git.deleteRemoteBranch(remote: parts[0], parts[1]); repo.notifyChanged() }
        catch { repo.notifyChanged(); await Alerts.fail(String(localized: "Couldn't delete remote branch", comment: "Alert title"), error, on: window) }
    }

    private static func mergeTag(_ tag: String, _ repo: Repo, _ window: NSWindow?) async {
        let cur = await repo.git.currentBranch() ?? String(localized: "the current branch", comment: "Fallback branch name inside an alert title")
        let r = await Alerts.ask(String(localized: "Merge tag “\(tag)” into “\(cur)”?", comment: "Alert title"),
                                   buttons: [String(localized: "Merge", comment: "Alert button"), String(localized: "Cancel", comment: "Alert button")],
                                   style: .informational, on: window)
        guard r == 0 else { return }
        do { try await repo.git.merge(tag); repo.notifyChanged() }
        catch { await BranchActions.handleFailure(String(localized: "Merge failed", comment: "Alert title"), error, repo: repo, window: window) }
    }

    /// Locates the stash by SHA right before acting (indexes shift when stashes are added or dropped).
    private static func applyStash(_ st: Stash, _ repo: Repo, _ window: NSWindow?) async {
        guard let target = try? await repo.git.stashes().first(where: { $0.sha == st.sha }) else {
            await Alerts.ask(String(localized: "This stash no longer exists", comment: "Alert title"), on: window)
            repo.notifyChanged()
            return
        }
        do { try await repo.git.stashApply(target); repo.notifyChanged() }
        catch { await BranchActions.handleFailure(String(localized: "Couldn't apply stash", comment: "Alert title"), error, repo: repo, window: window) }
    }
}

extension SidebarViewController {
    /// Header context menu: Show in Finder, Open in… (same targets as the toolbar's Open In menu).
    fileprivate func fillHeaderMenu(_ menu: NSMenu) {
        let finder = menu.addItem(withTitle: String(localized: "Show in Finder", comment: "Sidebar menu item"), action: #selector(MainWindowController.showInFinder(_:)), keyEquivalent: "")
        finder.image = NSImage(systemSymbolName: "folder", accessibilityDescription: nil)
        let sub = NSMenu()
        for app in InstalledApps.editors {
            let item = sub.addItem(withTitle: app.name, action: #selector(MainWindowController.openInEditor(_:)), keyEquivalent: "")
            item.image = app.icon
            item.representedObject = app.bundleID
        }
        let shell = InstalledApps.app(AppSettings.shellBundleID) ?? InstalledApps.app("com.apple.Terminal")
        if !sub.items.isEmpty { sub.addItem(.separator()) }
        let term = sub.addItem(withTitle: InstalledApps.openInShellTitle(shell), action: #selector(MainWindowController.openInTerminal(_:)), keyEquivalent: "")
        term.image = shell?.icon
        let open = menu.addItem(withTitle: String(localized: "Open in…", comment: "Sidebar header menu: submenu of editors and terminal"), action: nil, keyEquivalent: "")
        open.image = NSImage(systemSymbolName: "arrow.up.forward.app", accessibilityDescription: nil)
        open.submenu = sub
    }
}
