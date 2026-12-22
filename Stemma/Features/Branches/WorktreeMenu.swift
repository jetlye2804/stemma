import AppKit

/// Menu content shared by the sidebar's Worktrees section and the branch popover's Worktrees tab.
@MainActor enum WorktreeMenu {
    enum Entry {
        case item(title: String, symbol: String, enabled: Bool, run: () -> Void)
        case separator
    }

    private static func task(_ run: @escaping () async -> Void) -> () -> Void { { Task { await run() } } }

    /// Context menu of one worktree row. `repo` is the window's repo (the one merges go into).
    static func entries(for w: Worktree, repo: Repo, window: NSWindow?) -> [Entry] {
        let isCurrent = WorktreeActions.same(w.path, repo.path)
        let exists = FileManager.default.fileExists(atPath: w.path)
        let def = WorktreeStatusCache.shared.defaultBranch
        let canCompare = exists && def != nil && w.branch != def && !w.isBare
        var out: [Entry] = [
            .item(title: String(localized: "Open", comment: "Worktree menu item: open in a tab"), symbol: "arrow.up.forward.app", enabled: exists && !isCurrent,
                  run: task { await BranchActions.openWorktree(w, window: window) }),
            .item(title: String(localized: "Open in Editor", comment: "Worktree menu item"), symbol: "chevron.left.forwardslash.chevron.right", enabled: exists,
                  run: { WorktreeActions.openInEditor(w, window: window) }),
            .item(title: String(localized: "Open in Terminal", comment: "Worktree menu item"), symbol: "terminal", enabled: exists,
                  run: { WorktreeActions.openInTerminal(w, window: window) }),
            .item(title: String(localized: "Show in Finder", comment: "Worktree menu item"), symbol: "folder", enabled: exists, run: { WorktreeActions.showInFinder(w) }),
            .separator,
            .item(title: def.map { String(localized: "Compare with “\($0)”…", comment: "Worktree menu item; default branch name") } ?? String(localized: "Compare with Default Branch…", comment: "Worktree menu item"),
                  symbol: "arrow.left.arrow.right", enabled: canCompare, run: task { await WorktreeActions.compare(w, repo: repo, window: window) }),
            .item(title: String(localized: "Merge into Current Branch…", comment: "Worktree menu item"), symbol: "arrow.triangle.merge", enabled: w.branch != nil && !isCurrent,
                  run: task { await WorktreeActions.merge(w, repo: repo, window: window) }),
            .separator,
            .item(title: String(localized: "Copy Path", comment: "Worktree menu item"), symbol: "doc.on.doc", enabled: true, run: { WorktreeActions.copyPath(w) }),
            .separator,
            .item(title: String(localized: "Remove Worktree…", comment: "Worktree menu item"), symbol: "trash", enabled: !w.isMain && !isCurrent,
                  run: task { await BranchActions.removeWorktree(w, repo: repo, window: window) }),
            .item(title: String(localized: "Remove Worktree and Delete Branch…", comment: "Worktree menu item"), symbol: "trash.fill", enabled: !w.isMain && !isCurrent && w.branch != nil,
                  run: task { await WorktreeActions.removeAndDeleteBranch(w, repo: repo, window: window) }),
        ]
        if !exists {
            out.append(.separator)
            out.append(.item(title: String(localized: "Prune Stale Worktrees…", comment: "Worktree menu item"), symbol: "scissors", enabled: true,
                             run: task { await WorktreeActions.prune(repo: repo, window: window) }))
        }
        return out
    }

    /// Menu of the "Worktrees" section header.
    static func sectionEntries(repo: Repo, window: NSWindow?) -> [Entry] {
        [
            .item(title: String(localized: "New Worktree…", comment: "Worktree section menu item"), symbol: "folder.badge.plus", enabled: true,
                  run: task { await BranchActions.newWorktree(repo: repo, window: window) }),
            .separator,
            .item(title: String(localized: "Clean Up Merged Worktrees…", comment: "Worktree section menu item"), symbol: "sparkles", enabled: true,
                  run: task { await WorktreeCleanupSheet.present(repo: repo, window: window) }),
            .item(title: String(localized: "Prune Stale Worktrees…", comment: "Worktree section menu item"), symbol: "scissors", enabled: true,
                  run: task { await WorktreeActions.prune(repo: repo, window: window) }),
        ]
    }
}
