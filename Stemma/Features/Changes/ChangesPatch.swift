import Foundation

/// One file's unified diff, parsed so individual +/- lines can be included or excluded (GitHub Desktop style).
/// Works on BYTES end to end: every line keeps its exact bytes (Latin-1, invalid UTF-8, lone "\r", CRLF), so a patch built
/// here applies exactly what the user saw. Changed lines (`+`/`-`) are numbered 0..<changeCount in diff order.
nonisolated struct FilePatch: Sendable {
    typealias Bytes = [UInt8]

    struct Line: Sendable {
        enum Kind: Sendable { case context, added, removed }
        var kind: Kind
        var text: Bytes            // without the leading marker
        var noNewline = false      // followed by "\ No newline at end of file"
    }
    struct Hunk: Sendable {
        var oldStart: Int, oldCount: Int, newStart: Int, newCount: Int
        var tail: Bytes            // bytes after the closing "@@" (starts with a space when present)
        var lines: [Line]
    }
    /// Identity of an un-ticked line that survives edits elsewhere in the file: the line, plus its neighbours in the hunk.
    /// Line numbers are deliberately not part of it (they shift when other lines are added or removed).
    struct Key: Hashable, Sendable { var added: Bool; var text: Bytes; var prev: Bytes?; var next: Bytes? }

    enum Mode: Sendable {
        /// Patch for the index: unselected `+` dropped, unselected `-` kept as context.
        case stage
        /// Patch to apply in reverse to the working tree: unselected `-` dropped, unselected `+` kept as context.
        case discard
    }

    var header: [Bytes]
    var hunks: [Hunk]
    var changeCount: Int { hunks.reduce(0) { $0 + $1.lines.filter { $0.kind != .context }.count } }

    private static func str(_ b: Bytes) -> String { String(decoding: b, as: UTF8.self) }
    private static func has(_ b: Bytes, _ prefix: String) -> Bool { b.starts(with: Array(prefix.utf8)) }

    /// nil unless `diff` is a single file's textual diff that line selection can handle
    /// (no rename/copy/delete/mode change/binary/submodule).
    static func parse(_ diff: Data) -> FilePatch? {
        var lines = diff.split(separator: 10, omittingEmptySubsequences: false).map { Bytes($0) }
        if lines.last?.isEmpty == true { lines.removeLast() }
        guard let first = lines.first, has(first, "diff --git ") else { return nil }
        var header: [Bytes] = [first], hunks: [Hunk] = []
        for l in lines.dropFirst() {
            if has(l, "@@") {
                guard let h = parseHunkHeader(l) else { return nil }
                hunks.append(h)
                continue
            }
            if hunks.isEmpty {
                let s = str(l)
                let banned = ["rename ", "similarity ", "copy ", "dissimilarity ", "deleted file", "old mode", "new mode", "Binary files", "GIT binary patch"]
                if banned.contains(where: s.hasPrefix) || s.contains("mode 160000") || (s.hasPrefix("index ") && s.hasSuffix(" 160000")) { return nil }
                header.append(l)
                continue
            }
            if has(l, "diff --git ") { return nil }   // more than one file
            let i = hunks.count - 1
            switch l.first {
            case UInt8(ascii: "\\"): if !hunks[i].lines.isEmpty { hunks[i].lines[hunks[i].lines.count - 1].noNewline = true }
            case UInt8(ascii: "+"): hunks[i].lines.append(Line(kind: .added, text: Bytes(l.dropFirst())))
            case UInt8(ascii: "-"): hunks[i].lines.append(Line(kind: .removed, text: Bytes(l.dropFirst())))
            default: hunks[i].lines.append(Line(kind: .context, text: Bytes(l.dropFirst())))
            }
            if has(hunks[i].lines.last?.text ?? [], "Subproject commit ") { return nil }
        }
        guard !hunks.isEmpty else { return nil }
        return FilePatch(header: header, hunks: hunks)
    }

    private static func parseHunkHeader(_ l: Bytes) -> Hunk? {
        // "@@ -a[,b] +c[,d] @@ tail"
        guard let close = (3 ..< max(3, l.count - 1)).first(where: { l[$0] == 64 && l[$0 + 1] == 64 }) else { return nil }   // second "@@"
        let parts = str(Bytes(l[..<close])).split(separator: " ")
        guard parts.count == 3, parts[0] == "@@", parts[1].hasPrefix("-"), parts[2].hasPrefix("+") else { return nil }
        func range(_ s: Substring) -> (Int, Int)? {
            let f = s.dropFirst().split(separator: ",", omittingEmptySubsequences: false)
            guard let a = Int(f[0]) else { return nil }
            if f.count > 1 { guard let b = Int(f[1]) else { return nil }; return (a, b) }
            return (a, 1)
        }
        guard let o = range(parts[1]), let n = range(parts[2]) else { return nil }
        return Hunk(oldStart: o.0, oldCount: o.1, newStart: n.0, newCount: n.1, tail: Bytes(l[(close + 2)...]), lines: [])
    }

    /// One key per changed line, in change-index order.
    var keys: [Key] {
        var out: [Key] = []
        for h in hunks {
            for (i, l) in h.lines.enumerated() where l.kind != .context {
                out.append(Key(added: l.kind == .added, text: l.text,
                               prev: i > 0 ? h.lines[i - 1].text : nil, next: i + 1 < h.lines.count ? h.lines[i + 1].text : nil))
            }
        }
        return out
    }

    /// Finds the stored un-ticked keys in this diff. `missing` = stored keys that no longer exist (the file changed under the selection).
    /// A key matching several identical lines un-ticks all of them (the safe direction: never commits something the user excluded).
    func resolve(_ stored: Set<Key>) -> (unselected: Set<Int>, missing: Set<Key>) {
        let ks = keys
        var found = Set<Key>(), off = Set<Int>()
        for (i, k) in ks.enumerated() where stored.contains(k) { off.insert(i); found.insert(k) }
        normalizeTies(&off)
        return (off, stored.subtracting(found))
    }

    /// Change-index range of each hunk.
    var hunkRanges: [Range<Int>] {
        var start = 0
        return hunks.map { h in
            defer { start += h.lines.filter { $0.kind != .context }.count }
            return start ..< start + h.lines.filter { $0.kind != .context }.count
        }
    }

    /// Groups of changes that must be ticked together: a removed last line without trailing newline and the lines added after it
    /// in the hunk (git can't express "keep that line as context" there, because adding lines gives it a newline).
    var ties: [[Int]] {
        var out: [[Int]] = [], base = 0
        for h in hunks {
            let changes = h.lines.filter { $0.kind != .context }
            if let r = changes.lastIndex(where: { $0.kind == .removed && $0.noNewline }) {
                let added = changes.indices.filter { $0 > r && changes[$0].kind == .added }
                if !added.isEmpty { out.append(([r] + added).map { base + $0 }) }
            }
            base += changes.count
        }
        return out
    }

    func normalizeTies(_ unselected: inout Set<Int>) {
        for g in ties where g.contains(where: unselected.contains) { unselected.formUnion(g) }
    }

    /// Patch bytes containing only the changes whose index is NOT in `unselected`; nil if nothing is left.
    /// Any "\ No newline at end of file" marker. Discard is refused for those: reverse-applying them can't be made exact.
    var hasNoNewline: Bool { hunks.contains { $0.lines.contains { $0.noNewline } } }

    func patch(unselected: Set<Int>, mode: Mode = .stage) -> Data? {
        if mode == .discard && hasNoNewline { return nil }
        var out: [Bytes] = header
        var delta = 0, idx = 0, any = false
        let nl = Array("\\ No newline at end of file".utf8)
        for h in hunks {
            var body: [Bytes] = [], oc = 0, nc = 0, changed = false
            // Defensive (the UI ties these): an unselected no-newline "-" followed by a kept "+" can't be a context line; keep that "-".
            var forced = Set<Int>(), pendingNoNL: Int?
            var k = idx
            for l in h.lines where l.kind != .context {
                if mode == .stage, l.kind == .removed, l.noNewline, unselected.contains(k) { pendingNoNL = k }
                if mode == .stage, l.kind == .added, !unselected.contains(k), let p = pendingNoNL { forced.insert(p); pendingNoNL = nil }
                k += 1
            }
            for l in h.lines {
                var included = true, asContext = false
                if l.kind != .context {
                    let off = unselected.contains(idx) && !forced.contains(idx)
                    idx += 1
                    if off {
                        switch (mode, l.kind) {
                        case (.stage, .added), (.discard, .removed): included = false
                        default: asContext = true
                        }
                    }
                }
                guard included else { continue }
                let kind: Line.Kind = asContext ? .context : l.kind
                switch kind {
                case .context: body.append([32] + l.text); oc += 1; nc += 1
                case .added: body.append([43] + l.text); nc += 1; changed = true
                case .removed: body.append([45] + l.text); oc += 1; changed = true
                }
                if l.noNewline { body.append(nl) }
            }
            guard changed else { continue }
            // Lines before this hunk in the old file; the new side is shifted by the net change of the hunks kept before it.
            let before = h.oldCount == 0 ? h.oldStart : h.oldStart - 1
            let newBefore = before + delta
            out.append(Array("@@ -\(h.oldStart),\(oc) +\(nc == 0 ? newBefore : newBefore + 1),\(nc) @@".utf8) + h.tail)
            out += body
            delta += nc - oc
            any = true
        }
        guard any else { return nil }
        var data = Data()
        for l in out { data.append(contentsOf: l); data.append(10) }
        return data
    }
}

nonisolated struct ChangesPartialError: LocalizedError {
    let path: String
    var errorDescription: String? {
        String(localized: "“\(path)” changed since you selected lines. Review the selection before committing.", comment: "Error when a file's diff no longer matches the lines the user un-ticked; file path")
    }
}

nonisolated extension GitClient {
    private static let literalEnv = ["GIT_LITERAL_PATHSPECS": "1"]

    /// Raw bytes of the diff shown (and patched from) in the Changes tab: working tree vs HEAD, or an untracked file as all-added.
    func changesFileDiffData(_ f: FileChange, hasHead: Bool) async throws -> Data {
        if f.isUntracked {
            return try await runRaw(["diff", "--no-index", "--no-ext-diff", "--no-textconv", "--", "/dev/null", f.path], env: Self.literalEnv).stdout   // exit 1 = differs
        }
        let args = ["diff", hasHead ? "HEAD" : "--cached", "-M", "--no-ext-diff", "--no-textconv", "--"] + [f.path] + (f.oldPath.map { [$0] } ?? [])
        let r = try await runRaw(args, env: Self.literalEnv)
        guard r.status == 0 else { throw GitError(args: args, status: r.status, message: r.err.trimmingCharacters(in: .whitespacesAndNewlines)) }
        return r.stdout
    }

    /// Applies a patch to the index only (`--recount` tolerates our recomputed counts); the working tree is untouched.
    func changesApplyToIndex(_ patch: Data) async throws {
        try await run(["apply", "--cached", "--recount", "--whitespace=nowarn", "-"], stdin: patch)
    }

    /// Reverse-applies a patch to the working tree (discards those changes).
    func changesReverseApplyToWorktree(_ patch: Data) async throws {
        try await run(["apply", "-R", "--recount", "--whitespace=nowarn", "-"], stdin: patch)
    }

    /// Resets the index and stages `paths` whole plus each partial file's ticked changes. Un-ticked keys that can't be found in the
    /// fresh diff, or a diff that is no longer line-selectable, abort with the index restored to what it was before.
    /// Returns the tree of the previous index so the caller can restore it if the commit itself fails.
    func changesStageSelection(paths: [String], partials: [(file: FileChange, unselected: Set<FilePatch.Key>)], hasHead: Bool) async throws -> String? {
        let snapshot = try? await run("write-tree").trimmingCharacters(in: .whitespacesAndNewlines)
        if snapshot == nil && !partials.isEmpty { throw GitError(args: ["write-tree"], status: 1, message: String(localized: "Could not snapshot the index.", comment: "Error")) }
        do {
            try await unstageAll()
            try await stage(paths)
            for (f, keys) in partials {
                guard let p = FilePatch.parse(try await changesFileDiffData(f, hasHead: hasHead)) else { throw ChangesPartialError(path: f.path) }
                let (off, missing) = p.resolve(keys)
                guard missing.isEmpty, !off.isEmpty else { throw ChangesPartialError(path: f.path) }
                if let patch = p.patch(unselected: off) { try await changesApplyToIndex(patch) }
            }
        } catch {
            if let snapshot { _ = try? await run("read-tree", snapshot) }
            throw error
        }
        return snapshot
    }

    func changesRestoreIndex(_ tree: String?) async { if let tree { _ = try? await run("read-tree", tree) } }
}
