import AppKit
import SwiftHighlight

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

/// SwiftHighlight-backed tokenizer for diff code. Everything here is pure + thread-safe; call off the main actor.
///
/// Approach (two-sided): per hunk, the "new side" (context + added lines) and the "old side"
/// (context + removed lines) are tokenized as two separate runs so multi-line constructs resolve correctly;
/// context and added rows take colours from the new side, removed rows from the old side.
/// The line state is carried hunk-to-hunk per side (a heuristic: the lines between hunks are unseen).
nonisolated enum DiffHighlighter {
    static let maxFileBytes = 1_500_000
    static let maxLineLength = 5_000

    /// File names and extensions SwiftHighlight does not know, mapped to the closest language it has.
    private static let languageByFilename: [String: String] = [
        ".gitignore": "shell", ".gitattributes": "shell", ".dockerignore": "shell", "go.mod": "go",
    ]
    private static let languageByExtension: [String: String] = [
        "xcconfig": "ini", "strings": "ini", "xcstrings": "json", "gradle": "java", "groovy": "java", "astro": "html", "twig": "html",
    ]

    /// The language for a repo-relative path, or nil for plain text.
    static func language(forPath path: String) -> Language? {
        let name = (path as NSString).lastPathComponent.lowercased()
        if let id = languageByFilename[name] ?? languageByExtension[(name as NSString).pathExtension] {
            return LanguageRegistry.shared.language(named: id)
        }
        return LanguageRegistry.shared.language(forPath: path)
    }

    static func spans(for job: DiffFileJob, dark: Bool) -> [DiffSpan] {
        guard job.bytes <= maxFileBytes, let lang = language(forPath: job.path) else { return [] }
        let theme = dark ? AdaptiveTheme.github.dark : AdaptiveTheme.github.light
        let plain = theme.defaultStyle
        var styles: [Scope: ResolvedStyle] = [:]
        var out: [DiffSpan] = []
        let newSide = LineTokenizer(language: lang), oldSide = LineTokenizer(language: lang)

        /// Tokenizes `lines` in order on one side and appends spans for those matching `emit`.
        func run(_ lines: [DiffCodeLine], on side: LineTokenizer, emit: (DiffCodeLine) -> Bool) {
            for line in lines {
                let utf8Count = line.text.utf8.count
                guard utf8Count <= maxLineLength else { continue }   // a very long line keeps the state of the line before it
                let tokens = side.tokenize(line.text)
                guard emit(line), !tokens.isEmpty else { continue }
                let map = utf8Count == line.text.utf16.count ? nil : utf16Offsets(line.text)   // nil = ASCII: the offsets are equal
                for t in tokens {
                    let st = styles[t.scope] ?? { let v = theme.style(for: t.scope); styles[t.scope] = v; return v }()
                    let sameColor = st.foreground == plain.foreground
                    if sameColor, !st.bold, !st.italic { continue }   // default colour + plain style: already what the text storage shows
                    let lo = map?[t.range.lowerBound] ?? t.range.lowerBound, hi = map?[t.range.upperBound] ?? t.range.upperBound
                    guard hi > lo else { continue }
                    let c = st.foreground
                    out.append(DiffSpan(range: NSRange(location: line.loc + lo, length: hi - lo),
                                        rgba: sameColor ? nil : UInt32(c.red) << 24 | UInt32(c.green) << 16 | UInt32(c.blue) << 8 | UInt32(c.alpha),
                                        bold: st.bold, italic: st.italic))
                }
            }
        }
        for hunk in job.hunks {
            if Task.isCancelled { break }
            run(hunk.filter { $0.kind != .removed }, on: newSide) { _ in true }
            if hunk.contains(where: { $0.kind == .removed }) {
                run(hunk.filter { $0.kind != .added }, on: oldSide) { $0.kind == .removed }
            }
        }
        return out
    }

    /// UTF-16 offset for each UTF-8 offset of `s` (token ranges are UTF-8, the text storage counts UTF-16).
    private static func utf16Offsets(_ s: String) -> [Int] {
        var map: [Int] = []
        map.reserveCapacity(s.utf8.count + 1)
        var u16 = 0
        for scalar in s.unicodeScalars {
            for _ in 0..<UTF8.width(scalar) { map.append(u16) }
            u16 += UTF16.width(scalar)
        }
        map.append(u16)
        return map
    }
}
