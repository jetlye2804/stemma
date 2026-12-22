import AppKit
import Shiki

/// One code row of a diff, as rendered by `DiffView` (`loc` = UTF-16 offset of `text` in the text storage).
nonisolated struct DiffCodeLine: Sendable {
    enum Kind: Sendable { case context, added, removed }
    let kind: Kind
    let text: String
    let loc: Int
}

/// All hunks of one file in the diff.
nonisolated struct DiffFileJob: Sendable {
    let path: String
    var hunks: [[DiffCodeLine]] = []
    var bytes = 0
}

/// A foreground colour / font-style run to apply to the text storage. `rgba == nil` means default label colour.
nonisolated struct DiffSpan: Sendable {
    let range: NSRange
    let rgba: UInt32?
    let bold: Bool, italic: Bool
}

/// Shiki-backed tokenizer for diff code. Everything here is pure + thread-safe; call off the main actor.
///
/// Approach (two-sided): per hunk, the "new side" (context + added lines) and the "old side"
/// (context + removed lines) are tokenized as two separate blocks so multi-line constructs resolve correctly;
/// context and added rows take colours from the new side, removed rows from the old side.
/// `grammarState` is carried hunk-to-hunk per side (a heuristic: the lines between hunks are unseen).
nonisolated enum DiffHighlighter {
    static let maxFileBytes = 1_500_000
    static let maxLineLength = 5_000

    // ponytail: one shared instance; a failed init (missing assets) just disables highlighting.
    private static let shared = try? ShikiHighlighter(defaultTheme: "github-light")

    private static let languageByFilename: [String: String] = [
        "dockerfile": "docker", "podfile": "ruby", "gemfile": "ruby", "rakefile": "ruby", "fastfile": "ruby",
        "appfile": "ruby", "brewfile": "ruby", "vagrantfile": "ruby", "makefile": "makefile", "gnumakefile": "makefile",
        ".gitignore": "shellscript", ".gitattributes": "shellscript", ".dockerignore": "shellscript",
        ".bashrc": "shellscript", ".zshrc": "shellscript", ".profile": "shellscript", ".env": "dotenv",
        "cmakelists.txt": "cmake", "package.swift": "swift", "go.mod": "go",
        ".gitmodules": "ini", ".editorconfig": "ini",
    ]
    private static let languageByExtension: [String: String] = [
        "h": "c", "m": "objective-c", "mm": "objective-cpp", "podspec": "ruby", "gemspec": "ruby", "rake": "ruby",
        "xcconfig": "properties", "entitlements": "xml", "plist": "xml", "storyboard": "xml", "xib": "xml",
        "xcstrings": "json", "strings": "properties", "env": "dotenv", "gradle": "groovy", "kts": "kotlin",
        "mjs": "javascript", "cjs": "javascript", "htm": "html", "sh": "shellscript", "zsh": "shellscript",
        "bash": "shellscript", "rs": "rust", "kt": "kotlin", "cc": "cpp", "cxx": "cpp", "hpp": "cpp", "hh": "cpp",
        "gql": "graphql", "tf": "terraform",
    ]

    /// Shiki language id for a repo-relative path, or nil for plain text. `sample` disambiguates `.h` (C vs Objective-C).
    static func language(forPath path: String, sample: String = "") -> String? {
        guard let h = shared else { return nil }
        let name = (path as NSString).lastPathComponent.lowercased()
        var cand = languageByFilename[name]
        if cand == nil {
            let ext = (name as NSString).pathExtension
            guard !ext.isEmpty else { return nil }
            if ext == "h", ["@interface", "@property", "@end", "NS_ASSUME_NONNULL"].contains(where: sample.contains) {
                cand = "objective-c"
            } else { cand = languageByExtension[ext] ?? ext }
        }
        guard let c = cand, (try? h.codeToTokens("a", language: c, theme: "github-light")) != nil else { return nil }
        return c
    }

    static func spans(for job: DiffFileJob, dark: Bool) -> [DiffSpan] {
        guard let h = shared, job.bytes <= maxFileBytes else { return [] }
        let sample = job.hunks.first.map { $0.prefix(40).map(\.text).joined(separator: "\n") } ?? ""
        guard let lang = language(forPath: job.path, sample: sample) else { return [] }
        let theme = dark ? "github-dark" : "github-light"
        let opts = TokenizeWithThemeOptions(tokenizeMaxLineLength: maxLineLength)
        var out: [DiffSpan] = []
        var newState: (any GrammarState)?, oldState: (any GrammarState)?

        /// Tokenizes `lines` as one block and appends spans for those matching `emit`.
        func run(_ lines: [DiffCodeLine], state: inout (any GrammarState)?, emit: (DiffCodeLine) -> Bool) {
            guard !lines.isEmpty, !Task.isCancelled,
                  let r = try? h.codeToTokens(lines.map(\.text).joined(separator: "\n"), language: lang, theme: theme, options: opts, grammarState: state),
                  r.tokens.count == lines.count else { return }
            state = r.grammarState
            let fg = r.fg.flatMap(parse)
            var start = 0
            for (i, line) in lines.enumerated() {
                defer { start += line.text.utf16.count + 1 }
                guard emit(line) else { continue }
                for t in r.tokens[i] {
                    let col = t.offset - start
                    let len = t.content.utf16.count
                    guard col >= 0, len > 0, col + len <= line.text.utf16.count,
                          t.content.contains(where: { !$0.isWhitespace }) else { continue }
                    let fs = t.fontStyle ?? []
                    let rgb = t.color.flatMap(parse)
                    if rgb == fg, fs.isEmpty { continue }   // default colour + plain style: already what the text storage shows
                    out.append(DiffSpan(range: NSRange(location: line.loc + col, length: len),
                                        rgba: rgb == fg ? nil : rgb,
                                        bold: fs.contains(.bold), italic: fs.contains(.italic)))
                }
            }
        }
        for hunk in job.hunks {
            if Task.isCancelled { break }
            run(hunk.filter { $0.kind != .removed }, state: &newState) { $0.kind != .removed }
            if hunk.contains(where: { $0.kind == .removed }) {
                run(hunk.filter { $0.kind != .added }, state: &oldState) { $0.kind == .removed }
            }
        }
        return out
    }

    /// "#RRGGBB" or "#RRGGBBAA" -> 0xRRGGBBAA
    private static func parse(_ hex: String) -> UInt32? {
        var s = Substring(hex)
        if s.hasPrefix("#") { s = s.dropFirst() }
        guard s.count == 6 || s.count == 8, let v = UInt32(s, radix: 16) else { return nil }
        return s.count == 6 ? v << 8 | 0xFF : v
    }
}
