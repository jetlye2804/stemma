import Foundation

/// A repo from `gh api user/repos`, shared by the Clone sheet and the repo switcher's "On GitHub" section.
struct AddRepoGHRepo: Decodable, Sendable {
    struct Owner: Decodable, Sendable { let login: String }
    let fullName: String
    let name: String
    let owner: Owner
    let isPrivate: Bool
    let description: String?
    let cloneUrl: String
    let updatedAt: Date?
    enum CodingKeys: String, CodingKey { case fullName, name, owner, isPrivate = "private", description, cloneUrl, updatedAt }

    @MainActor private static var cache: (date: Date, repos: [AddRepoGHRepo])?

    /// Loads (via gh) the user's repos, newest activity first. Cached in memory for 5 minutes unless `force`
    /// (the Clone sheet always refreshes; the switcher reuses what it has).
    @MainActor static func loadAll(force: Bool = false) async throws -> [AddRepoGHRepo] {
        if !force, let c = cache, Date().timeIntervalSince(c.date) < 300 { return c.repos }
        let out = try await GH.run(["api", "user/repos?per_page=100&affiliation=owner,collaborator,organization_member&sort=updated", "--paginate", "--slurp"])
        let dec = JSONDecoder()
        dec.keyDecodingStrategy = .convertFromSnakeCase
        dec.dateDecodingStrategy = .iso8601
        let repos = try dec.decode([[AddRepoGHRepo]].self, from: Data(out.utf8)).flatMap { $0 }
        cache = (Date(), repos)
        return repos
    }
}
