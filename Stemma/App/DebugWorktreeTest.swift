#if DEBUG
import AppKit

/// `Stemma -repoStore /tmp/ag-wt/repos.json -sessionKey t -snapshot /tmp/x.png -wtTest 1` (fixture from scripts/qa-worktrees.sh):
/// drives the mutating worktree actions through the real UI code, auto-pressing the confirmation buttons by title
/// (only titles on the allow list below), prints one RESULT line per scenario and exits. Never used outside /tmp fixtures.
@MainActor enum DebugWorktreeTest {
    private static let allowed: Set<String> = ["Remove and Delete Branch", "Delete Anyway", "Remove", "Force Remove", "Prune", "OK"]

    private static func buttons(in v: NSView) -> [NSButton] { (v as? NSButton).map { [$0] } ?? [] + v.subviews.flatMap(buttons) }

    /// Presses allow-listed buttons of any sheet attached to `window` until cancelled.
    private static func autoConfirm(_ window: NSWindow, log: @escaping (String) -> Void) -> Task<Void, Never> {
        Task {
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(250))
                var sheet = window.attachedSheet
                while let s = sheet?.attachedSheet { sheet = s }
                guard let sheet, let content = sheet.contentView else { continue }
                let all = buttons(in: content)
                let removeN = all.first { $0.title.hasPrefix("Remove ") && $0.title.hasSuffix("Worktrees") }
                if let b = removeN ?? all.first(where: { allowed.contains($0.title) }) {
                    log("press \(b.title)")
                    b.performClick(nil)
                    try? await Task.sleep(for: .milliseconds(400))
                }
            }
        }
    }

    static func run(window: NSWindow, repo: Repo) async {
        func say(_ s: String) { print("RESULT \(s)") }
        let git = repo.git
        func wt(_ branch: String) async -> Worktree? { (try? await git.worktrees())?.first { $0.branch == branch } }
        if let added = try? await RepoStore.shared.add(path: "/tmp/ag-wt/wt-fresh") {   // Add Existing pointing at a worktree folder
            let parent = RepoStore.shared.repos.first { $0.id == added.worktreeOf }?.name
            say("add worktree folder: worktreeOf=\(parent ?? "nil") title=\(added.name)")
        }
        let clicker = autoConfirm(window) { say($0) }
        defer { clicker.cancel() }
        WorktreeStatusCache.shared.load((try? await git.worktrees()) ?? [], repo: repo)
        try? await Task.sleep(for: .seconds(1))

        if let w = await wt("feat/merged-b") {
            await WorktreeActions.removeAndDeleteBranch(w, repo: repo, window: window)
            let gone = await wt("feat/merged-b") == nil, folder = FileManager.default.fileExists(atPath: w.path)
            let branches = ((try? await git.branches()) ?? []).map(\.name)
            say("merged-b remove+delete: worktree gone=\(gone) folderExists=\(folder) branchExists=\(branches.contains("feat/merged-b"))")
        }
        if let w = await wt("feat/unmerged") {
            await WorktreeActions.removeAndDeleteBranch(w, repo: repo, window: window)
            let branches = ((try? await git.branches()) ?? []).map(\.name)
            say("unmerged remove+delete (confirm Delete Anyway): worktree gone=\(await wt("feat/unmerged") == nil) branchExists=\(branches.contains("feat/unmerged"))")
        }
        if let w = await wt("feat/dirty") {
            await BranchActions.removeWorktree(w, repo: repo, window: window)   // Remove, then Force Remove
            let branches = ((try? await git.branches()) ?? []).map(\.name)
            say("dirty remove (force): worktree gone=\(await wt("feat/dirty") == nil) branchKept=\(branches.contains("feat/dirty"))")
        }
        await WorktreeActions.prune(repo: repo, window: window)
        say("prune: feat/gone listed afterwards=\(await wt("feat/gone") != nil)")
        await WorktreeCleanupSheet.present(repo: repo, window: window)   // clicker presses "Remove N Worktrees", then OK on the result
        try? await Task.sleep(for: .seconds(4))
        let left = ((try? await git.worktrees()) ?? []).compactMap(\.branch)
        say("cleanup: remaining worktree branches=\(left.sorted())")
        say("stores: \(RepoStore.shared.repos.map(\.name))")
        say("tabs: \(Workspace.shared.controllers.compactMap { $0.repo?.name })")
        exit(0)
    }
}
#endif
