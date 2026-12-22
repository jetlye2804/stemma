import AppKit

/// Worktree operations beyond create/open/remove (those live in `BranchActions`): editor/terminal, compare,
/// remove + delete branch, prune. All mutating ones confirm first and never touch the main worktree.
@MainActor enum WorktreeActions {
    /// A path is "the same folder" even when one side goes through /tmp -> /private/tmp.
    static func same(_ a: String, _ b: String) -> Bool { WorktreeStatusCache.key(a) == WorktreeStatusCache.key(b) }

    /// Branch tab/title text of a worktree (`<branch>` or `detached @ <sha>`), short name of the folder as detail.
    static func folderName(_ w: Worktree) -> String { URL(fileURLWithPath: w.path).lastPathComponent }

    // MARK: Open in / Finder / Copy

    static func openInEditor(_ w: Worktree, window: NSWindow?) {
        let probe = Repo(path: w.path, name: folderName(w))
        guard let app = InstalledApps.editor(for: probe) else {
            Task { await Alerts.ask(String(localized: "No supported editor found", comment: "Alert title"),
                                      String(localized: "Install an editor such as Visual Studio Code, Grok Build or Xcode, then choose it in Settings > Integrations.", comment: "Alert message"), on: window) }
            return
        }
        open(w, with: app.url, window: window)
    }

    static func openInTerminal(_ w: Worktree, window: NSWindow?) {
        let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: AppSettings.shellBundleID)
            ?? NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.Terminal")
        if let url { open(w, with: url, window: window) }
    }

    private static func open(_ w: Worktree, with app: URL, window: NSWindow?) {
        Task {
            do { try await NSWorkspace.shared.open([URL(fileURLWithPath: w.path)], withApplicationAt: app, configuration: NSWorkspace.OpenConfiguration()) }
            catch { await Alerts.fail(String(localized: "Couldn't open worktree", comment: "Alert text"), error, on: window) }
        }
    }

    static func showInFinder(_ w: Worktree) { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: w.path)]) }

    static func copyPath(_ w: Worktree) {
        NSPasteboard.copy(w.path)
    }

    // MARK: Compare / merge

    static func compare(_ w: Worktree, repo: Repo, window: NSWindow?) async {
        guard let def = await repo.git.localDefaultBranch() else {
            await Alerts.ask(String(localized: "No default branch found", comment: "Alert title"),
                               String(localized: "This repository has neither a “main” nor a “master” branch to compare with.", comment: "Alert message"), on: window)
            return
        }
        BranchUI.presentSheet(WorktreeCompareSheet(repo: repo, base: def, ref: w.branch ?? w.head ?? "HEAD", refTitle: WorktreeText.title(w)), on: window)
    }

    /// Merges the worktree's branch into the branch checked out in this window (existing merge sheet, preselected).
    static func merge(_ w: Worktree, repo: Repo, window: NSWindow?) async {
        guard let b = w.branch else { return }
        await BranchActions.merge(repo: repo, window: window, preselect: b)
    }

    // MARK: Remove

    /// Closes the worktree's tab and drops its saved entry after the folder is gone.
    static func forget(path: String) {
        WorktreeStatusCache.shared.forget(path: path)
        for r in RepoStore.shared.repos where same(r.path, path) {
            Workspace.shared.close(r)
            RepoStore.shared.remove(r)
        }
    }

    /// Merged into the local default branch? (`merge-base --is-ancestor`). nil = no default branch to judge by.
    static func isMerged(_ w: Worktree, git: GitClient) async -> Bool? {
        guard let def = await git.localDefaultBranch(), let ref = w.branch ?? w.head else { return nil }
        return (try? await git.runRaw(["merge-base", "--is-ancestor", ref, def]))?.status == 0
    }

    /// Confirms (asking about unmerged work up front), removes the folder, then deletes the branch.
    /// Order matters: git refuses to delete a branch that is still checked out in a worktree.
    static func removeAndDeleteBranch(_ w: Worktree, repo: Repo, window: NSWindow?) async {
        guard !w.isMain, !same(w.path, repo.path), let branch = w.branch else { return }
        let git = repo.git
        let merged = await isMerged(w, git: git) ?? false
        let name = folderName(w)
        let r: Int
        if merged {
            r = await Alerts.ask(String(localized: "Remove worktree “\(name)” and delete branch “\(BranchUI.short(branch, 30))”?", comment: "Alert title"),
                                   String(localized: "The folder is deleted. The branch is fully merged, so no commits are lost.", comment: "Alert message"),
                                   buttons: [String(localized: "Remove and Delete Branch", comment: "Alert button"), String(localized: "Cancel", comment: "Alert button")], destructive: true, on: window)
        } else {
            r = await Alerts.ask(String(localized: "“\(BranchUI.short(branch, 30))” isn't merged", comment: "Alert title"),
                                   String(localized: "Commits that exist only on this branch will become unreachable (recoverable via reflog for a while). The worktree folder “\(name)” is deleted too.", comment: "Alert message"),
                                   buttons: [String(localized: "Delete Anyway", comment: "Alert button"), String(localized: "Cancel", comment: "Alert button")], destructive: true, on: window)
        }
        guard r == 0 else { return }
        do {
            do { try await git.removeWorktree(path: w.path) } catch {
                guard error.localizedDescription.contains("--force") else { throw error }
                let f = await Alerts.ask(String(localized: "This worktree has uncommitted changes", comment: "Alert text"), String(localized: "Removing it will discard them.", comment: "Alert text"),
                                           buttons: [String(localized: "Force Remove", comment: "Alert button"), String(localized: "Cancel", comment: "Alert button")], destructive: true, on: window)
                guard f == 0 else { return }
                try await git.removeWorktree(path: w.path, force: true)
            }
            forget(path: w.path)
            try await git.deleteBranch(branch, force: true)   // merged or explicitly confirmed above
            repo.notifyChanged()
        } catch {
            repo.notifyChanged()
            await Alerts.fail(String(localized: "Couldn't remove worktree", comment: "Alert text"), error, on: window)
        }
    }

    // MARK: Prune

    /// Lists what `git worktree prune` would drop (folders that no longer exist), confirms, then prunes.
    static func prune(repo: Repo, window: NSWindow?) async {
        let git = repo.git
        guard let dry = try? await git.runRaw(["worktree", "prune", "--dry-run", "--verbose"]) else { return }
        let lines = (dry.out + dry.err).split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        guard !lines.isEmpty else {
            await Alerts.ask(String(localized: "Nothing to prune", comment: "Alert title"), String(localized: "Every worktree folder still exists.", comment: "Alert message"), style: .informational, on: window)
            return
        }
        let r = await Alerts.ask(String(localized: "Prune \(lines.count) stale worktrees?", comment: "Alert title; number of entries"),
                                   lines.joined(separator: "\n") + "\n\n" + String(localized: "Only git's bookkeeping for folders that no longer exist is removed. Branches are kept.", comment: "Alert message"),
                                   buttons: [String(localized: "Prune", comment: "Alert button"), String(localized: "Cancel", comment: "Alert button")], destructive: true, on: window)
        guard r == 0 else { return }
        do { try await git.run("worktree", "prune"); repo.notifyChanged() }
        catch { await Alerts.fail(String(localized: "Couldn't prune worktrees", comment: "Alert title"), error, on: window) }
    }
}

extension MainWindowController {
    @objc func cleanUpMergedWorktrees(_ sender: Any?) {
        guard let repo else { return }
        Task { await WorktreeCleanupSheet.present(repo: repo, window: window) }
    }
}
