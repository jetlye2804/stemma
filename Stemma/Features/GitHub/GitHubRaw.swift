import Foundation

// Raw REST access with conditional requests (used by the Issues / Pull Requests disk cache).

nonisolated struct GHRawResponse: Sendable {
    let status: Int                 // 2xx or 304 (Not Modified: counts nothing against the rate limit)
    let etag: String?
    let body: String
    var notModified: Bool { status == 304 }
}

/// GitHub refused the request because the rate limit is used up.
nonisolated struct GHRateLimited: LocalizedError, Sendable {
    let resetAt: Date?
    var errorDescription: String? { String(localized: "GitHub API rate limit reached.", comment: "Error when GitHub's rate limit is exhausted") }
}

extension GitHubAPI {
    /// `gh api -i <path>` with optional `Accept` and `If-None-Match`. gh exits 1 on 304 and on HTTP errors, so the
    /// status line and headers are parsed from stdout. Throws `GHRateLimited` or `GHError`.
    @concurrent
    static func rawGET(_ path: String, accept: String? = nil, etag: String? = nil) async throws -> GHRawResponse {
        guard let exe = GH.executable else { throw GHError.notInstalled }
        var args = ["api", "-i", path]
        if let accept { args += ["-H", "Accept: \(accept)"] }
        if let etag { args += ["-H", "If-None-Match: \(etag)"] }
        let r = try await Shell.run(exe, args, env: try await GH.environment(account: GH.account(forArgs: args)))
        let out = r.out
        let sep = out.range(of: "\r\n\r\n") ?? out.range(of: "\n\n")
        guard let sep, let statusLine = out.split(whereSeparator: \.isNewline).first,
              let status = statusLine.split(separator: " ").dropFirst().first.flatMap({ Int($0) }) else {
            throw GHError(message: r.err.trimmingCharacters(in: .whitespacesAndNewlines))
        }
        var headers: [String: String] = [:]
        for line in out[..<sep.lowerBound].split(whereSeparator: \.isNewline).dropFirst() {
            if let c = line.firstIndex(of: ":") {
                headers[line[..<c].lowercased()] = line[line.index(after: c)...].trimmingCharacters(in: .whitespaces)
            }
        }
        let body = String(out[sep.upperBound...])
        if (200..<300).contains(status) || status == 304 { return GHRawResponse(status: status, etag: headers["etag"], body: body) }
        if status == 403 || status == 429, headers["x-ratelimit-remaining"] == "0" || body.localizedCaseInsensitiveContains("rate limit") {
            throw GHRateLimited(resetAt: headers["x-ratelimit-reset"].flatMap(TimeInterval.init).map { Date(timeIntervalSince1970: $0) })
        }
        let msg = (try? JSONSerialization.jsonObject(with: Data(body.utf8)) as? [String: Any])?["message"] as? String
        throw GHError(message: msg ?? "HTTP \(status)")
    }
}
