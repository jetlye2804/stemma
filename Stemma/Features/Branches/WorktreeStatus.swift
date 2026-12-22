import AppKit

extension Notification.Name {
    /// Posted (main) when `WorktreeStatusCache` has new numbers. `object` is nil.
    static let worktreeStatusDidChange = Notification.Name("Stemma.worktreeStatusDidChange")
}

/// Cheap, read-only facts about one worktree, relative to the default branch of the main repo.
nonisolated struct WorktreeInfo: Sendable, Equatable {
    var missing = false          // folder deleted (prunable)
    var changes = 0              // uncommitted files incl. untracked
    var ahead = 0, behind = 0    // vs the local default branch
    var merged = false           // tip is an ancestor of the default branch (`merge-base --is-ancestor`)
    var atDefaultTip = false     // nothing committed yet (a freshly created / just-started worktree)
    var lastCommit: Date?
}

nonisolated extension GitClient {
    /// Local default branch: `origin/HEAD` mapped to its local branch, else main, else master. Local on purpose:
    /// agent branches get merged into the local default branch and are often never pushed.
    func localDefaultBranch() async -> String? {
        func exists(_ b: String) async -> Bool { (try? await runRaw(["rev-parse", "--verify", "-q", "refs/heads/\(b)"]))?.status == 0 }
        if let h = (try? await run("symbolic-ref", "--short", "refs/remotes/origin/HEAD"))?.trimmingCharacters(in: .whitespacesAndNewlines),
           h.hasPrefix("origin/"), await exists(String(h.dropFirst(7))) { return String(h.dropFirst(7)) }
        for b in ["main", "master"] where await exists(b) { return b }
        return nil
    }

    /// Paths of locked worktrees (`git worktree list --porcelain` "locked" lines).
    func lockedWorktreePaths() async -> Set<String> {
        var out = Set<String>()
        guard let text = try? await run("worktree", "list", "--porcelain") else { return out }
        for block in text.components(separatedBy: "\n\n") where block.contains("\nlocked") {
            if let line = block.split(separator: "\n").first(where: { $0.hasPrefix("worktree ") }) { out.insert(String(line.dropFirst(9))) }
        }
        return out
    }

    /// Everything the sidebar shows for `w`. `self` is the main repo (refs are shared by all worktrees).
    func worktreeInfo(_ w: Worktree, defaultBranch: String?) async -> WorktreeInfo {
        var info = WorktreeInfo()
        guard FileManager.default.fileExists(atPath: w.path) else { info.missing = true; return info }
        info.changes = (try? await GitClient(URL(fileURLWithPath: w.path)).status().files.count) ?? 0   // status --porcelain=v2 --branch -z
        guard let head = w.head, let def = defaultBranch else { return info }
        if !w.isMain, w.branch != defaultBranch {
            if let out = try? await run("rev-list", "--left-right", "--count", "\(def)...\(head)") {
                let n = out.split(whereSeparator: { $0 == "\t" || $0 == " " || $0 == "\n" }).compactMap { Int($0) }
                if n.count == 2 { (info.behind, info.ahead) = (n[0], n[1]) }
            }
            info.merged = (try? await runRaw(["merge-base", "--is-ancestor", head, def]))?.status == 0
            info.atDefaultTip = (try? await run("rev-parse", def))?.trimmingCharacters(in: .whitespacesAndNewlines) == head
        }
        if let t = (try? await run("show", "-s", "--format=%ct", head))?.trimmingCharacters(in: .whitespacesAndNewlines), let secs = TimeInterval(t) {
            info.lastCommit = Date(timeIntervalSince1970: secs)
        }
        return info
    }
}

/// Shared, throttled cache of per-worktree status (sidebar rows) and per-repo uncommitted counts (repo switcher dots).
/// At most `limit` git processes run at once; a new `load` cancels the previous one (Core terminates its processes).
@MainActor final class WorktreeStatusCache {
    static let shared = WorktreeStatusCache()
    private let limit = 4
    private(set) var info: [String: WorktreeInfo] = [:]
    /// Local default branch seen by the latest load (menu titles: "Compare with main").
    private(set) var defaultBranch: String?
    /// Branch / HEAD per worktree folder (for tab-less rows: switcher, Welcome).
    private(set) var meta: [String: Worktree] = [:]
    private var dirty: [String: Int] = [:]
    private var dirtyTask: Task<Void, Never>?
    private var dirtyPending = Set<String>()
    private var tasks: [String: Task<Void, Never>] = [:]
    private var scheduled: [String: (worktrees: [Worktree], repo: Repo)] = [:]
    private var loadedAt: [String: Date] = [:]

    nonisolated static func key(_ path: String) -> String { URL(fileURLWithPath: path).resolvingSymlinksInPath().path }

    func info(for path: String) -> WorktreeInfo? { info[Self.key(path)] }
    func changes(for path: String) -> Int? { dirty[Self.key(path)] ?? info[Self.key(path)]?.changes }

    /// Reloads every worktree of `repo` (fire and forget; observers get `.worktreeStatusDidChange`). Calls for the same
    /// worktree set are coalesced: at most one load per 3 seconds (many tabs share one main repo and all refresh on app activation).
    func load(_ worktrees: [Worktree], repo: Repo) {
        let key = Self.key(worktrees.first { $0.isMain }?.path ?? repo.path)
        for w in worktrees { meta[Self.key(w.path)] = w }
        let running = scheduled[key] != nil
        scheduled[key] = (worktrees, repo)
        guard !running else { return }
        let wait = max(0, 3 - Date().timeIntervalSince(loadedAt[key] ?? .distantPast))
        tasks[key]?.cancel()
        tasks[key] = Task {
            if wait > 0 { try? await Task.sleep(for: .seconds(wait)) }
            guard !Task.isCancelled, let job = scheduled.removeValue(forKey: key) else { return }
            loadedAt[key] = Date()
            let git = job.repo.git
            let def = await git.localDefaultBranch()
            var result: [String: WorktreeInfo] = [:]
            await withTaskGroup(of: (String, WorktreeInfo).self) { group in
                var iterator = job.worktrees.makeIterator()
                func next() { if let w = iterator.next() { group.addTask { (Self.key(w.path), await git.worktreeInfo(w, defaultBranch: def)) } } }
                for _ in 0..<limit { next() }
                for await (k, i) in group { result[k] = i; next() }
            }
            guard !Task.isCancelled else { return }
            defaultBranch = def
            for (k, v) in result { info[k] = v; dirty[k] = nil }
            NotificationCenter.default.post(name: .worktreeStatusDidChange, object: nil)
        }
    }

    /// Fills `meta` for the main repos shown in the switcher / Welcome (one `git worktree list` each).
    func loadMeta(mains: [Repo]) {
        Task {
            for r in mains where FileManager.default.fileExists(atPath: r.path) {
                guard let list = try? await r.git.worktrees() else { continue }
                for w in list { meta[Self.key(w.path)] = w }
            }
            NotificationCenter.default.post(name: .worktreeStatusDidChange, object: nil)
        }
    }

    /// Lazily loads uncommitted counts for the repos visible in the switcher (skips cached ones unless `force`).
    func loadChanges(paths: [String], force: Bool = false) {
        let todo = paths.filter { force || changes(for: $0) == nil }.filter { dirtyPending.insert(Self.key($0)).inserted }
        guard !todo.isEmpty else { return }
        dirtyTask = Task {
            await withTaskGroup(of: (String, Int?).self) { group in
                var iterator = todo.makeIterator()
                func next() {
                    if let p = iterator.next() {
                        group.addTask { (Self.key(p), FileManager.default.fileExists(atPath: p) ? (try? await GitClient(URL(fileURLWithPath: p)).status().files.count) : nil) }
                    }
                }
                for _ in 0..<limit { next() }
                for await (k, n) in group {
                    dirtyPending.remove(k)
                    if let n { dirty[k] = n }
                    next()
                }
            }
            NotificationCenter.default.post(name: .worktreeStatusDidChange, object: nil)
        }
    }

    func forget(path: String) { info[Self.key(path)] = nil; dirty[Self.key(path)] = nil; meta[Self.key(path)] = nil }
}

/// "3 days ago" style text for tooltips.
enum WorktreeText {
    static func relative(_ d: Date) -> String { HistoryFormat.ago(d) }

    static func shortSHA(_ w: Worktree) -> String { String((w.head ?? "").prefix(7)) }

    /// Branch name, or "detached @ <sha>".
    static func title(_ w: Worktree) -> String {
        w.branch ?? String(localized: "detached @ \(shortSHA(w))", comment: "Worktree row title when HEAD is detached; the argument is a short commit hash")
    }
}
