import Foundation

struct GitError: LocalizedError, Sendable {
    let args: [String]
    let status: Int32
    let message: String
    /// git found no repository in the folder (it moved, or its `.git` is gone or damaged).
    var isNotARepository: Bool { message.contains("not a git repository") }
    var errorDescription: String? {
        if isNotARepository { return String(localized: "This folder is not a Git repository any more", comment: "Error title; the repository's .git data is missing") }
        if let f = Self.friendly(for: message) { return f.title }
        return message.isEmpty ? String(localized: "git \(args.first ?? "") failed (\(status))", comment: "Error text; git subcommand and exit status") : message
    }
    /// Second line of the error alert: the cause and the next step. Git's own words are in `gitOutput`.
    var recoverySuggestion: String? {
        if isNotARepository { return String(localized: "Stemma cannot find the repository data (the “.git” folder). The folder may have moved, or the data may have been deleted. Check the folder in Finder. Then remove the repository from the list and add it again.", comment: "Error detail") }
        return Self.friendly(for: message)?.advice
    }
    /// Git's original message when the alert shows friendly text instead (nil when the alert already shows it).
    var gitOutput: String? { recoverySuggestion == nil || message.isEmpty ? nil : message }

    /// Plain words for git's usual failures: what happened, and the next step. nil = no match, show git's own text.
    /// The first row with a matching text wins, so specific rows come before general ones.
    /// Code that tests git's wording must read `message`: `localizedDescription` is the friendly text.
    static func friendly(for message: String) -> (title: String, advice: String)? {
        let m = message.lowercased()
        let retryAfterChanges = String(localized: "Commit or stash your changes, then try again.", comment: "Git error advice")
        let rows: [(needles: [String], title: String, advice: String)] = [
            (["index.lock", "another git process"],
             String(localized: "Another Git process is using this repository.", comment: "Git error"),
             String(localized: "Wait for the other process to finish, then try again. If no other Git program is open, delete the file “.git/index.lock” in the repository folder.", comment: "Git error advice")),
            (["dubious ownership"],
             String(localized: "Git does not trust this folder, because a different user owns it.", comment: "Git error"),
             String(localized: "If you trust the folder, run the command from Git's message below in Terminal.", comment: "Git error advice")),
            (["please tell me who you are", "empty ident name", "unable to auto-detect email"],
             String(localized: "Git does not know your name and email address.", comment: "Git error"),
             String(localized: "Set your name and email in Settings, then commit again.", comment: "Git error advice")),
            (["would be overwritten", "commit your changes or stash them", "you have unstaged changes", "index contains uncommitted changes"],
             String(localized: "Your uncommitted changes prevent this operation.", comment: "Git error"), retryAfterChanges),
            (["unmerged files", "unmerged paths", "not concluded your merge", "is already in progress", "rebase in progress"],
             String(localized: "A merge, rebase, cherry-pick or revert is not finished.", comment: "Git error"),
             String(localized: "Resolve the conflicts in the Changes tab. Then continue or abort the operation.", comment: "Git error advice")),
            (["unrelated histories"],
             String(localized: "The two branches have no common history, so Git does not merge them.", comment: "Git error"),
             String(localized: "Make sure that you chose the correct branch and the correct remote.", comment: "Git error advice")),
            (["stale info"],
             String(localized: "The remote branch changed after your last fetch, so the force push stopped.", comment: "Git error"),
             String(localized: "Fetch, examine the new commits, then try again.", comment: "Git error advice")),
            (["gh001", "large files detected", "file size limit"],
             String(localized: "The push contains a file that is too large for the remote.", comment: "Git error"),
             String(localized: "Remove the file from your commits, or track it with Git LFS. Then push again.", comment: "Git error advice")),
            (["protected branch", "rule violations", "[remote rejected]", "pre-receive hook declined"],
             String(localized: "The rules of the remote repository rejected this push.", comment: "Git error"),
             String(localized: "Git's message below gives the rule. For a protected branch, push to a different branch and open a pull request.", comment: "Git error advice")),
            (["non-fast-forward", "fetch first", "tip of your current branch is behind"],
             String(localized: "The remote has commits that you do not have.", comment: "Git error"),
             String(localized: "Pull, then push again.", comment: "Git error advice")),
            (["no upstream branch", "no tracking information"],
             String(localized: "This branch has no connection to a branch on the remote.", comment: "Git error"),
             String(localized: "Push the branch first. The push publishes the branch and makes the connection.", comment: "Git error advice")),
            (["no configured push destination", "no such remote", "no remote repository specified"],
             String(localized: "This repository has no remote.", comment: "Git error"),
             String(localized: "Publish the repository, or add a remote, then try again.", comment: "Git error advice")),
            (["permission denied (publickey", "host key verification failed"],
             String(localized: "The SSH connection to the remote failed.", comment: "Git error"),
             String(localized: "Make sure that your SSH key is loaded and that your account on the host has the key. To test the connection, run “ssh -T git@github.com” in Terminal.", comment: "Git error advice")),
            (["authentication failed", "could not read username", "could not read password", "terminal prompts disabled", "invalid username or",
              "returned error: 401", "returned error: 403"],
             String(localized: "The remote refused access for your account.", comment: "Git error"),
             String(localized: "Sign in to GitHub in Settings, and make sure that your account has access to this repository. For other hosts, examine the saved password or token.", comment: "Git error advice")),
            (["could not resolve host", "failed to connect", "couldn't connect to server", "timed out", "network is unreachable", "connection refused",
              "no route to host", "connection reset", "rpc failed", "early eof"],
             String(localized: "Git cannot connect to the remote.", comment: "Git error"),
             String(localized: "Examine your internet connection or VPN, then try again.", comment: "Git error advice")),
            (["repository not found", "does not appear to be a git repository", "returned error: 404", "could not read from remote repository"],
             String(localized: "Git cannot find the remote repository, or your account has no access to it.", comment: "Git error"),
             String(localized: "Examine the remote address. If the repository is private, make sure that your account has access.", comment: "Git error advice")),
            (["couldn't find remote ref", "no such ref was fetched"],
             String(localized: "This branch is not on the remote any more.", comment: "Git error"),
             String(localized: "Fetch to update the branch list. To create the branch on the remote again, push it.", comment: "Git error advice")),
            (["cannot lock ref", "unable to update local ref"],
             String(localized: "Git cannot update a branch reference. Usually an old remote branch has a conflicting name.", comment: "Git error"),
             String(localized: "Run “git remote prune origin” in Terminal, then fetch again.", comment: "Git error advice")),
            (["a branch named", "fatal: tag '"],   // not a bare "already exists": the clone sheet tests git's text for that
             String(localized: "That name is already in use.", comment: "Git error; branch or tag name"),
             String(localized: "Choose a different name.", comment: "Git error advice")),
            (["is not a valid branch name", "is not a valid tag name"],
             String(localized: "Git does not permit that name.", comment: "Git error; branch or tag name"),
             String(localized: "Do not use spaces or the characters ~ ^ : ? * [ \\ in the name, and do not start the name with “-”.", comment: "Git error advice")),
            (["checked out at", "used by worktree"],
             String(localized: "A worktree has this branch checked out.", comment: "Git error"),
             String(localized: "Switch that worktree to a different branch, or choose a different branch here.", comment: "Git error advice")),
            (["you are not currently on a branch"],
             String(localized: "No branch is checked out (detached HEAD).", comment: "Git error"),
             String(localized: "Switch to a branch, or create a branch here, then try again.", comment: "Git error advice")),
            (["unknown revision", "bad revision", "not a valid object name", "did not match any", "invalid reference", "not something we can merge"],
             String(localized: "Git cannot find that branch, commit or file.", comment: "Git error"),
             String(localized: "It may have been deleted or renamed. Fetch, then try again.", comment: "Git error advice")),
            (["lfs: command not found", "'lfs' is not a git command"],
             String(localized: "This repository uses Git LFS, but Git LFS is not installed.", comment: "Git error"),
             String(localized: "Install Git LFS with “brew install git-lfs”, then try again.", comment: "Git error advice")),
            (["no space left on device"],
             String(localized: "The disk is full.", comment: "Git error"),
             String(localized: "Make some disk space available, then try again.", comment: "Git error advice")),
            (["permission denied"],
             String(localized: "macOS does not let Git read or write a file in this repository.", comment: "Git error"),
             String(localized: "Examine the permissions of the repository folder in Finder.", comment: "Git error advice")),
        ]
        return rows.first { $0.needles.contains(where: m.contains) }.map { ($0.title, $0.advice) }
    }
}

/// Thin wrapper over the `git` CLI for one working directory.
/// Feature modules add typed operations in their own `extension GitClient` files.
nonisolated struct GitClient: Sendable {
    let directory: URL

    init(_ directory: URL) { self.directory = directory }

    static let executable = Shell.which("git") ?? "/usr/bin/git"

    /// Runs git and returns stdout. Throws `GitError` (stderr as message) on non-zero exit.
    @discardableResult
    func run(_ args: [String], stdin: Data? = nil, env: [String: String] = [:],
             onProgress: (@Sendable (String) -> Void)? = nil) async throws -> String {
        let r = try await runRaw(args, stdin: stdin, env: env, onProgress: onProgress)
        guard r.status == 0 else {
            throw GitError(args: args, status: r.status, message: r.err.trimmingCharacters(in: .whitespacesAndNewlines))
        }
        return r.out
    }

    @discardableResult
    func run(_ args: String...) async throws -> String { try await run(args) }

    /// Raw result; use when non-zero exit is meaningful (e.g. merge conflicts, `diff --quiet`).
    func runRaw(_ args: [String], stdin: Data? = nil, env: [String: String] = [:],
                onProgress: (@Sendable (String) -> Void)? = nil) async throws -> Shell.Result {
        if Self.mutates(args) { StatusCoalescer.shared.invalidate(directory.path) }
        defer { if Self.mutates(args) { StatusCoalescer.shared.invalidate(directory.path) } }
        let env = try await env.merging(githubAccountEnvironment(args)) { $1 }
        return try await Shell.run(Self.executable, ["-c", "core.quotepath=false", "-c", "color.ui=false"] + args,
                            cwd: directory, env: env, stdin: stdin, onStderrLine: onProgress)
    }

    /// Network commands on an HTTPS GitHub remote run as the account chosen for this repo (see `GH.account(forSlug:)`).
    /// Costs nothing unless some repo has a chosen account. SSH remotes authenticate by key, so they are left alone.
    private func githubAccountEnvironment(_ args: [String]) async throws -> [String: String] {
        guard let cmd = args.first(where: { !$0.hasPrefix("-") }), ["fetch", "pull", "push"].contains(cmd), !GH.repoAccounts.isEmpty,
              let remote = try? await Shell.run(Self.executable, ["remote", "get-url", "origin"], cwd: directory).out,
              remote.hasPrefix("https://"),
              let slug = Self.githubSlug(fromRemote: remote.trimmingCharacters(in: .whitespacesAndNewlines)) else { return [:] }
        return try await GH.environment(account: GH.account(forSlug: slug))
    }

    /// Anything that is not a plain read may change `status`; used to end status sharing (see `StatusCoalescer`).
    private static let readOnly: Set<String> = ["status", "log", "diff", "show", "rev-parse", "for-each-ref", "ls-tree", "cat-file",
                                                "symbolic-ref", "ls-files", "show-ref", "rev-list", "merge-base", "check-ignore", "blame"]
    private static let listing: Set<String> = ["list", "--list", "--show-current", "-v", "get-url"]
    static func mutates(_ args: [String]) -> Bool {
        guard let cmd = args.first(where: { !$0.hasPrefix("-") }) else { return true }
        if readOnly.contains(cmd) { return false }
        return !(["branch", "stash", "tag", "remote", "worktree"].contains(cmd) && args.contains(where: listing.contains))
    }

    /// Runs git outside any repo (clone, global config).
    static func global(_ args: [String], cwd: URL? = nil, onProgress: (@Sendable (String) -> Void)? = nil) async throws -> String {
        let r = try await Shell.run(executable, args, cwd: cwd, onStderrLine: onProgress)
        guard r.status == 0 else { throw GitError(args: args, status: r.status, message: r.err.trimmingCharacters(in: .whitespacesAndNewlines)) }
        return r.out
    }

    // MARK: - Shared basics used across modules

    func currentBranch() async -> String? {
        let b = try? await run("branch", "--show-current")
        let name = b?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return name.isEmpty ? nil : name   // nil = detached HEAD or not a repo
    }

    func remoteURL(_ remote: String = "origin") async -> String? {
        (try? await run("remote", "get-url", remote))?.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    func gitDir() async throws -> URL {
        let p = try await run("rev-parse", "--absolute-git-dir").trimmingCharacters(in: .whitespacesAndNewlines)
        return URL(fileURLWithPath: p)
    }

    /// In-progress operation, used to show conflict/continue/abort UI.
    func operationState() async -> OperationState {
        guard let dir = try? await gitDir() else { return .none }
        let fm = FileManager.default
        func has(_ p: String) -> Bool { fm.fileExists(atPath: dir.appendingPathComponent(p).path) }
        if has("rebase-merge") || has("rebase-apply") { return .rebase }
        if has("MERGE_HEAD") { return .merge }
        if has("CHERRY_PICK_HEAD") { return .cherryPick }
        if has("REVERT_HEAD") { return .revert }
        return .none
    }

    enum OperationState: Sendable { case none, merge, rebase, cherryPick, revert }
}

nonisolated extension GitClient {
    /// Parses "owner/name" from a GitHub remote URL (https or ssh). Nil for non-GitHub remotes.
    static func githubSlug(fromRemote url: String) -> String? {
        let patterns = ["github.com:", "github.com/"]
        guard let range = patterns.lazy.compactMap({ url.range(of: $0) }).first else { return nil }
        var slug = String(url[range.upperBound...])
        if slug.hasSuffix(".git") { slug.removeLast(4) }
        if slug.hasSuffix("/") { slug.removeLast() }
        return slug.split(separator: "/").count == 2 ? slug : nil
    }
}

/// Shares in-flight `git status` runs per repo. A caller joins a running one only if no mutation / notify
/// happened since it started (epoch unchanged), so a status requested after a change is never stale.
nonisolated final class StatusCoalescer: @unchecked Sendable {
    static let shared = StatusCoalescer()
    private let lock = NSLock()
    private var epochs: [String: Int] = [:]
    private var inflight: [String: (epoch: Int, task: Task<any Sendable, Error>)] = [:]

    func invalidate(_ path: String) { lock.withLock { epochs[path, default: 0] += 1 } }

    /// `work` must always return the same type `T` for a given `path` (only `status()` uses this).
    func share<T: Sendable>(_ path: String, _ work: @escaping @Sendable () async throws -> T) async throws -> T {
        let task: Task<any Sendable, Error> = lock.withLock {
            let epoch = epochs[path, default: 0]
            if let running = inflight[path], running.epoch == epoch { return running.task }
            let t = Task<any Sendable, Error> { [self] in
                defer { lock.withLock { if inflight[path]?.epoch == epoch { inflight[path] = nil } } }
                return try await work()
            }
            inflight[path] = (epoch, t)
            return t
        }
        return try await task.value as! T
    }
}
