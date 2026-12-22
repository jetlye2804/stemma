import Foundation

nonisolated extension GitClient {
    /// One sequencer run (`git revert --no-edit a b c`), so a conflict on the first commit keeps the rest queued
    /// for `--continue`. No merge commits (they need `-m`); callers check.
    /// Commits of HEAD that a push would send: ahead of the upstream, or (no upstream) on no remote branch at all.
    func historyUnpushed() async -> Set<String> {
        var r = try? await runRaw(["rev-list", "@{upstream}..HEAD"])
        if r?.status != 0 { r = try? await runRaw(["rev-list", "HEAD", "--not", "--remotes"]) }
        guard let r, r.status == 0 else { return [] }
        return Set(r.out.split(separator: "\n").map(String.init))
    }

    func historyRevertMany(_ shas: [String]) async throws { try await run(["revert", "--no-edit"] + shas) }
}
