import Foundation

struct GHError: LocalizedError, Sendable {
    let message: String
    var errorDescription: String? { message }
    static let notInstalled = GHError(message: String(localized: "GitHub CLI (gh) is not installed. Install it with: brew install gh", comment: "User-visible text"))
}

/// Thin wrapper over the GitHub CLI. Auth lives in gh itself (`gh auth login`), not in this app.
nonisolated enum GH {
    static var executable: String? { Shell.which("gh") }
    static var isInstalled: Bool { executable != nil }

    /// Runs `gh args` and returns stdout. Throws on non-zero exit.
    /// Runs as `account` (a gh login), else as the account chosen for the repo the arguments name, else as gh's active account.
    @discardableResult
    static func run(_ args: [String], cwd: URL? = nil, stdin: Data? = nil, account: String? = nil,
                    onStderrLine: (@Sendable (String) -> Void)? = nil) async throws -> String {
        guard let exe = executable else { throw GHError.notInstalled }
        let env = try await environment(account: account ?? Self.account(forArgs: args))
        let r = try await Shell.run(exe, args, cwd: cwd, env: env, stdin: stdin, onStderrLine: onStderrLine)
        guard r.status == 0 else { throw GHError(message: r.err.trimmingCharacters(in: .whitespacesAndNewlines)) }
        return r.out
    }

    /// `gh api <path>` decoded as JSON (snake_case keys -> camelCase, ISO-8601 dates).
    static func api<T: Decodable>(_ path: String, as: T.Type = T.self, method: String = "GET",
                                  fields: [String: String] = [:]) async throws -> T {
        var args = ["api", path, "--method", method]
        for (k, v) in fields { args += ["-f", "\(k)=\(v)"] }
        let out = try await run(args)
        let dec = JSONDecoder()
        dec.keyDecodingStrategy = .convertFromSnakeCase
        dec.dateDecodingStrategy = .iso8601
        return try dec.decode(T.self, from: Data(out.utf8))
    }

    /// Whether gh's active account works. (`--active`: without it one expired secondary account fails the whole check.)
    static func isLoggedIn() async -> Bool {
        guard let exe = executable else { return false }
        return (try? await Shell.run(exe, ["auth", "status", "--hostname", "github.com", "--active"]).status) == 0
    }

    // MARK: Per-repository accounts
    // gh can be signed in to several accounts; one is "active" (the default). A repo may be set to use another one:
    // lowercased "owner/name" -> gh login, in UserDefaults. Still no tokens stored here: gh hands one out per call.

    private static let accountsKey = "githubAccountBySlug"
    static var repoAccounts: [String: String] { UserDefaults.standard.dictionary(forKey: accountsKey) as? [String: String] ?? [:] }

    /// The account chosen for a repo; nil = gh's active account.
    static func account(forSlug slug: String) -> String? { repoAccounts[slug.lowercased()] }

    static func setAccount(_ login: String?, forSlug slug: String) {
        var all = repoAccounts
        all[slug.lowercased()] = login
        UserDefaults.standard.set(all, forKey: accountsKey)
    }

    /// The account of the repo a gh call targets: an argument that is a repo with a chosen account (`-R owner/name`,
    /// `repo view owner/name`) or an API path under `repos/owner/name`.
    static func account(forArgs args: [String]) -> String? {
        let all = repoAccounts
        guard !all.isEmpty else { return nil }
        for arg in args.map({ $0.lowercased() }) {
            if let login = all[arg] { return login }
            guard let r = arg.range(of: "repos/") else { continue }
            let parts = arg[r.upperBound...].split(whereSeparator: { $0 == "/" || $0 == "?" }).prefix(2)
            if parts.count == 2, let login = all[parts.joined(separator: "/")] { return login }
        }
        return nil
    }

    /// Environment that makes gh, and git's gh credential helper, act as `login` instead of the active account.
    /// Empty for nil. Throws when that account is no longer signed in.
    static func environment(account login: String?) async throws -> [String: String] {
        guard let login else { return [:] }
        guard let exe = executable else { throw GHError.notInstalled }
        let r = try await Shell.run(exe, ["auth", "token", "--hostname", "github.com", "--user", login])
        let token = r.out.trimmingCharacters(in: .whitespacesAndNewlines)
        guard r.status == 0, !token.isEmpty else {
            throw GHError(message: String(localized: "This repository is set to use the GitHub account @\(login), which is no longer signed in. Choose another account at the bottom of the sidebar, or sign in again in Settings.", comment: "Error; GitHub login"))
        }
        return ["GH_TOKEN": token]
    }
}
