import Foundation

/// A conflicted file as a list of plain and conflicting pieces (covered by Tests/MergeEditorCheck).
nonisolated enum MergeDoc {
    enum Segment: Equatable, Sendable {
        case text(String)
        case conflict(current: String, base: String, incoming: String)
    }

    // Marker lines exactly as `branchMergeText` asks git to write them.
    // ponytail: a file whose own content has one of these exact lines inside a conflict is misparsed; pick rarer labels if it ever happens.
    static let currentMarker = "<<<<<<< current", baseMarker = "||||||| base", separator = "=======", incomingMarker = ">>>>>>> incoming"

    static func parse(_ merged: String) -> [Segment] {
        enum Part { case text, current, base, incoming }
        var out: [Segment] = [], part = Part.text
        var text = "", current = "", base = "", incoming = ""
        // components(separatedBy:), not split: Swift treats "\r\n" as one Character, so a "\n" search misses CRLF line ends.
        let pieces = merged.components(separatedBy: "\n")
        for (i, piece) in pieces.enumerated() {
            let last = i == pieces.count - 1
            if last && piece.isEmpty { break }
            let line = last ? piece : piece + "\n"
            let bare = piece.hasSuffix("\r") ? String(piece.dropLast()) : piece
            switch (part, bare) {
            case (.text, currentMarker):
                if !text.isEmpty { out.append(.text(text)); text = "" }
                part = .current
            case (.current, baseMarker): part = .base
            case (.base, separator): part = .incoming
            case (.incoming, incomingMarker):
                out.append(.conflict(current: current, base: base, incoming: incoming))
                current = ""; base = ""; incoming = ""; part = .text
            case (.text, _): text += line
            case (.current, _): current += line
            case (.base, _): base += line
            case (.incoming, _): incoming += line
            }
        }
        if !text.isEmpty { out.append(.text(text)) }
        return out
    }

    /// An unresolved conflict as it appears in the result text (the usual two-sided marker block).
    static func markerBlock(current: String, incoming: String) -> String {
        func line(_ s: String) -> String { s.isEmpty || s.utf8.last == 10 ? s : s + "\n" }
        return currentMarker + "\n" + line(current) + separator + "\n" + line(incoming) + incomingMarker + "\n"
    }

    /// Number of conflicts still left as marker blocks in `text`.
    static func unresolved(in text: String) -> Int {
        text.components(separatedBy: "\n").filter { $0 == currentMarker || $0 == currentMarker + "\r" }.count
    }
}

nonisolated extension GitClient {
    /// The 3-way merge of a conflicted file redone from the index stages, with base sections (diff3) and fixed marker labels.
    /// `oursIsCurrent` is false during a rebase, where git's "ours" is the branch being rebased onto.
    /// Nil when the editor can't handle the file: one side deleted it, it is binary, or it is not UTF-8.
    func branchMergeText(path: String, oursIsCurrent: Bool) async throws -> String? {
        var stage: [String: String] = [:]   // "1" base, "2" ours, "3" theirs -> blob id
        for line in try await run("ls-files", "-u", "--", path).split(separator: "\n") {
            let f = line.split(separator: "\t", maxSplits: 1)[0].split(separator: " ")
            if f.count == 3 { stage[String(f[2])] = String(f[1]) }
        }
        guard let ours = stage["2"], let theirs = stage["3"] else { return nil }
        let base: String
        if let b = stage["1"] { base = b } else {   // added on both sides: merge against an empty file
            base = try await run(["hash-object", "-w", "--stdin"], stdin: Data()).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        let r = try await runRaw(["merge-file", "-p", "--diff3", "--marker-size=7", "-L", "current", "-L", "base", "-L", "incoming",
                                  "--object-id", oursIsCurrent ? ours : theirs, base, oursIsCurrent ? theirs : ours])
        guard r.status >= 0, r.status < 128 else { return nil }   // 255: binary / error; otherwise the number of conflicts
        return String(data: r.stdout, encoding: .utf8)
    }
}
