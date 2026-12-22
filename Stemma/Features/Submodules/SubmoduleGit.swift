import Foundation

nonisolated struct Submodule: Equatable, Sendable {
    enum State: Sendable { case current, uninitialized, modified, conflicted }
    let path: String
    let sha: String      // commit recorded in the parent repo (the checked-out one when `modified`)
    let state: State
}

/// A subtree Stemma knows about. git keeps no list of subtrees, so prefix / URL / branch / squash are remembered in the
/// repo's local config (`stemma-subtree.<prefix>.*`); subtrees made elsewhere are added to the list with "track existing".
nonisolated struct Subtree: Equatable, Sendable {
    let prefix: String
    var url: String
    var ref: String
    var squash: Bool
}

// Covered by Tests/SubmoduleCheck.
nonisolated extension GitClient {
    // MARK: Submodules

    /// Parses `git submodule status`: a state character (" " current, "-" not initialized, "+" other commit checked out,
    /// "U" merge conflict), the SHA, the path and, for initialized ones, " (describe)".
    static func parseSubmoduleStatus(_ out: String) -> [Submodule] {
        out.split(separator: "\n").compactMap { line in
            guard let flag = line.first, let space = line.dropFirst().firstIndex(of: " ") else { return nil }
            let sha = String(line[line.index(after: line.startIndex)..<space])
            var path = String(line[line.index(after: space)...])
            let state: Submodule.State = switch flag { case "-": .uninitialized; case "+": .modified; case "U": .conflicted; default: .current }
            if state != .uninitialized, path.hasSuffix(")"), let open = path.range(of: " (", options: .backwards) { path = String(path[..<open.lowerBound]) }
            return Submodule(path: path, sha: sha, state: state)
        }
    }

    func submodules() async -> [Submodule] {
        guard FileManager.default.fileExists(atPath: directory.appendingPathComponent(".gitmodules").path) else { return [] }   // the usual case: no git process
        return Self.parseSubmoduleStatus((try? await run("submodule", "status")) ?? "")
    }

    /// Initializes (if needed) and checks out the recorded commit of one submodule, or of all when `path` is nil.
    func submoduleUpdate(_ path: String? = nil, onProgress: (@Sendable (String) -> Void)? = nil) async throws {
        try await run(["submodule", "update", "--init", "--recursive", "--progress"] + (path.map { ["--", $0] } ?? []), onProgress: onProgress)
    }

    func submoduleAdd(url: String, path: String, onProgress: (@Sendable (String) -> Void)? = nil) async throws {
        try await run(["submodule", "add", "--progress", "--", url, path], onProgress: onProgress)
    }

    /// Removes a submodule completely: working folder, index entry, `.gitmodules` section and its clone under `.git/modules`
    /// (left behind, that clone blocks adding a submodule at the same path again). The removal is staged, not committed.
    func submoduleRemove(path: String) async throws {
        let entries = (try? await run("config", "-f", ".gitmodules", "--get-regexp", #"^submodule\..*\.path$"#)) ?? ""
        let name = entries.split(separator: "\n").compactMap { line -> String? in
            let parts = line.split(separator: " ", maxSplits: 1).map(String.init)
            guard parts.count == 2, parts[1] == path else { return nil }
            return String(parts[0].dropFirst("submodule.".count).dropLast(".path".count))
        }.first ?? path
        try await run("submodule", "deinit", "-f", "--", path)
        try await run("rm", "-f", "--", path)
        if let dir = try? await gitDir() { try? FileManager.default.removeItem(at: dir.appendingPathComponent("modules").appendingPathComponent(name)) }
    }

    // MARK: Subtrees

    private static let subtreeSection = "stemma-subtree"

    /// `git config -z --get-regexp` output: `key\nvalue\0` records.
    static func parseSubtrees(_ out: String) -> [Subtree] {
        var byPrefix: [String: Subtree] = [:], order: [String] = []
        for record in out.split(separator: "\0") {
            let kv = record.split(separator: "\n", maxSplits: 1, omittingEmptySubsequences: false).map(String.init)
            guard kv.count == 2, kv[0].hasPrefix(subtreeSection + "."), let dot = kv[0].lastIndex(of: ".") else { continue }
            let prefix = String(kv[0][kv[0].index(kv[0].startIndex, offsetBy: subtreeSection.count + 1)..<dot])
            if byPrefix[prefix] == nil { byPrefix[prefix] = Subtree(prefix: prefix, url: "", ref: "", squash: false); order.append(prefix) }
            switch kv[0][kv[0].index(after: dot)...] {
            case "url": byPrefix[prefix]?.url = kv[1]
            case "ref": byPrefix[prefix]?.ref = kv[1]
            case "squash": byPrefix[prefix]?.squash = kv[1] == "true"
            default: break
            }
        }
        return order.compactMap { byPrefix[$0] }.sorted { $0.prefix.localizedStandardCompare($1.prefix) == .orderedAscending }
    }

    func subtrees() async -> [Subtree] {
        guard let r = try? await runRaw(["config", "--local", "-z", "--get-regexp", "^\(Self.subtreeSection)\\."]), r.status == 0 else { return [] }
        return Self.parseSubtrees(r.out)
    }

    /// Remembers a subtree (no git history is touched).
    func subtreeTrack(_ s: Subtree) async throws {
        let key = "\(Self.subtreeSection).\(s.prefix)"
        try await run("config", "--local", "\(key).url", s.url)
        try await run("config", "--local", "\(key).ref", s.ref)
        try await run("config", "--local", "\(key).squash", s.squash ? "true" : "false")
    }

    /// Forgets a subtree; its files and history stay.
    func subtreeUntrack(prefix: String) async throws {
        try await run("config", "--local", "--remove-section", "\(Self.subtreeSection).\(prefix)")
    }

    private func subtree(_ command: String, _ s: Subtree, squash: Bool, onProgress: (@Sendable (String) -> Void)?) async throws {
        try await run(["subtree", command, "--prefix=\(s.prefix)"] + (squash && s.squash ? ["--squash"] : []) + [s.url, s.ref], onProgress: onProgress)
    }

    /// Imports `url`@`ref` into the folder `prefix` (must not exist yet; needs a clean working tree) and remembers it.
    func subtreeAdd(_ s: Subtree, onProgress: (@Sendable (String) -> Void)? = nil) async throws {
        try await subtree("add", s, squash: true, onProgress: onProgress)
        try await subtreeTrack(s)
    }

    /// Merges the latest `ref` of the subtree's repository into its folder. Can stop on merge conflicts.
    func subtreePull(_ s: Subtree, onProgress: (@Sendable (String) -> Void)? = nil) async throws {
        try await subtree("pull", s, squash: true, onProgress: onProgress)
    }

    /// Pushes the commits that touched the subtree's folder to `ref` of its repository.
    func subtreePush(_ s: Subtree, onProgress: (@Sendable (String) -> Void)? = nil) async throws {
        try await subtree("push", s, squash: false, onProgress: onProgress)
    }
}
