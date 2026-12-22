import Foundation

/// Typed git operations shared by all modules. Mutating ops throw `GitError`; after a throw from
/// merge / rebase / cherryPick / revert / pull / stashPop, check `operationState()` or `status().conflicted`
/// and present `ConflictsSheet` if needed. Call `repo.notifyChanged()` after any mutating op.
nonisolated extension GitClient {
    // MARK: Read

    /// Concurrent callers for the same repo (Changes list, toolbar badge, sync button…) share one `git status`
    /// process (a big worktree takes ~0.5 s); any mutation or `Repo.notifyChanged()` ends the sharing window.
    @concurrent func status() async throws -> StatusSummary {
        try await StatusCoalescer.shared.share(directory.path) { try await statusUncached() }
    }

    private func statusUncached() async throws -> StatusSummary {
        Self.parseStatus(try await run("status", "--porcelain=v2", "-z", "--branch", "--untracked-files=all"))
    }

    /// `revs`: ["HEAD"], ["--all"], ["main"], ["main..feature"]. `extra`: e.g. ["--topo-order"], ["--", "path"].
    @concurrent func log(_ revs: [String] = ["HEAD"], limit: Int = 500, skip: Int = 0, extra: [String] = []) async throws -> [Commit] {
        let r = try await runRaw(["log", "--format=\(Self.logFormat)", "--max-count=\(limit)", "--skip=\(skip)"] + revs + extra)
        if r.status != 0 {
            if r.err.contains("does not have any commits") || r.err.contains("unknown revision") { return [] }
            throw GitError(args: ["log"], status: r.status, message: r.err.trimmingCharacters(in: .whitespacesAndNewlines))
        }
        return Self.parseLog(r.out)
    }

    func branches() async throws -> [Branch] {
        let f = ["%(refname)", "%(refname:short)", "%(objectname)", "%(upstream:short)", "%(upstream:track,nobracket)",
                 "%(HEAD)", "%(committerdate:iso-strict)"].joined(separator: "%1f")
        return Self.parseBranches(try await run("for-each-ref", "--format=\(f)", "refs/heads", "refs/remotes"))
    }

    func tags() async throws -> [String] {
        try await run("tag", "--list", "--sort=-creatordate").split(separator: "\n").map(String.init)
    }

    func stashes() async throws -> [Stash] {
        Self.parseStashes(try await run("stash", "list", "--format=%gd%x1f%H%x1f%s"))
    }

    func worktrees() async throws -> [Worktree] {
        Self.parseWorktrees(try await run("worktree", "list", "--porcelain"))
    }

    func remotes() async throws -> [Remote] {
        var seen = Set<String>()
        return try await run("remote", "-v").split(separator: "\n").compactMap { line in
            let parts = line.split(whereSeparator: { $0 == " " || $0 == "\t" })
            guard parts.count >= 2, seen.insert(String(parts[0])).inserted else { return nil }
            return Remote(name: String(parts[0]), url: String(parts[1]))
        }
    }

    // MARK: Diffs

    /// Working-copy diff for one file. Untracked files are shown as all-added.
    func diff(file: FileChange, staged: Bool) async throws -> String {
        if file.isUntracked {
            // --no-index exits 1 when files differ; that's the normal case
            return try await runRaw(["diff", "--no-index", "--", "/dev/null", file.path]).out
        }
        return try await run(["diff", "-M"] + (staged ? ["--cached"] : []) + ["--", file.path])
    }

    /// Files changed by a commit (first-parent diff for merges).
    func files(inCommit sha: String) async throws -> [FileChange] {
        Self.parseNameStatus(try await run("show", "--format=", "--name-status", "-z", "-M", "--first-parent", sha))
    }

    /// Patch of a commit, optionally limited to one path.
    func diff(commit sha: String, path: String? = nil) async throws -> String {
        try await run(["show", "--format=", "--patch", "-M", "--first-parent", sha] + (path.map { ["--", $0] } ?? []))
    }

    /// Files changed in a range, e.g. "origin/main...feature" (PR preview).
    func files(inRange range: String) async throws -> [FileChange] {
        Self.parseNameStatus(try await run("diff", "--name-status", "-z", "-M", range))
    }

    func diff(range: String, path: String? = nil) async throws -> String {
        try await run(["diff", "-M", range] + (path.map { ["--", $0] } ?? []))
    }

    /// Raw file bytes at a revision (`git show <rev>:<path>`); nil if the file doesn't exist there (or root^).
    func blob(_ rev: String, _ path: String) async -> Data? {
        guard let r = try? await runRaw(["show", "\(rev):\(path)"]), r.status == 0 else { return nil }
        return r.stdout
    }

    // MARK: Index / commit

    func stage(_ paths: [String]) async throws { try await runPathspecs(["add"], paths) }
    func stageAll() async throws { try await run("add", "--all") }
    func unstage(_ paths: [String]) async throws { try await runPathspecs(["restore", "--staged"], paths) }
    func unstageAll() async throws { try await run("reset", "-q") }

    func commit(message: String, amend: Bool = false) async throws {
        try await run(["commit", "--file=-"] + (amend ? ["--amend"] : []), stdin: Data(message.utf8))
    }

    /// Discards working-copy changes. New files (untracked or newly added) go to the Trash, not deleted.
    func discard(_ files: [FileChange]) async throws {
        let new = files.filter { $0.isUntracked || $0.index == "A" }
        let tracked = files.filter { !($0.isUntracked || $0.index == "A") }
        for f in new {
            let url = directory.appendingPathComponent(f.path)
            // a staged add may already be gone from disk; nothing to trash then
            if FileManager.default.fileExists(atPath: url.path) { try FileManager.default.trashItem(at: url, resultingItemURL: nil) }
        }
        try await runPathspecs(["rm", "--cached", "-q", "--ignore-unmatch"], new.filter { !$0.isUntracked }.map(\.path))
        try await runPathspecs(["restore", "--source=HEAD", "--staged", "--worktree"],
                               tracked.flatMap { [$0.path] + ($0.oldPath.map { [$0] } ?? []) })
    }

    /// Passes paths via stdin (no ARG_MAX limit with thousands of files) and literally (`[1].txt` is not a glob).
    private func runPathspecs(_ args: [String], _ paths: [String]) async throws {
        guard !paths.isEmpty else { return }
        try await run(args + ["--pathspec-from-file=-", "--pathspec-file-nul"],
                      stdin: Data(paths.joined(separator: "\0").utf8), env: ["GIT_LITERAL_PATHSPECS": "1"])
    }

    // MARK: Branches / tags

    func checkout(_ branch: String) async throws { try await run("switch", branch) }
    /// Checks out a remote branch as a new local tracking branch ("origin/feature" -> "feature").
    func checkoutRemote(_ remoteBranch: String) async throws { try await run("switch", "--track", remoteBranch) }
    func checkoutDetached(_ sha: String) async throws { try await run("switch", "--detach", sha) }
    func createBranch(_ name: String, from start: String? = nil, checkout: Bool = true) async throws {
        try await run(checkout ? ["switch", "-c", name] + (start.map { [$0] } ?? []) : ["branch", name] + (start.map { [$0] } ?? []))
    }
    func renameBranch(_ old: String, to new: String) async throws { try await run("branch", "-m", old, new) }
    func deleteBranch(_ name: String, force: Bool = false) async throws { try await run("branch", force ? "-D" : "-d", name) }
    func deleteRemoteBranch(remote: String, _ name: String) async throws { try await run("push", remote, "--delete", name) }

    func createTag(_ name: String, at ref: String = "HEAD", message: String? = nil) async throws {
        try await run(["tag"] + (message.map { ["-a", name, "-m", $0] } ?? [name]) + [ref])
    }
    func deleteTag(_ name: String) async throws { try await run("tag", "-d", name) }

    // MARK: Merge / rebase / pick / revert / reset

    func merge(_ ref: String, noFastForward: Bool = false) async throws {
        try await run(["merge", "--no-edit"] + (noFastForward ? ["--no-ff"] : []) + [ref])
    }
    func rebase(onto ref: String) async throws { try await run("rebase", ref) }
    func cherryPick(_ shas: [String]) async throws { try await run(["cherry-pick"] + shas) }
    func revert(_ sha: String) async throws {
        try await run(["revert", "--no-edit"] + (try await isMergeCommit(sha) ? ["-m", "1"] : []) + [sha])
    }
    func reset(to ref: String, mode: ResetMode) async throws { try await run("reset", "--\(mode.rawValue)", ref) }

    func continueOperation(_ state: OperationState) async throws {
        guard let cmd = state.command else { return }
        try await run(cmd, "--continue")
    }
    func abortOperation(_ state: OperationState) async throws {
        guard let cmd = state.command else { return }
        try await run(cmd, "--abort")
    }

    private func isMergeCommit(_ sha: String) async throws -> Bool {
        try await run("rev-list", "--parents", "-n", "1", sha).split(separator: " ").count > 2
    }

    // MARK: Stash

    func stash(message: String? = nil, includeUntracked: Bool = true) async throws {
        try await run(["stash", "push"] + (includeUntracked ? ["--include-untracked"] : []) + (message.map { ["-m", $0] } ?? []))
    }
    func stashPop(_ stash: Stash) async throws { try await run("stash", "pop", stash.ref) }
    func stashApply(_ stash: Stash) async throws { try await run("stash", "apply", stash.ref) }
    func stashDrop(_ stash: Stash) async throws { try await run("stash", "drop", stash.ref) }

    // MARK: Remote

    func fetch(remote: String? = nil, onProgress: (@Sendable (String) -> Void)? = nil) async throws {
        try await run(["fetch", "--progress", "--prune"] + [remote ?? "--all"], onProgress: onProgress)
    }
    /// `rebase: false` merges (GitHub Desktop default); avoids git's "divergent branches" error when pull.rebase is unset.
    func pull(rebase: Bool = false, onProgress: (@Sendable (String) -> Void)? = nil) async throws {
        try await run(["pull", "--progress", rebase ? "--rebase" : "--no-rebase"], onProgress: onProgress)
    }
    /// Force push is only possible with an explicit lease: `forceWithLeaseExpecting` = the remote-tracking SHA the
    /// caller verified (e.g. via `git cherry HEAD @{u}` showing every upstream-only commit was rebased away).
    /// A bare `--force-with-lease` is never used: background auto-fetch refreshes origin/<branch>, which would make
    /// the lease always pass and silently overwrite commits a teammate pushed meanwhile.
    func push(remote: String = "origin", branch: String, setUpstream: Bool = false, forceWithLeaseExpecting expectedSHA: String? = nil,
              onProgress: (@Sendable (String) -> Void)? = nil) async throws {
        let force = expectedSHA.map { ["--force-with-lease=refs/heads/\(branch):\($0)"] } ?? []
        try await run(["push", "--progress"] + (setUpstream ? ["--set-upstream"] : []) + force + [remote, branch], onProgress: onProgress)
    }
    func pushTag(_ name: String, remote: String = "origin") async throws { try await run("push", remote, "refs/tags/\(name)") }

    // MARK: Worktrees

    func addWorktree(path: String, branch: String, createBranch: Bool = false, from start: String? = nil) async throws {
        try await run(["worktree", "add"] + (createBranch ? ["-b", branch, path] + (start.map { [$0] } ?? []) : [path, branch]))
    }
    func removeWorktree(path: String, force: Bool = false) async throws {
        try await run(["worktree", "remove"] + (force ? ["--force"] : []) + [path])
    }
}

nonisolated extension GitClient.OperationState {
    var command: String? {
        switch self {
        case .none: nil
        case .merge: "merge"
        case .rebase: "rebase"
        case .cherryPick: "cherry-pick"
        case .revert: "revert"
        }
    }
}

// MARK: - Parsers (pure; covered by Tests/CoreCheck.swift)

nonisolated extension GitClient {
    static let logFormat = "%H%x1f%h%x1f%P%x1f%an%x1f%ae%x1f%aI%x1f%s%x1f%D%x1e"

    static func parseLog(_ out: String) -> [Commit] {
        out.split(separator: "\u{1e}").compactMap { rec in
            let f = rec.trimmingCharacters(in: .newlines).split(separator: "\u{1f}", omittingEmptySubsequences: false).map(String.init)
            guard f.count >= 8 else { return nil }
            return Commit(sha: f[0], shortSHA: f[1], parents: f[2].split(separator: " ").map(String.init),
                          author: f[3], email: f[4], date: (try? Date(f[5], strategy: .iso8601)) ?? .distantPast,
                          subject: f[6], refs: f[7].isEmpty ? [] : f[7].components(separatedBy: ", "))
        }
    }

    static func parseStatus(_ out: String) -> StatusSummary {
        var s = StatusSummary()
        var tokens = out.split(separator: "\0", omittingEmptySubsequences: true).map(String.init)[...]
        while let t = tokens.popFirst() {
            if t.hasPrefix("# ") {
                let parts = t.split(separator: " ", maxSplits: 2).map(String.init)
                guard parts.count == 3 else { continue }
                switch parts[1] {
                case "branch.oid": s.headSHA = parts[2] == "(initial)" ? nil : parts[2]
                case "branch.head": s.branch = parts[2] == "(detached)" ? nil : parts[2]
                case "branch.upstream": s.upstream = parts[2]
                case "branch.ab":
                    let ab = parts[2].split(separator: " ")
                    s.ahead = ab.first.flatMap { Int($0.dropFirst()) } ?? 0
                    s.behind = ab.dropFirst().first.flatMap { Int($0.dropFirst()) } ?? 0
                default: break
                }
                continue
            }
            let kind = t.first
            func xy(_ str: String) -> (Character, Character) {
                let a = Array(str.split(separator: " ")[1]); return (a[0], a[1])
            }
            switch kind {
            case "1":
                let p = t.split(separator: " ", maxSplits: 8).map(String.init)
                guard p.count == 9 else { continue }
                let (x, y) = xy(t)
                s.files.append(FileChange(path: p[8], index: x, worktree: y))
            case "2":
                let p = t.split(separator: " ", maxSplits: 9).map(String.init)
                guard p.count == 10 else { continue }
                let (x, y) = xy(t)
                s.files.append(FileChange(path: p[9], oldPath: tokens.popFirst(), index: x, worktree: y))
            case "u":
                let p = t.split(separator: " ", maxSplits: 10).map(String.init)
                guard p.count == 11 else { continue }
                let (x, y) = xy(t)
                s.files.append(FileChange(path: p[10], index: x, worktree: y, isConflicted: true))
            case "?":
                s.files.append(FileChange(path: String(t.dropFirst(2)), index: ".", worktree: "?", isUntracked: true))
            default: break
            }
        }
        return s
    }

    static func parseNameStatus(_ out: String) -> [FileChange] {
        var tokens = out.split(separator: "\0", omittingEmptySubsequences: true).map(String.init)[...]
        var files: [FileChange] = []
        while let status = tokens.popFirst(), let letter = status.first {
            if letter == "R" || letter == "C" {
                guard let old = tokens.popFirst(), let new = tokens.popFirst() else { break }
                files.append(FileChange(path: new, oldPath: old, index: letter, worktree: "."))
            } else {
                guard let path = tokens.popFirst() else { break }
                files.append(FileChange(path: path, index: letter, worktree: "."))
            }
        }
        return files
    }

    static func parseBranches(_ out: String) -> [Branch] {
        out.split(separator: "\n").compactMap { line in
            let f = line.split(separator: "\u{1f}", omittingEmptySubsequences: false).map(String.init)
            guard f.count >= 7, !f[0].hasSuffix("/HEAD") else { return nil }
            let isRemote = f[0].hasPrefix("refs/remotes/")
            if isRemote && !f[1].contains("/") { return nil }   // bare "origin" symref
            var b = Branch(name: f[1], fullRef: f[0], sha: f[2], isRemote: isRemote, isCurrent: f[5] == "*",
                           upstream: f[3].isEmpty ? nil : f[3], date: try? Date(f[6], strategy: .iso8601))
            b.upstreamGone = f[4] == "gone"
            for part in f[4].split(separator: ",") {
                let kv = part.trimmingCharacters(in: .whitespaces).split(separator: " ")
                guard kv.count == 2, let n = Int(kv[1]) else { continue }
                if kv[0] == "ahead" { b.ahead = n } else if kv[0] == "behind" { b.behind = n }
            }
            return b
        }
    }

    static func parseStashes(_ out: String) -> [Stash] {
        out.split(separator: "\n").compactMap { line in
            let f = line.split(separator: "\u{1f}", omittingEmptySubsequences: false).map(String.init)
            guard f.count >= 3, let open = f[0].firstIndex(of: "{"), let close = f[0].firstIndex(of: "}"),
                  let i = Int(f[0][f[0].index(after: open)..<close]) else { return nil }
            return Stash(index: i, sha: f[1], message: f[2])
        }
    }

    static func parseWorktrees(_ out: String) -> [Worktree] {
        out.components(separatedBy: "\n\n").enumerated().compactMap { i, block in
            var w = Worktree(path: "", isMain: i == 0)
            for line in block.split(separator: "\n") {
                if line.hasPrefix("worktree ") { w.path = String(line.dropFirst(9)) }
                else if line.hasPrefix("HEAD ") { w.head = String(line.dropFirst(5)) }
                else if line.hasPrefix("branch ") { w.branch = String(line.dropFirst(7)).replacingOccurrences(of: "refs/heads/", with: "") }
                else if line == "bare" { w.isBare = true }
            }
            return w.path.isEmpty ? nil : w
        }
    }
}
