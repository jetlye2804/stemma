import AppKit

// Disk cache for GitHub issue / PR data (stale-while-revalidate + ETag conditional requests) and avatar images.
// Layout: ~/Library/Application Support/Stemma/GitHubCache/<owner>/<repo>/<key>.json, and .../_avatars/<login>.png.

nonisolated struct GHCacheEntry: Codable, Sendable {
    var etag: String?
    var fetchedAt: Date
    var body: String
}

nonisolated enum GHDiskCache {
    static let root: URL = {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return base.appendingPathComponent("Stemma/GitHubCache", isDirectory: true)
    }()
    static let maxUnusedAge: TimeInterval = 30 * 86400

    static func file(_ slug: String, _ key: String) -> URL {
        let safe = slug.split(separator: "/").map { $0.replacingOccurrences(of: "..", with: "_") }.joined(separator: "/")
        return root.appendingPathComponent(safe, isDirectory: true).appendingPathComponent(key + ".json")
    }

    /// Reads an entry and marks it as used (so pruning only removes things not opened for a long time).
    static func load(_ slug: String, _ key: String) -> GHCacheEntry? {
        let url = file(slug, key)
        guard let data = try? Data(contentsOf: url), let e = try? JSONDecoder().decode(GHCacheEntry.self, from: data) else { return nil }
        try? FileManager.default.setAttributes([.modificationDate: Date()], ofItemAtPath: url.path)
        return e
    }

    static func store(_ slug: String, _ key: String, _ entry: GHCacheEntry) {
        let url = file(slug, key)
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        if let data = try? JSONEncoder().encode(entry) { try? data.write(to: url, options: .atomic) }
    }

    /// Deletes files nobody opened for 30 days (cap on cache growth). Cheap; call once per launch.
    static func prune() {
        guard let e = FileManager.default.enumerator(at: root, includingPropertiesForKeys: [.contentModificationDateKey, .isRegularFileKey]) else { return }
        let cutoff = Date().addingTimeInterval(-maxUnusedAge)
        for case let url as URL in e {
            let v = try? url.resourceValues(forKeys: [.contentModificationDateKey, .isRegularFileKey])
            if v?.isRegularFile == true, let d = v?.contentModificationDate, d < cutoff { try? FileManager.default.removeItem(at: url) }
        }
    }

    /// Conditional REST fetch. Returns the body and whether it differs from what was cached. Skips the network when the
    /// cache is younger than `maxAge` (unless `force`); otherwise sends `If-None-Match` (a 304 costs no rate limit).
    @concurrent
    static func revalidate(_ slug: String, key: String, path: String, accept: String? = nil, maxAge: TimeInterval,
                           force: Bool) async throws -> (body: String, changed: Bool) {
        let entry = load(slug, key)
        if let entry, !force, Date().timeIntervalSince(entry.fetchedAt) < maxAge { return (entry.body, false) }
        let r = try await GitHubAPI.rawGET(path, accept: accept, etag: entry?.etag)
        if r.notModified, var e = entry {
            e.fetchedAt = Date(); store(slug, key, e)
            #if DEBUG
            print("[GHCache] 304 Not Modified \(slug) \(key)")
            #endif
            return (e.body, false)
        }
        store(slug, key, GHCacheEntry(etag: r.etag, fetchedAt: Date(), body: r.body))
        #if DEBUG
        print("[GHCache] 200 fetched \(slug) \(key)")
        #endif
        return (r.body, entry?.body != r.body)
    }

    /// Same for `gh ... --json` calls, which have no ETag: time-based stale-while-revalidate only.
    @concurrent
    static func revalidate(_ slug: String, key: String, maxAge: TimeInterval, force: Bool,
                           fetch: @Sendable () async throws -> String) async throws -> (body: String, changed: Bool) {
        let entry = load(slug, key)
        if let entry, !force, Date().timeIntervalSince(entry.fetchedAt) < maxAge { return (entry.body, false) }
        let body = try await fetch()
        store(slug, key, GHCacheEntry(etag: nil, fetchedAt: Date(), body: body))
        return (body, entry?.body != body)
    }
}

/// Author avatars: memory cache, disk cache (refreshed weekly), 64px images from GitHub's CDN (not API calls).
@MainActor
enum GHAvatars {
    private static let memory = NSCache<NSString, NSImage>()
    private static var pending: [String: [(NSImage) -> Void]] = [:]
    private static let dir = GHDiskCache.root.appendingPathComponent("_avatars", isDirectory: true)

    static func key(_ login: String) -> String { String(login.map { $0.isLetter || $0.isNumber || $0 == "-" ? $0 : "_" }) }

    /// `avatar_url` when known, else github.com/<login>.png (works for users and, with the app/ prefix and [bot] suffix removed, apps).
    static func imageURL(login: String, url: URL?) -> URL? {
        if let url, var c = URLComponents(url: url, resolvingAgainstBaseURL: false) {
            c.queryItems = (c.queryItems ?? []).filter { $0.name != "s" } + [URLQueryItem(name: "s", value: "64")]
            return c.url
        }
        var name = login
        if name.hasPrefix("app/") { name.removeFirst(4) }
        if name.hasSuffix("[bot]") { name.removeLast(5) }
        return URL(string: "https://github.com/\(name).png?size=64")
    }

    /// Calls `done` (possibly synchronously) with the image; fetches in the background when not cached.
    static func load(login: String, url: URL?, done: @escaping (NSImage) -> Void) {
        let k = key(login)
        if let img = memory.object(forKey: k as NSString) { done(img); return }
        let file = dir.appendingPathComponent(k + ".png")
        var stale = true
        if let img = NSImage(contentsOf: file) {
            memory.setObject(img, forKey: k as NSString); done(img)
            let age = (try? file.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate).flatMap { $0 }.map { Date().timeIntervalSince($0) } ?? .infinity
            stale = age > 7 * 86400
        }
        guard stale, let remote = imageURL(login: login, url: url) else { return }
        if pending[k] != nil { pending[k]?.append(done); return }
        pending[k] = [done]
        Task {
            let data = try? await URLSession.shared.data(from: remote).0
            let img = data.flatMap { NSImage(data: $0) }
            if let img, let data {
                try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
                try? data.write(to: file, options: .atomic)
                memory.setObject(img, forKey: k as NSString)
                for cb in pending[k] ?? [] { cb(img) }
            }
            pending[k] = nil
        }
    }
}

/// Round avatar with a `person.crop.circle` placeholder while loading.
final class GHAvatarView: NSImageView {
    private var current = ""
    init(size: CGFloat) {
        super.init(frame: .zero)
        imageScaling = .scaleProportionallyUpOrDown
        wantsLayer = true
        layer?.cornerRadius = size / 2; layer?.masksToBounds = true
        translatesAutoresizingMaskIntoConstraints = false
        widthAnchor.constraint(equalToConstant: size).isActive = true
        heightAnchor.constraint(equalToConstant: size).isActive = true
        setContentHuggingPriority(.required, for: .horizontal)
        setContentCompressionResistancePriority(.required, for: .horizontal)
    }
    required init?(coder: NSCoder) { fatalError() }

    func configure(login: String, url: URL?) {
        current = login
        let ph = NSImage(systemSymbolName: "person.crop.circle", accessibilityDescription: login)
        image = ph; contentTintColor = .tertiaryLabelColor
        GHAvatars.load(login: login, url: url) { [weak self] img in
            guard let self, self.current == login else { return }
            self.contentTintColor = nil; self.image = img
        }
    }
}
