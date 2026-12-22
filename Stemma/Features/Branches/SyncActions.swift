import AppKit

/// Tracks running fetch/pull/push per repo so the toolbar button can show progress and disable itself.
@MainActor final class SyncCoordinator {
    static let shared = SyncCoordinator()
    private var titles: [String: String] = [:]
    private var details: [String: String] = [:]
    func busyTitle(_ repo: Repo) -> String? { titles[repo.path] }
    func detail(_ repo: Repo) -> String { details[repo.path] ?? "" }
    func isBusy(_ repo: Repo) -> Bool { titles[repo.path] != nil }

    /// Runs `op` with busy state (one operation per repo at a time; returns silently if busy); rethrows.
    /// Always `repo.notifyChanged()` afterwards.
    func perform(_ title: String, repo: Repo, _ op: (GitClient, @escaping @Sendable (String) -> Void) async throws -> Void) async throws {
        guard !isBusy(repo) else { return }
        let path = repo.path
        titles[path] = title
        details[path] = ""
        post()
        defer { titles[path] = nil; details[path] = nil; post(); repo.notifyChanged() }
        try await op(repo.git) { line in Task { @MainActor in SyncCoordinator.shared.progress(line, path) } }
    }

    private func progress(_ line: String, _ path: String) {
        guard titles[path] != nil, let p = AddRepoSupport.parseProgress(line), p.percent != nil else { return }
        details[path] = p.summary(withTransfer: false)   // localized phase + percent; the toolbar has no space for the size
        post()
    }

    private func post() { NotificationCenter.default.post(name: .syncStateDidChange, object: nil) }
}

@MainActor enum SyncActions {
    struct Target { var branch: String; var remote: String; var refspec: String; var hasUpstream: Bool }

    static func target(_ git: GitClient) async throws -> Target? {
        let st = try await git.status()
        guard let branch = st.branch else { return nil }
        let remotes = (try? await git.remotes()) ?? []
        if let up = st.upstream {
            let parts = up.split(separator: "/", maxSplits: 1).map(String.init)
            if parts.count == 2 { return Target(branch: branch, remote: parts[0], refspec: parts[1] == branch ? branch : "\(branch):\(parts[1])", hasUpstream: true) }
        }
        let remote = remotes.first { $0.name == "origin" }?.name ?? remotes.first?.name
        guard let remote else { return Target(branch: branch, remote: "", refspec: branch, hasUpstream: false) }
        return Target(branch: branch, remote: remote, refspec: branch, hasUpstream: false)
    }

    static func push(window: NSWindow?, force: Bool = false) {
        guard let repo = MainWindowController.repo(in: window) else { return }
        Task {
            do {
                guard let t = try await target(repo.git) else {
                    await Alerts.ask(String(localized: "Can't push a detached HEAD", comment: "Alert text"), String(localized: "Check out a branch first.", comment: "User-visible text in branch, sync or conflict UI"), on: window); return
                }
                guard !t.remote.isEmpty else { await Alerts.ask(String(localized: "This repository has no remote", comment: "Alert text"), on: window); return }
                var lease: String?
                if force {
                    // Verified right now: every upstream-only commit is a rebased copy of a local one, or was in this branch before it was rewritten.
                    switch await repo.git.forcePushCheck() {
                    case .safe(let sha): lease = sha
                    case .remoteHasNewCommits:
                        await Alerts.ask(String(localized: "Remote has new commits", comment: "Alert text"), String(localized: "Someone pushed commits to “\(t.remote)/\(t.branch)” that you don't have. Pull first; a force push would delete them.", comment: "User-visible text in branch, sync or conflict UI"), on: window); return
                    case .notDiverged:
                        await Alerts.ask(String(localized: "Nothing to force push", comment: "Alert text"), String(localized: "The branch hasn't diverged from its upstream. Use Push or Pull.", comment: "User-visible text in branch, sync or conflict UI"), on: window); return
                    }
                    guard t.refspec == t.branch else {
                        await Alerts.ask(String(localized: "Can't force push", comment: "Alert text"), String(localized: "The local branch and its upstream have different names.", comment: "User-visible text in branch, sync or conflict UI"), on: window); return
                    }
                    let r = await Alerts.ask(String(localized: "Force push “\(BranchUI.short(t.branch, 30))” to \(t.remote)?", comment: "Alert text"),
                        String(localized: "This replaces the remote branch with your local history (for example after a rebase). It is only done if “\(t.remote)/\(t.branch)” is still exactly what was checked just now; otherwise git refuses.", comment: "User-visible text in branch, sync or conflict UI"),
                        buttons: [String(localized: "Force Push", comment: "Button or title text"), String(localized: "Cancel", comment: "User-visible text in branch, sync or conflict UI")], destructive: true, on: window)
                    guard r == 0 else { return }
                }
                try await SyncCoordinator.shared.perform(force ? String(localized: "Force pushing…", comment: "User-visible text in branch, sync or conflict UI") : String(localized: "Pushing…", comment: "User-visible text in branch, sync or conflict UI"), repo: repo) { g, p in
                    try await g.push(remote: t.remote, branch: t.refspec, setUpstream: !t.hasUpstream, forceWithLeaseExpecting: lease, onProgress: p)
                }
            } catch { await Alerts.fail(force ? String(localized: "Force push failed", comment: "Alert text") : String(localized: "Push failed", comment: "User-visible text in branch, sync or conflict UI"), error, on: window) }
        }
    }

    static func pull(window: NSWindow?) {
        guard let repo = MainWindowController.repo(in: window) else { return }
        Task {
            do {
                try await SyncCoordinator.shared.perform(String(localized: "Pulling…", comment: "User-visible text in branch, sync or conflict UI"), repo: repo) { g, p in try await g.pull(onProgress: p) }
            } catch { await BranchActions.handleFailure(String(localized: "Pull failed", comment: "Alert text"), error, repo: repo, window: window) }
        }
    }

    static func fetch(window: NSWindow?) {
        guard let repo = MainWindowController.repo(in: window) else { return }
        Task {
            do {
                let remote = try await target(repo.git).flatMap { $0.remote.isEmpty ? nil : $0.remote }
                try await SyncCoordinator.shared.perform(String(localized: "Fetching…", comment: "User-visible text in branch, sync or conflict UI"), repo: repo) { g, p in try await g.fetchAndFastForward(remote: remote, onProgress: p) }
            } catch { await Alerts.fail(String(localized: "Fetch failed", comment: "Alert text"), error, on: window) }
        }
    }
}

extension MainWindowController {
    @objc func push(_ sender: Any?) { SyncActions.push(window: window) }
    @objc func forcePushWithLease(_ sender: Any?) { SyncActions.push(window: window, force: true) }
    @objc func pull(_ sender: Any?) { SyncActions.pull(window: window) }
    @objc func fetch(_ sender: Any?) { SyncActions.fetch(window: window) }
}
