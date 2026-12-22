import Foundation

/// A repository the user added to Stemma (persisted by `RepoStore`).
struct Repo: Codable, Hashable, Identifiable, Sendable {
    var id = UUID()
    var path: String
    var name: String
    var githubSlug: String?        // "owner/name"; nil = not a GitHub repo (Issues/PRs show N/A)
    var isPrivate: Bool?           // from GitHub; nil = unknown / not GitHub
    var projectType: ProjectType = .unknown
    var lastOpened: Date?          // set when a tab for this repo is opened; sorts the Welcome list
    var worktreeOf: UUID?          // set when this folder is a linked git worktree of another saved repo (the main one)

    var url: URL { URL(fileURLWithPath: path) }
    var git: GitClient { GitClient(url) }
    var owner: String? { githubSlug?.split(separator: "/").first.map(String.init) }
    var isWorktree: Bool { worktreeOf != nil }
    var githubURL: URL? { githubSlug.flatMap { URL(string: "https://github.com/\($0)") } }
}

extension Notification.Name {
    /// Posted when the selected repository changes. `object` is `Repo?`.
    static let currentRepoDidChange = Notification.Name("Stemma.currentRepoDidChange")
    /// Posted after any git operation that changes repo state (commit, checkout, fetch...), and when the app
    /// becomes active. `object` is the repo path `String`. Views showing that repo should reload.
    static let repoDidChange = Notification.Name("Stemma.repoDidChange")
    /// Posted when the saved repo list changes.
    static let repoListDidChange = Notification.Name("Stemma.repoListDidChange")
}

extension Repo {
    /// Call after a mutating git operation so every view reloads.
    func notifyChanged() {
        StatusCoalescer.shared.invalidate(path)
        NotificationCenter.default.post(name: .repoDidChange, object: path)
    }
}
