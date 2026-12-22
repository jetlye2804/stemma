import Foundation

extension ProjectType {
    /// Detection rules version. Raise it when `classify` learns new types: every repo is then detected again once.
    private static let rules = 2

    /// Re-detects `.unknown` project types (all types once after a rules change) and fetches GitHub visibility for repos missing it.
    /// Silent when gh is missing / not signed in. Call at launch.
    static func backfill() async {
        let stale = UserDefaults.standard.integer(forKey: "projectTypeRules") < rules
        UserDefaults.standard.set(rules, forKey: "projectTypeRules")
        let todo = RepoStore.shared.repos.filter { stale || $0.projectType == .unknown || ($0.githubSlug != nil && $0.isPrivate == nil) }
        guard !todo.isEmpty else { return }
        let needsGH = todo.contains { $0.githubSlug != nil && $0.isPrivate == nil }
        let ghOK = needsGH ? await GH.isLoggedIn() : false
        for repo in todo {
            var type = repo.projectType
            var priv = repo.isPrivate
            if stale || type == .unknown, FileManager.default.fileExists(atPath: repo.path) {
                let detected = await detect(repo.git)
                if detected != .unknown { type = detected }   // a failed detection never erases a known type
            }
            if ghOK, priv == nil, let slug = repo.githubSlug,
               let out = try? await GH.run(["repo", "view", slug, "--json", "isPrivate", "--jq", ".isPrivate"]) {
                let v = out.trimmingCharacters(in: .whitespacesAndNewlines)
                if v == "true" || v == "false" { priv = v == "true" }
            }
            guard type != repo.projectType || priv != repo.isPrivate,
                  var current = RepoStore.shared.repos.first(where: { $0.id == repo.id }) else { continue }
            current.projectType = type   // re-read after awaiting so concurrent edits survive
            current.isPrivate = priv
            RepoStore.shared.update(current)
        }
    }
}
