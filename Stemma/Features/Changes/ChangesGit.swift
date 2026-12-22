import Foundation

/// Module-private git helpers for the Changes tab.
nonisolated extension GitClient {
    private static let literal = ["GIT_LITERAL_PATHSPECS": "1"]

    /// Working tree vs HEAD (or the index when there is no commit yet) for one file, following renames.
    func changesDiff(paths: [String], hasHead: Bool) async throws -> String {
        try await run(["diff", hasHead ? "HEAD" : "--cached", "-M", "--"] + paths, env: Self.literal)
    }

    func changesStashShow(_ stash: Stash) async throws -> String {
        try await run("stash", "show", "-p", "--include-untracked", stash.ref)
    }

    func changesLastMessage() async throws -> String {
        try await run("log", "-1", "--format=%B").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    func changesHeadSHA() async -> String? {
        let r = try? await runRaw(["rev-parse", "--verify", "-q", "HEAD"])
        let s = r?.out.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return s.isEmpty ? nil : s
    }

    /// True when HEAD is already contained in some remote-tracking branch.
    func changesHeadIsPushed() async -> Bool {
        let r = try? await runRaw(["branch", "-r", "--contains", "HEAD"])
        return !(r?.out.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true)
    }

    /// `git rm --cached`: stop tracking, keep the file on disk.
    func changesUntrack(_ paths: [String]) async throws {
        guard !paths.isEmpty else { return }
        try await run(["rm", "--cached", "-q", "--ignore-unmatch", "--pathspec-from-file=-", "--pathspec-file-nul"],
                      stdin: Data(paths.joined(separator: "\0").utf8), env: Self.literal)
    }
}
