import Foundation

nonisolated extension GitClient {
    /// Fetch, then fast-forward the other local branches that are only behind their upstream (same as GitHub Desktop).
    /// The current branch is not changed: the user pulls it.
    func fetchAndFastForward(remote: String? = nil, onProgress: (@Sendable (String) -> Void)? = nil) async throws {
        try await fetch(remote: remote, onProgress: onProgress)
        let all = try await branches()
        let remoteNames = Set(all.filter(\.isRemote).map(\.name))
        // git stops the whole command when one target branch is checked out in any worktree, so those are left out here.
        // shortcut: a worktree in the middle of a rebase reports no branch and makes this throw, list them from rebase-merge/head-name if it occurs.
        let checkedOut = Set(try await worktrees().compactMap(\.branch))
        let pairs = all.compactMap { b -> String? in
            guard !b.isRemote, !b.isCurrent, !checkedOut.contains(b.name), b.behind > 0, b.ahead == 0,
                  let up = b.upstream, remoteNames.contains(up) else { return nil }
            return "refs/remotes/\(up):\(b.fullRef)"
        }
        guard !pairs.isEmpty else { return }
        // No FETCH_HEAD write: its date is the "last fetched" time. git itself refuses each pair that is not a fast-forward (exit 1).
        let args = ["fetch", ".", "--show-forced-updates", "--no-write-fetch-head", "--stdin"]
        let r = try await runRaw(args, stdin: Data(pairs.joined(separator: "\n").utf8), env: ["GIT_REFLOG_ACTION": "pull"])
        guard r.status == 0 || r.status == 1 else {
            throw GitError(args: args, status: r.status, message: r.err.trimmingCharacters(in: .whitespacesAndNewlines))
        }
    }
}
