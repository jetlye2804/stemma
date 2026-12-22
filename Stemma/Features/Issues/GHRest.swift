import Foundation

// REST (`gh api`, Accept: application/vnd.github.full+json) payloads of the Issues / PR tabs: raw Markdown + GitHub-rendered HTML.

nonisolated enum GHRest {
    static let htmlAccept = "application/vnd.github.full+json"

    struct User: Decodable, Sendable { let login: String; let avatarUrl: URL? }
    struct Marker: Decodable, Sendable {}
    struct Issue: Decodable, Sendable {
        let number: Int
        let title: String
        let state: String
        let user: User?
        let labels: [GitHubLabel]
        let assignees: [User]
        let createdAt: Date
        let updatedAt: Date
        let htmlUrl: URL?
        let body: String?
        let bodyHtml: String?
        let comments: Int
        let pullRequest: Marker?          // present on PRs (the issues endpoints list them too)
    }
    struct Comment: Decodable, Sendable { let nodeId: String; let user: User?; let body: String?; let bodyHtml: String?; let createdAt: Date }
    struct Review: Decodable, Sendable { let nodeId: String; let user: User?; let state: String; let body: String?; let bodyHtml: String?; let submittedAt: Date? }

    static func decode<T: Decodable>(_ json: String) throws -> T {
        let d = JSONDecoder()
        d.keyDecodingStrategy = .convertFromSnakeCase
        d.dateDecodingStrategy = .iso8601
        return try d.decode(T.self, from: Data(json.utf8))
    }
}

extension GHRest.User { var author: GitHubAuthor { GitHubAuthor(login: login, name: nil, avatarURL: avatarUrl) } }

extension GHRest.Issue {
    var model: GitHubIssue {
        GitHubIssue(number: number, title: title, state: state.uppercased(), author: user?.author, labels: labels,
                    assignees: assignees.map(\.author), createdAt: createdAt, updatedAt: updatedAt, url: htmlUrl, body: body, commentTotal: comments)
    }
}

/// One body of text shown in the detail pane: the description, a comment or a review.
struct GHEntry: Sendable {
    var login: String
    var avatarURL: URL?
    var date: Date?
    var badge: String?          // review state text
    var raw: String
    var html: String?
}

struct GHSection {
    var title: String
    var entries: [GHEntry]
    var plain = false           // description: no author header
    var emptyNote: String
}

extension GHRest.Comment { var entry: GHEntry { GHEntry(login: user?.login ?? "ghost", avatarURL: user?.avatarUrl, date: createdAt, badge: nil, raw: body ?? "", html: bodyHtml) } }
