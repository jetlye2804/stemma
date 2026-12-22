import Foundation

// Decodable models for `gh ... --json` output (see GitHubAPI). Dates are ISO-8601 (with or without fractions).
// URLs are stored as raw strings and exposed as `URL?` because gh can emit "" for some of them.
// Fields marked "detail only" are nil in list results (lists fetch light fields; see GitHubAPI).

nonisolated struct GitHubUser: Decodable, Sendable, Equatable {
    let login: String
    let name: String?
    let avatarURL: URL?
    var email: String? = nil            // public email only; nil when the profile hides it
    enum CodingKeys: String, CodingKey { case login, name, email, avatarURL = "avatar_url" }   // from `gh api user` (snake_case)
}

/// Author as embedded in issue/PR JSON (`gh --json`); `name` is often empty.
nonisolated struct GitHubAuthor: Decodable, Sendable, Hashable {
    let login: String
    let name: String?
    var avatarURL: URL? = nil           // only set for REST-sourced authors (`avatar_url`)
}

nonisolated struct GitHubLabel: Decodable, Sendable, Hashable {
    let name: String
    let color: String          // hex without '#', e.g. "d73a4a"
    let description: String?
}

nonisolated struct GitHubComment: Decodable, Sendable, Identifiable {
    let id: String
    let author: GitHubAuthor?
    let body: String
    let createdAt: Date
    private let rawURL: String?
    var url: URL? { rawURL.flatMap { URL(string: $0) } }
    enum CodingKeys: String, CodingKey { case id, author, body, createdAt, rawURL = "url" }
}

nonisolated struct GitHubRepoInfo: Decodable, Sendable {
    let nameWithOwner: String
    let isPrivate: Bool
    let description: String?
    let defaultBranchRef: Ref?
    struct Ref: Decodable, Sendable { let name: String }
    var defaultBranch: String? { defaultBranchRef?.name }
}

nonisolated struct GitHubIssue: Decodable, Sendable, Identifiable {
    let number: Int
    let title: String
    let state: String                   // OPEN | CLOSED
    let author: GitHubAuthor?
    let labels: [GitHubLabel]
    let assignees: [GitHubAuthor]
    let createdAt: Date
    let updatedAt: Date
    private let rawURL: String?
    let body: String?                   // detail only
    let comments: [GitHubComment]?      // detail only
    var id: Int { number }
    var url: URL? { rawURL.flatMap { URL(string: $0) } }
    var isOpen: Bool { state == "OPEN" }
    var commentTotal: Int? = nil        // REST responses carry only a count
    var commentCount: Int? { comments?.count ?? commentTotal }
    enum CodingKeys: String, CodingKey { case number, title, state, author, labels, assignees, createdAt, updatedAt, rawURL = "url", body, comments }

    init(number: Int, title: String, state: String, author: GitHubAuthor?, labels: [GitHubLabel], assignees: [GitHubAuthor],
         createdAt: Date, updatedAt: Date, url: URL?, body: String?, commentTotal: Int?) {
        self.number = number; self.title = title; self.state = state; self.author = author; self.labels = labels
        self.assignees = assignees; self.createdAt = createdAt; self.updatedAt = updatedAt; self.rawURL = url?.absoluteString
        self.body = body; self.comments = nil; self.commentTotal = commentTotal
    }
}

nonisolated struct GitHubReview: Decodable, Sendable {
    let author: GitHubAuthor?
    let state: String                   // APPROVED | CHANGES_REQUESTED | COMMENTED | DISMISSED | PENDING
    let body: String
    let submittedAt: Date?
}

nonisolated struct GitHubChangedFile: Decodable, Sendable {
    let path: String
    let additions: Int
    let deletions: Int
}

nonisolated struct GitHubPRCommit: Decodable, Sendable, Identifiable {
    let oid: String
    let messageHeadline: String
    let messageBody: String
    let authoredDate: Date
    let authors: [GitHubAuthor]
    var id: String { oid }
}

/// One entry of statusCheckRollup: a CheckRun (status/conclusion) or a StatusContext (state).
nonisolated struct GitHubCheck: Decodable, Sendable {
    let name: String?
    let context: String?
    let status: String?
    let conclusion: String?
    let state: String?
    private let rawURL: String?
    var detailsUrl: URL? { rawURL.flatMap { URL(string: $0) } }
    var title: String { name ?? context ?? String(localized: "check", comment: "Fallback name for a CI check without a name") }
    enum CodingKeys: String, CodingKey { case name, context, status, conclusion, state, rawURL = "detailsUrl" }
}

nonisolated struct GitHubChecksSummary: Sendable, Equatable {
    var passed = 0, failed = 0, pending = 0
    var total: Int { passed + failed + pending }
    enum Overall: Sendable { case success, failure, pending }
    /// nil when there are no checks.
    var overall: Overall? { total == 0 ? nil : failed > 0 ? .failure : pending > 0 ? .pending : .success }
}

nonisolated struct GitHubPullRequest: Decodable, Sendable, Identifiable {
    let number: Int
    let title: String
    let state: String                   // OPEN | CLOSED | MERGED
    let isDraft: Bool
    let author: GitHubAuthor?
    let headRefName: String
    let baseRefName: String
    let createdAt: Date
    let updatedAt: Date
    private let rawURL: String?
    let reviewDecision: String?         // APPROVED | CHANGES_REQUESTED | REVIEW_REQUIRED | "" / nil
    let labels: [GitHubLabel]
    // Detail only (nil in lists):
    let statusCheckRollup: [GitHubCheck]?
    let comments: [GitHubComment]?
    let body: String?
    let reviews: [GitHubReview]?
    let files: [GitHubChangedFile]?
    let commits: [GitHubPRCommit]?
    let additions: Int?
    let deletions: Int?
    let mergeable: String?              // MERGEABLE | CONFLICTING | UNKNOWN
    let mergeStateStatus: String?       // CLEAN | BLOCKED | BEHIND | DIRTY | UNSTABLE | ...
    var id: Int { number }
    var url: URL? { rawURL.flatMap { URL(string: $0) } }
    var isMerged: Bool { state == "MERGED" }
    var commentCount: Int? { comments?.count }
    enum CodingKeys: String, CodingKey {
        case number, title, state, isDraft, author, headRefName, baseRefName, createdAt, updatedAt, rawURL = "url",
             reviewDecision, labels, statusCheckRollup, comments, body, reviews, files, commits, additions, deletions,
             mergeable, mergeStateStatus
    }

    /// nil in lists (not fetched); detail only.
    var checks: GitHubChecksSummary? {
        guard let rollup = statusCheckRollup else { return nil }
        var s = GitHubChecksSummary()
        for c in rollup {
            switch (c.conclusion ?? c.state ?? c.status ?? "").uppercased() {
            case "SUCCESS", "NEUTRAL", "SKIPPED": s.passed += 1
            case "FAILURE", "ERROR", "TIMED_OUT", "CANCELLED", "STARTUP_FAILURE", "ACTION_REQUIRED": s.failed += 1
            default: s.pending += 1
            }
        }
        return s
    }
}

nonisolated struct GitHubCreatedPR: Sendable {
    let url: URL
    let number: Int
}
