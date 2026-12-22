import Foundation

extension Notification.Name {
    /// Posted on main when the gh account state changes (sign in / out, or detected on refresh). object = nil.
    static let githubAccountDidChange = Notification.Name("Stemma.githubAccountDidChange")
}

/// Typed GitHub access through the `gh` CLI (no tokens in this app). `slug` is "owner/repo" (`Repo.githubSlug`).
/// Functions throw `GHError` (gh stderr) or `DecodingError`.
/// Lists fetch light fields only (the heavy `comments`/`statusCheckRollup` made `gh pr list --limit 100` time out with
/// HTTP 504 on big repos); use the detail calls for those.
nonisolated enum GitHubAPI {
    enum State: String, Sendable { case open, closed, all }
    enum PRState: String, Sendable { case open, closed, merged, all }

    static let issueListFields = "number,title,state,author,labels,assignees,createdAt,updatedAt,url"
    static let prListFields = "number,title,state,isDraft,author,headRefName,baseRefName,createdAt,updatedAt,url,reviewDecision,labels"
    static let defaultLimit = 30

    static func currentUser() async throws -> GitHubUser {
        try decode(try await GH.run(["api", "user"]))
    }

    static func repoInfo(_ slug: String) async throws -> GitHubRepoInfo {
        try decode(try await GH.run(["repo", "view", slug, "--json", "nameWithOwner,isPrivate,description,defaultBranchRef"]))
    }

    static func issues(_ slug: String, state: State = .open, limit: Int = defaultLimit) async throws -> [GitHubIssue] {
        try decode(try await GH.run(["issue", "list", "-R", slug, "--state", state.rawValue, "--limit", "\(limit)", "--json", issueListFields]))
    }

    /// Issue with `body` and `comments`.
    static func issue(_ slug: String, number: Int) async throws -> GitHubIssue {
        try decode(try await GH.run(["issue", "view", "\(number)", "-R", slug, "--json", issueListFields + ",body,comments"]))
    }

    static func pullRequests(_ slug: String, state: PRState = .open, limit: Int = defaultLimit) async throws -> [GitHubPullRequest] {
        try decode(try await GH.run(["pr", "list", "-R", slug, "--state", state.rawValue, "--limit", "\(limit)", "--json", prListFields]))
    }

    /// PR with `body`, `comments`, `reviews`, `files`, `commits`, `statusCheckRollup` (+ `checks`), `additions/deletions`,
    /// `mergeable`, `mergeStateStatus`.
    static func pullRequest(_ slug: String, number: Int) async throws -> GitHubPullRequest {
        try decode(try await GH.run(["pr", "view", "\(number)", "-R", slug, "--json",
                                     prListFields + ",statusCheckRollup,comments,body,reviews,files,commits,additions,deletions,mergeable,mergeStateStatus"]))
    }

    /// Raw unified diff of the whole PR.
    static func pullRequestDiff(_ slug: String, number: Int) async throws -> String {
        try await GH.run(["pr", "diff", "\(number)", "-R", slug])
    }

    /// `head` may be "branch" or "owner:branch" (forks). Returns the new PR's URL and number.
    static func createPullRequest(_ slug: String, base: String, head: String, title: String, body: String,
                                  draft: Bool = false) async throws -> GitHubCreatedPR {
        let out = try await GH.run(createPullRequestArguments(slug, base: base, head: head, title: title, body: body, draft: draft))
        return try parseCreatedPR(out)
    }

    static func createPullRequestArguments(_ slug: String, base: String, head: String, title: String, body: String,
                                           draft: Bool) -> [String] {
        ["pr", "create", "-R", slug, "--base", base, "--head", head, "--title", title, "--body", body] + (draft ? ["--draft"] : [])
    }

    /// gh prints the PR URL as the last stdout line.
    static func parseCreatedPR(_ out: String) throws -> GitHubCreatedPR {
        guard let line = out.split(separator: "\n").last,
              let url = URL(string: line.trimmingCharacters(in: .whitespaces)),
              let number = Int(url.lastPathComponent) else { throw GHError(message: String(localized: "Unexpected gh output: \(out)", comment: "Error when the GitHub CLI prints something unexpected; its output")) }
        return GitHubCreatedPR(url: url, number: number)
    }

    static func decode<T: Decodable>(_ json: String) throws -> T {
        let dec = JSONDecoder()
        dec.dateDecodingStrategy = .custom { d in
            let s = try d.singleValueContainer().decode(String.self)
            let plain = Date.ISO8601FormatStyle()
            if let date = try? plain.parse(s) { return date }
            if let date = try? Date.ISO8601FormatStyle(includingFractionalSeconds: true).parse(s) { return date }
            throw DecodingError.dataCorrupted(.init(codingPath: d.codingPath, debugDescription: "Bad date \(s)"))
        }
        return try dec.decode(T.self, from: Data(json.utf8))
    }
}
