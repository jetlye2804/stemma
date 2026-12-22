import AppKit

/// GitHub Desktop-compatible stash helpers: one stash per branch, message `!!GitHub_Desktop<branch>`.
enum ChangesStash {
    /// True while a stash operation runs; the Changes tab skips reloads meanwhile.
    static var busy = false

    static func message(branch: String) -> String { "!!GitHub_Desktop<\(branch)>" }

    static func find(_ stashes: [Stash], branch: String?) -> Stash? {
        guard let branch else { return nil }
        return stashes.first { $0.message.hasSuffix(message(branch: branch)) }
    }

    /// Stashes working changes (including untracked), replacing an existing stash of the branch after confirmation.
    static func stash(repo: Repo, window: NSWindow?) async {
        guard !busy else { return }
        let client = repo.git
        guard let status = try? await client.status(), !status.files.isEmpty else {
            await Alerts.ask(String(localized: "No local changes to stash", comment: "Alert title"), on: window)
            return
        }
        let branch = status.branch ?? "HEAD"
        let old = find((try? await client.stashes()) ?? [], branch: branch)
        if old != nil {
            guard await Alerts.confirm(String(localized: "Replace the existing stash on “\(branch)”?", comment: "Alert title; branch name"),
                                       String(localized: "GitHub Desktop keeps one stash per branch. The previous stash will be discarded.", comment: "Alert detail when replacing a stash"),
                                       action: String(localized: "Replace", comment: "Destructive alert button"), on: window) else { return }
        }
        busy = true
        defer { busy = false; repo.notifyChanged() }
        do {
            try await client.stash(message: message(branch: branch))
            let all = try await client.stashes()
            guard let new = find(all, branch: branch), new.sha != old?.sha else {
                throw GitError(args: ["stash"], status: 0, message: String(localized: "Nothing was stashed.", comment: "UI text"))
            }
            // Drop the previous stash only now that the new one is verified; locate it by SHA.
            if let old, let again = all.first(where: { $0.sha == old.sha }) { try await client.stashDrop(again) }
        } catch { Alerts.show(error, on: window) }
    }

    /// Pops `stash` (default: the current branch's); on conflict opens the conflicts sheet.
    static func pop(repo: Repo, stash: Stash? = nil, window: NSWindow?) async {
        guard !busy else { return }
        let client = repo.git
        let all = (try? await client.stashes()) ?? []
        let target: Stash?
        if let stash { target = all.first { $0.sha == stash.sha } }   // by SHA: indices may have shifted
        else { target = find(all, branch: await client.currentBranch()) }
        guard let target else {
            await Alerts.ask(stash == nil ? String(localized: "No stash for this branch", comment: "Alert title") : String(localized: "This stash no longer exists", comment: "Alert title"),
                             stash == nil ? String(localized: "Use Stash All Changes first.", comment: "Alert detail") : "", on: window)
            repo.notifyChanged()
            return
        }
        busy = true
        defer { busy = false; repo.notifyChanged() }
        do { try await client.stashPop(target) } catch {
            let op = await client.operationState()
            let conflicts = (try? await client.status().conflicted) ?? []
            if op != .none || !conflicts.isEmpty {
                if let window { ConflictsSheet.present(repo: repo, on: window) }
            } else { Alerts.show(error, on: window) }
        }
    }

    static func drop(repo: Repo, stash: Stash, window: NSWindow?) async {
        guard !busy else { return }
        guard await Alerts.confirm(String(localized: "Discard the stashed changes?", comment: "Alert title"), String(localized: "This cannot be undone.", comment: "Alert detail"),
                                   action: String(localized: "Discard", comment: "Destructive alert button"), on: window) else { return }
        busy = true
        defer { busy = false; repo.notifyChanged() }
        do {
            guard let target = try await repo.git.stashes().first(where: { $0.sha == stash.sha }) else { return }
            try await repo.git.stashDrop(target)
        } catch { Alerts.show(error, on: window) }
    }
}

extension MainWindowController {
    @objc func stashChanges(_ sender: Any?) {
        guard let repo else { return }
        Task { await ChangesStash.stash(repo: repo, window: window) }
    }

    @objc func popStash(_ sender: Any?) {
        guard let repo else { return }
        Task { await ChangesStash.pop(repo: repo, window: window) }
    }
}
