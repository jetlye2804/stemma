import AppKit

nonisolated struct PRPreviewEntry: Sendable { var file: FileChange; var added: Int?; var deleted: Int? }

/// Everything the preview shows for `base...HEAD`.
nonisolated struct PRPreviewData: Sendable {
    var commits: [Commit] = []
    var files: [PRPreviewEntry] = []
    var fullDiff = ""
    var conflicts: [String]?   // nil = could not be determined
    var mergeBase: String?
}

nonisolated struct PRPublishState: Sendable {
    var branch: String?        // nil = detached HEAD
    var remote = "origin"
    var hasUpstream = false
    var ahead = 0
}

/// Module-private read-only git helpers for the PR preview / create flow.
nonisolated extension GitClient {
    /// Remote-tracking branches ("origin/main"), without the symbolic `HEAD`.
    func prRemoteBranches() async -> [String] {
        ((try? await branches()) ?? []).filter { $0.isRemote && !$0.fullRef.hasSuffix("/HEAD") }.map(\.name).sorted()
    }

    /// GitHub's default branch, else `origin/HEAD`, else main/master, else the first remote branch.
    func prDefaultBase(in remoteBranches: [String], githubDefault: String?) async -> String? {
        if let d = githubDefault, let m = remoteBranches.first(where: { $0 == "origin/\(d)" }) ?? remoteBranches.first(where: { $0.hasSuffix("/\(d)") }) { return m }
        if let h = (try? await run("symbolic-ref", "--short", "refs/remotes/origin/HEAD"))?.trimmingCharacters(in: .whitespacesAndNewlines), remoteBranches.contains(h) { return h }
        return ["origin/main", "origin/master"].first(where: remoteBranches.contains) ?? remoteBranches.first
    }

    func prPublishState() async -> PRPublishState {
        guard let st = try? await status() else { return PRPublishState() }
        var s = PRPublishState(branch: st.branch, hasUpstream: st.upstream != nil, ahead: st.ahead)
        if let up = st.upstream, let r = up.split(separator: "/").first { s.remote = String(r) }
        else if let r = (try? await remotes())?.first?.name { s.remote = r }
        return s
    }

    func prPreview(base: String) async -> PRPreviewData {
        let range = "\(base)...HEAD"
        async let commits = try? log(["\(base)..HEAD"], limit: 300)
        async let files = try? files(inRange: range)
        async let numstat = try? run("diff", "--numstat", "-z", "-M", range)
        async let diff = try? self.diff(range: range)
        async let conflicts = mergeConflicts(with: base)
        async let mergeBase = try? run("merge-base", base, "HEAD")
        let stats = await HistoryCommitDetailView.parseNumstat(numstat ?? "")
        return PRPreviewData(commits: await commits ?? [], files: (await files ?? []).map { PRPreviewEntry(file: $0, added: stats[$0.path]?.0, deleted: stats[$0.path]?.1) },
                             fullDiff: await diff ?? "", conflicts: await conflicts,
                             mergeBase: (await mergeBase)?.trimmingCharacters(in: .whitespacesAndNewlines))
    }
}

@MainActor enum PRFlow {
    #if DEBUG
    /// `-dryRunCreatePR`: build and show the gh command instead of pushing / creating anything.
    static var dryRun: Bool { UserDefaults.standard.bool(forKey: "dryRunCreatePR") }
    #else
    static var dryRun: Bool { false }
    #endif

    /// "origin/feature/x" -> "feature/x"
    static func branchName(_ remoteBranch: String) -> String { String(remoteBranch.drop { $0 != "/" }.dropFirst()) }

    static func parentWindow(_ window: NSWindow?) -> NSWindow? {
        var w = window ?? BranchUI.mainWindow
        while let p = w?.sheetParent { w = p }
        return w
    }

    /// Repo + GitHub slug of the window, or an explanatory alert.
    private static func githubRepo(on window: NSWindow?) async -> (Repo, String)? {
        guard let repo = MainWindowController.repo(in: window), let slug = repo.githubSlug else {
            await Alerts.ask(String(localized: "Not a GitHub repository", comment: "Alert title: pull request on a repo without a GitHub remote"),
                               String(localized: "Pull requests need a repository whose remote is on GitHub.", comment: "Alert text"), on: window)
            return nil
        }
        return (repo, slug)
    }

    static func preview(on window: NSWindow?) {
        let window = parentWindow(window)
        Task {
            guard let (repo, slug) = await githubRepo(on: window) else { return }
            let git = repo.git
            async let info = try? GitHubAPI.repoInfo(slug)
            let remote = await git.prRemoteBranches()
            guard let base = await git.prDefaultBase(in: remote, githubDefault: await info?.defaultBranch) else {
                await Alerts.ask(String(localized: "No remote branches found", comment: "Alert title"),
                                   String(localized: "Fetch the remote first, then try again.", comment: "Alert text"), on: window)
                return
            }
            BranchUI.presentSheet(PRPreviewSheet(repo: repo, bases: remote, base: base), resizable: true, on: window)
        }
    }

    static func create(on window: NSWindow?, base: String? = nil) {
        let window = parentWindow(window)
        Task {
            guard let (repo, slug) = await githubRepo(on: window) else { return }
            guard GH.isInstalled, await GH.isLoggedIn() else {
                let installed = GH.isInstalled   // without gh the alert must say so: "Sign in" alone sends the user in a circle
                let r = await Alerts.ask(installed ? String(localized: "Sign in to GitHub", comment: "Alert title") : String(localized: "GitHub CLI not found", comment: "Alert title when gh is not installed"),
                                           installed ? String(localized: "Creating a pull request uses your GitHub CLI account. Sign in from Settings first.", comment: "Alert text")
                                                     : String(localized: "Install the GitHub CLI (brew install gh), then sign in from Settings.", comment: "Alert text when gh is not installed"),
                                           buttons: [String(localized: "Sign in…", comment: "Button"), String(localized: "Cancel", comment: "Button")], on: window)
                if r == 0 { SettingsWindowController.shared.show(paneIndex: 2) }
                return
            }
            let git = repo.git
            let state = await git.prPublishState()
            guard let head = state.branch else {
                await Alerts.ask(String(localized: "Can't create a pull request from a detached HEAD", comment: "Alert title"),
                                   String(localized: "Check out a branch first.", comment: "Alert text"), on: window)
                return
            }
            async let info = try? GitHubAPI.repoInfo(slug)
            let remote = await git.prRemoteBranches()
            let defaultBase = await git.prDefaultBase(in: remote, githubDefault: await info?.defaultBranch)
            guard let chosen = base ?? defaultBase else {
                await Alerts.ask(String(localized: "No remote branches found", comment: "Alert title"),
                                   String(localized: "Fetch the remote first, then try again.", comment: "Alert text"), on: window)
                return
            }
            let commits = Array(((try? await git.log(["\(chosen)..HEAD"], limit: 100)) ?? []).reversed())
            let body = commits.count == 1 ? ((try? await git.run("show", "-s", "--format=%b", commits[0].sha))?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "")
                                          : commits.map { "- \($0.subject)" }.joined(separator: "\n")
            let title = commits.count == 1 ? commits[0].subject : humanize(head)
            BranchUI.presentSheet(PRCreateSheet.make(repo: repo, slug: slug, head: head, bases: remote, base: chosen, title: title, body: body, state: state, window: window), resizable: true, on: window)
        }
    }

    /// "feature/add-login_page" -> "Add login page"
    static func humanize(_ branch: String) -> String {
        let s = (branch.split(separator: "/").last.map(String.init) ?? branch).replacingOccurrences(of: "[-_]+", with: " ", options: .regularExpression)
        return s.prefix(1).uppercased() + s.dropFirst()
    }

    /// Pushes the current branch (publishing it when it has no upstream). Never forces. False = not published.
    static func publish(_ repo: Repo, on window: NSWindow?) async -> Bool {
        do {
            guard let t = try await SyncActions.target(repo.git), !t.remote.isEmpty else {
                await Alerts.ask(String(localized: "This repository has no remote", comment: "Alert text"), on: window)
                return false
            }
            try await SyncCoordinator.shared.perform(String(localized: "Pushing…", comment: "Sync progress title"), repo: repo) { g, p in
                try await g.push(remote: t.remote, branch: t.refspec, setUpstream: !t.hasUpstream, onProgress: p)
            }
            let s = await repo.git.prPublishState()
            return s.hasUpstream && s.ahead == 0
        } catch {
            await Alerts.fail(String(localized: "Push failed", comment: "Alert title"), error, on: window)
            return false
        }
    }
}

extension MainWindowController {
    @objc func previewPullRequest(_ sender: Any?) { PRFlow.preview(on: window) }
    @objc func createPullRequest(_ sender: Any?) { PRFlow.create(on: window) }
}
