import Foundation

/// Pure helpers for clone / new repository (Foundation only, covered by Tests/ProjectTypeCheck).
nonisolated enum AddRepoSupport {
    /// "owner/repo" -> GitHub URL (https, or `git@github.com:` when `ssh`); full URLs / scp-style / absolute paths pass through; anything else is nil.
    static func cloneURL(from input: String, ssh: Bool = false) -> String? {
        let s = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !s.isEmpty, !s.hasPrefix("-") else { return nil }
        if s.hasPrefix("/") || s.hasPrefix("~") { return (s as NSString).expandingTildeInPath }   // local path (spaces allowed)
        guard !s.contains(" ") else { return nil }
        if s.contains("://") || s.hasPrefix("git@") { return s }
        let parts = s.split(separator: "/", omittingEmptySubsequences: false)
        let ok = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-_.")
        if parts.count == 2, parts.allSatisfy({ !$0.isEmpty && $0.unicodeScalars.allSatisfy(ok.contains) }) {
            return githubURL(slug: s, ssh: ssh)
        }
        return nil
    }

    static func githubURL(slug: String, ssh: Bool) -> String { ssh ? "git@github.com:\(slug).git" : "https://github.com/\(slug).git" }

    /// True for `git@host:path` and `ssh://` URLs.
    static func isSSH(_ url: String) -> Bool { url.hasPrefix("git@") || url.hasPrefix("ssh://") }

    /// `--` keeps a URL or path starting with "-" from being parsed as an option. SSH runs non-interactively
    /// (no TTY to answer prompts): it fails fast without a key and trusts a new host key once (first github.com clone).
    static func cloneArguments(url: String, dest: String) -> [String] {
        (isSSH(url) ? ["-c", "core.sshCommand=ssh -o BatchMode=yes -o StrictHostKeyChecking=accept-new"] : []) + ["clone", "--progress", "--", url, dest]
    }

    /// Default folder name git would use: last path component without ".git".
    static func folderName(forCloneURL url: String) -> String {
        var s = url.trimmingCharacters(in: CharacterSet(charactersIn: "/ "))
        if s.hasSuffix(".git") { s.removeLast(4) }
        return s.split(whereSeparator: { $0 == "/" || $0 == ":" }).last.map(String.init) ?? ""
    }

    /// One git progress line. `text` is the localized phase, `percent` and `transfer` are formatted for display.
    /// `fraction` maps receiving to 0...0.8 and resolving to 0.8...1 (clone progress bar).
    struct Progress: Equatable {
        var fraction: Double?
        var text: String
        var percent: String?
        var transfer: String?   // "1.2 MB · 2 MB/s". git reports the received size and the speed, never the total size.

        /// "Receiving objects… 45%", and with `withTransfer` "Receiving objects… 45% · 1.2 MB · 2 MB/s".
        func summary(withTransfer: Bool) -> String {
            let detail = [percent, withTransfer ? transfer : nil].compactMap { $0 }.joined(separator: " · ")
            return detail.isEmpty ? text : String(localized: "\(text) \(detail)", comment: "Git progress; phase name, then percent and transferred size")
        }
    }

    /// Parses a git progress line ("Receiving objects:  45% (9/20), 1.20 MiB | 2.00 MiB/s"); nil for other lines.
    static func parseProgress(_ line: String) -> Progress? {
        let l = line.replacingOccurrences(of: "remote: ", with: "").trimmingCharacters(in: .whitespaces)
        guard let colon = l.firstIndex(of: ":") else { return nil }
        let phase = String(l[..<colon])
        let text: String
        switch phase {
        case "Enumerating objects": text = String(localized: "Enumerating objects…", comment: "Clone progress phase")
        case "Counting objects": text = String(localized: "Counting objects…", comment: "Clone progress phase")
        case "Compressing objects": text = String(localized: "Compressing objects…", comment: "Clone progress phase")
        case "Receiving objects": text = String(localized: "Receiving objects…", comment: "Clone progress phase")
        case "Resolving deltas": text = String(localized: "Resolving deltas…", comment: "Clone progress phase")
        case "Unpacking objects": text = String(localized: "Unpacking objects…", comment: "Fetch progress phase")
        case "Writing objects": text = String(localized: "Writing objects…", comment: "Push progress phase")
        case "Updating files": text = String(localized: "Updating files…", comment: "Clone progress phase")
        default: return nil
        }
        var p = Progress(text: text)
        if let pct = l.split(separator: " ").first(where: { $0.hasSuffix("%") }), let v = Double(pct.dropLast()) {
            p.percent = (v / 100).formatted(.percent.precision(.fractionLength(0)))
            switch phase {
            case "Receiving objects": p.fraction = v / 100 * 0.8
            case "Resolving deltas": p.fraction = 0.8 + v / 100 * 0.2
            default: break
            }
        }
        // "1.20 MiB | 2.00 MiB/s": the first size is the received total, the size with "/s" is the speed.
        var sizes: [String] = []
        for m in l.matches(of: #/([\d.]+) (bytes|KiB|MiB|GiB)(/s)?/#) {
            guard let n = Double(m.1) else { continue }
            let unit: Double = switch m.2 { case "KiB": 1024; case "MiB": 1_048_576; case "GiB": 1_073_741_824; default: 1 }
            let size = ByteCountFormatter.string(fromByteCount: Int64(n * unit), countStyle: .file)
            sizes.append(m.3 == nil ? size : String(localized: "\(size)/s", comment: "Transfer speed; size per second"))
        }
        if !sizes.isEmpty { p.transfer = sizes.joined(separator: " · ") }
        return p
    }

    /// Arguments for publishing the freshly created repo (run from its folder). Never executed by tests.
    static func publishArguments(name: String, isPrivate: Bool, description: String) -> [String] {
        var args = ["repo", "create", name, isPrivate ? "--private" : "--public", "--source=.", "--remote=origin", "--push"]
        let d = description.trimmingCharacters(in: .whitespacesAndNewlines)
        if !d.isEmpty { args += ["--description", d] }
        return args
    }

    static func validName(_ name: String) -> Bool {
        !name.isEmpty && !name.contains("/") && !name.contains(":") && !name.hasPrefix(".") && name == name.trimmingCharacters(in: .whitespaces)
    }
}

nonisolated enum AddRepoIgnoreTemplate: String, CaseIterable {
    case none, apple, node, flutter, laravel, python

    var title: String {
        switch self {
        case .none: String(localized: "None", comment: "No .gitignore template option")
        case .apple: "macOS / Xcode / Swift"
        case .node: "Node"
        case .flutter: "Flutter / Dart"
        case .laravel: "Laravel / PHP"
        case .python: "Python"
        }
    }

    var contents: String {
        switch self {
        case .none: ""
        case .apple: ".DS_Store\n.build/\nbuild/\nDerivedData/\n*.xcuserstate\nxcuserdata/\n.swiftpm/\n*.xcodeproj/project.xcworkspace/xcuserdata/\nPods/\n"
        case .node: "node_modules/\ndist/\nbuild/\n.env\n.env.local\n*.log\nnpm-debug.log*\ncoverage/\n.DS_Store\n"
        case .flutter: ".dart_tool/\n.flutter-plugins\n.flutter-plugins-dependencies\n.packages\nbuild/\n.pub-cache/\n.idea/\n*.iml\nios/Pods/\n.DS_Store\n"
        case .laravel: "/vendor/\nnode_modules/\n.env\n.env.backup\n/public/hot\n/public/storage\n/storage/*.key\n.phpunit.result.cache\nHomestead.yaml\n.DS_Store\n"
        case .python: "__pycache__/\n*.py[cod]\n.venv/\nvenv/\n.env\nbuild/\ndist/\n*.egg-info/\n.pytest_cache/\n.DS_Store\n"
        }
    }
}
