import Foundation

/// The saved repository list, persisted as JSON in Application Support.
final class RepoStore {
    static let shared = RepoStore()

    private(set) var repos: [Repo] = []
    private let file: URL = {
        #if DEBUG
        if let p = UserDefaults.standard.string(forKey: "repoStore") { return URL(fileURLWithPath: p) }   // test runs: `-repoStore /tmp/x.json`
        #endif
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Stemma", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("repos.json")
    }()

    private init() {
        if let data = try? Data(contentsOf: file), let saved = try? JSONDecoder().decode([Repo].self, from: data) {
            repos = saved
        }
    }

    /// Adds a local working copy. Returns the existing entry if already added.
    /// Throws if the folder is not a git repository.
    @discardableResult
    func add(path: String) async throws -> Repo {
        let url = URL(fileURLWithPath: path).standardizedFileURL
        let top = try await GitClient(url).run("rev-parse", "--show-toplevel").trimmingCharacters(in: .whitespacesAndNewlines)
        if let existing = repos.first(where: { $0.path == top }) {
            if existing.worktreeOf == nil, let parent = await linkedParent(of: top) { var r = existing; r.worktreeOf = parent.id; update(r); return r }
            return existing
        }
        let git = GitClient(URL(fileURLWithPath: top))
        var repo = Repo(path: top, name: URL(fileURLWithPath: top).lastPathComponent)
        repo.worktreeOf = await linkedParent(of: top)?.id
        if let remote = await git.remoteURL() { repo.githubSlug = GitClient.githubSlug(fromRemote: remote) }
        repo.projectType = await ProjectType.detect(git)
        repos.append(repo)
        save()
        return repo
    }

    /// The saved main repo of `top` when `top` is a linked worktree (`.git` is a file and the common dir differs); adds the main repo if needed.
    private func linkedParent(of top: String) async -> Repo? {
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: top + "/.git", isDirectory: &isDir), !isDir.boolValue else { return nil }   // cheap pre-filter
        let git = GitClient(URL(fileURLWithPath: top))
        guard let dir = try? await git.run("rev-parse", "--absolute-git-dir"),
              let common = try? await git.run("rev-parse", "--path-format=absolute", "--git-common-dir") else { return nil }
        let (d, c) = (dir.trimmingCharacters(in: .whitespacesAndNewlines), common.trimmingCharacters(in: .whitespacesAndNewlines))
        guard d != c, c.hasSuffix("/.git") else { return nil }
        return try? await add(path: String(c.dropLast(5)))
    }

    /// Links saved worktree folders to their main repo (repos added before `worktreeOf` existed). Call at launch.
    func backfillWorktreeParents() async {
        for repo in repos where repo.worktreeOf == nil && FileManager.default.fileExists(atPath: repo.path) {
            if let parent = await linkedParent(of: repo.path), var r = repos.first(where: { $0.id == repo.id }) {
                r.worktreeOf = parent.id
                update(r)
            }
        }
    }

    func update(_ repo: Repo) {
        guard let i = repos.firstIndex(where: { $0.id == repo.id }) else { return }
        repos[i] = repo
        save()
    }

    func markOpened(_ repo: Repo) {
        guard var r = repos.first(where: { $0.id == repo.id }) else { return }
        r.lastOpened = Date()
        update(r)
    }

    func remove(_ repo: Repo) {
        repos.removeAll { $0.id == repo.id }
        save()
    }

    private func save() {
        if let data = try? JSONEncoder().encode(repos) { try? data.write(to: file, options: .atomic) }
        NotificationCenter.default.post(name: .repoListDidChange, object: nil)
    }
}
