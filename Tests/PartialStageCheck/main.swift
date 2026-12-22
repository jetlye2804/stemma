// Partial (line-level) staging check on throwaway repos in /tmp. Run:
//   swiftc -o /tmp/partialcheck Stemma/Core/{Shell,Git,GitModels,GitOps}.swift Stemma/Features/Changes/{ChangesPatch,ChangesGit}.swift Tests/PartialStageCheck/main.swift && /tmp/partialcheck
import Foundation

nonisolated(unsafe) var failures = 0
nonisolated(unsafe) var cases = 0
func check(_ c: Bool, _ msg: String, line: Int = #line) { if !c { print("FAIL line \(line): \(msg)"); failures += 1 } }

let root = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("partialcheck-\(UUID().uuidString)")
try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
defer { try? FileManager.default.removeItem(at: root) }

func hex(_ b: [UInt8]) -> String { b.map { String(format: "%02x", $0) }.joined() }
/// +/- lines of a diff as sorted hex strings of "<sign><exact bytes>" (ignores file headers and "\ No newline" markers).
func changes(_ diff: Data) -> [String] {
    var inBody = false, out: [String] = []
    for l in diff.split(separator: 10, omittingEmptySubsequences: false).map({ [UInt8]($0) }) {
        if l.starts(with: Array("diff --git".utf8)) { inBody = false }
        if l.starts(with: [64, 64]) { inBody = true; continue }
        if inBody, l.first == 43 || l.first == 45 { out.append(hex(l)) }
    }
    return out.sorted()
}
func flat(_ p: FilePatch) -> [FilePatch.Line] { p.hunks.flatMap { $0.lines.filter { $0.kind != .context } } }
func sign(_ l: FilePatch.Line) -> String { hex([l.kind == .added ? 43 : 45] + l.text) }
func raw(_ g: GitClient, _ args: [String]) async throws -> Data { try await g.runRaw(args).stdout }

func makeRepo(_ name: String) async throws -> (GitClient, URL) {
    let dir = root.appendingPathComponent(name)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    let g = GitClient(dir)
    try await g.run("init", "-q", "-b", "main")
    try await g.run("config", "user.name", "T"); try await g.run("config", "user.email", "t@example.com")
    try await g.run("config", "core.autocrlf", "false")
    return (g, dir)
}
func put(_ dir: URL, _ name: String, _ s: String) { try! Data(s.utf8).write(to: dir.appendingPathComponent(name)) }
func putBytes(_ dir: URL, _ name: String, _ b: [UInt8]) { try! Data(b).write(to: dir.appendingPathComponent(name)) }
func bytes(_ dir: URL, _ name: String) -> Data { try! Data(contentsOf: dir.appendingPathComponent(name)) }
func fileChange(_ file: String, untracked: Bool) -> FileChange { FileChange(path: file, oldPath: nil, index: ".", worktree: untracked ? "?" : "M", isUntracked: untracked) }

/// Stages the selection through the app's own entry point; asserts index / worktree diffs (byte-exact) and an untouched working file.
func stageCase(_ label: String, _ g: GitClient, _ dir: URL, file: String, untracked: Bool, unselected rawUnselected: Set<Int>) async throws {
    cases += 1
    let before = bytes(dir, file)
    let fc = fileChange(file, untracked: untracked)
    guard let p = FilePatch.parse(try await g.changesFileDiffData(fc, hasHead: true)) else { return check(false, "\(label): parse") }
    var unselected = rawUnselected
    p.normalizeTies(&unselected)   // the UI never produces a split tie group
    let lines = flat(p)
    let sel = lines.indices.filter { !unselected.contains($0) }.map { sign(lines[$0]) }.sorted()
    let unsel = lines.indices.filter { unselected.contains($0) }.map { sign(lines[$0]) }.sorted()
    if untracked { try await g.unstageAll(); try await g.run("rm", "--cached", "-q", "--ignore-unmatch", file) }
    let keys = Set(p.keys.indices.filter { unselected.contains($0) }.map { p.keys[$0] })
    if keys.isEmpty {
        try await g.unstageAll()
        if let patch = p.patch(unselected: []) { do { try await g.changesApplyToIndex(patch) } catch { return check(false, "\(label): apply failed: \(error)") } }
    } else if p.patch(unselected: unselected) == nil {
        try await g.unstageAll(); check(sel.isEmpty, "\(label): nil patch but selection non-empty")
    } else {
        do { _ = try await g.changesStageSelection(paths: [], partials: [(fc, keys)], hasHead: true) } catch { return check(false, "\(label): stage failed: \(error)") }
    }
    let cached = changes(try await raw(g, ["diff", "--cached", "--", file]))
    let work = changes(try await raw(g, ["diff", "--", file]))
    check(cached == sel, "\(label): cached \(cached) != selected \(sel)")
    if !(untracked && sel.isEmpty) { check(work == unsel, "\(label): worktree diff \(work) != unselected \(unsel)") }
    check(bytes(dir, file) == before, "\(label): working file changed")
}

/// Discards the selected lines from the working tree; the unselected changes must remain byte-exact, selected ones vanish.
/// `mayRefuse`: git may reject the patch (then the file must be untouched).
func discardCase(_ label: String, _ g: GitClient, _ dir: URL, file: String, unselected: Set<Int>, mayRefuse: Bool = false) async throws {
    cases += 1
    guard let p = FilePatch.parse(try await g.changesFileDiffData(fileChange(file, untracked: false), hasHead: true)) else { return check(false, "\(label): parse") }
    let lines = flat(p)
    let keep = lines.indices.filter { unselected.contains($0) }.map { sign(lines[$0]) }.sorted()
    let saved = bytes(dir, file)
    try await g.unstageAll()
    if p.hasNoNewline { check(p.patch(unselected: unselected, mode: .discard) == nil, "\(label): discard must be refused for no-newline diffs"); return }
    if let patch = p.patch(unselected: unselected, mode: .discard) {
        do { try await g.changesReverseApplyToWorktree(patch) } catch {
            check(mayRefuse && bytes(dir, file) == saved, "\(label): reverse apply failed: \(error)")
            return
        }
    }
    check(changes(try await raw(g, ["diff", "HEAD", "--", file])) == keep, "\(label): remaining changes after discard")
    check(try await g.run("diff", "--cached", "--", file).isEmpty, "\(label): index touched by discard")
    try Data(saved).write(to: dir.appendingPathComponent(file))   // restore for next case
}

func containsSeq(_ d: Data, _ s: [UInt8]) -> Bool { d.range(of: Data(s)) != nil }

struct RNG: RandomNumberGenerator { var s: UInt64; mutating func next() -> UInt64 { s = s &* 6364136223846793005 &+ 1442695040888963407; return s >> 11 | s << 53 } }

// --- Multi-hunk file: adds, removes, mixed, at file start and end -----------------------------------------------
for (tag, eol) in [("LF", "\n"), ("CRLF", "\r\n")] {
    let (g, dir) = try await makeRepo("multi-\(tag)")
    let base = (1...40).map { String(format: "line%02d", $0) }
    put(dir, "f.txt", base.joined(separator: eol) + eol)
    try await g.run("add", "-A"); try await g.run("commit", "-q", "-m", "base")
    var new = base
    new.remove(at: 1)                                  // remove line02 (near start)
    new.insert("NEWTOP", at: 0)                        // add at file start
    new[new.firstIndex(of: "line10")!] = "ten"         // mixed (-/+)
    new.insert(contentsOf: ["after15a", "after15b"], at: new.firstIndex(of: "line16")!)
    new.removeAll { $0 == "line20" || $0 == "line21" } // removals
    new[new.firstIndex(of: "line30")!] = "thirty"
    new.append("TAIL")                                 // add at file end
    put(dir, "f.txt", new.joined(separator: eol) + eol)
    let p = FilePatch.parse(try await g.changesFileDiffData(fileChange("f.txt", untracked: false), hasHead: true))!
    let n = p.changeCount
    check(p.hunks.count >= 4 && n >= 10, "\(tag): fixture has several hunks (\(p.hunks.count) hunks, \(n) changes)")
    try await stageCase("\(tag) all selected", g, dir, file: "f.txt", untracked: false, unselected: [])
    check(p.patch(unselected: Set(0..<n)) == nil, "\(tag): all unselected -> no patch")
    try await stageCase("\(tag) all unselected", g, dir, file: "f.txt", untracked: false, unselected: Set(0..<n))
    for (i, r) in p.hunkRanges.enumerated() {
        try await stageCase("\(tag) hunk \(i) unselected", g, dir, file: "f.txt", untracked: false, unselected: Set(r))
        try await stageCase("\(tag) only hunk \(i)", g, dir, file: "f.txt", untracked: false, unselected: Set(0..<n).subtracting(r))
    }
    let keys = p.keys
    let mid = keys.firstIndex { $0.text == Array("after15b".utf8) + (eol == "\r\n" ? [13] : []) }!
    try await stageCase("\(tag) single middle line unselected", g, dir, file: "f.txt", untracked: false, unselected: [mid])
    try await stageCase("\(tag) only single middle line", g, dir, file: "f.txt", untracked: false, unselected: Set(0..<n).subtracting([mid]))
    let rm = keys.firstIndex { !$0.added && String(decoding: $0.text, as: UTF8.self).hasPrefix("line20") }!
    try await stageCase("\(tag) removed line unselected", g, dir, file: "f.txt", untracked: false, unselected: [rm])
    try await stageCase("\(tag) only removed line", g, dir, file: "f.txt", untracked: false, unselected: Set(0..<n).subtracting([rm]))
    var rng = RNG(s: 42)
    for k in 0..<100 {
        let u = Set((0..<n).filter { _ in Bool.random(using: &rng) })
        try await stageCase("\(tag) random#\(k)", g, dir, file: "f.txt", untracked: false, unselected: u)
    }
    for k in 0..<30 {
        let u = Set((0..<n).filter { _ in Bool.random(using: &rng) })
        try await discardCase("\(tag) discard random#\(k)", g, dir, file: "f.txt", unselected: u)
    }
    try await discardCase("\(tag) discard everything", g, dir, file: "f.txt", unselected: [])
}

// --- No trailing newline: exhaustive subsets ------------------------------------------------------------------------
func exhaustive(_ label: String, base: String, new: String, discardMayRefuse: Bool = true) async throws {
    let (g, dir) = try await makeRepo("nonl-\(label)")
    put(dir, "n.txt", base); try await g.run("add", "-A"); try await g.run("commit", "-q", "-m", "base")
    put(dir, "n.txt", new)
    let p = FilePatch.parse(try await g.changesFileDiffData(fileChange("n.txt", untracked: false), hasHead: true))!
    let n = p.changeCount
    for mask in 0..<(1 << n) {
        let u = Set((0..<n).filter { mask >> $0 & 1 == 1 })
        try await stageCase("nonl-\(label) stage mask \(mask)", g, dir, file: "n.txt", untracked: false, unselected: u)
        try await discardCase("nonl-\(label) discard mask \(mask)", g, dir, file: "n.txt", unselected: u, mayRefuse: discardMayRefuse)
    }
}
try await exhaustive("modify-last", base: "a\nb\nc", new: "A\nb\nC")          // both sides lack the final newline
try await exhaustive("append", base: "a\nb", new: "a\nb\nc\nd\n")             // old side only: "\ No newline" before the + lines
try await exhaustive("delete-last", base: "a\nb", new: "a\n")                  // old-side marker on a removal with no + lines
try await exhaustive("add-newline", base: "a\nb", new: "a\nb\n")              // "-b\ No newline" / "+b"
try await exhaustive("remove-newline", base: "a\nb\n", new: "a\nb")           // new-side-only marker
try await exhaustive("append-nonl", base: "a\n", new: "a\nb\nc")              // new-side-only marker on the last added line
do { // tie groups: the no-newline "-" and the lines added after it
    let (g, dir) = try await makeRepo("ties")
    put(dir, "n.txt", "a\nb"); try await g.run("add", "-A"); try await g.run("commit", "-q", "-m", "base")
    put(dir, "n.txt", "a\nb\nc\nd\n")
    let p = FilePatch.parse(try await g.changesFileDiffData(fileChange("n.txt", untracked: false), hasHead: true))!
    check(p.ties == [[0, 1, 2, 3]], "ties: \(p.ties)")
    var u: Set<Int> = [0]; p.normalizeTies(&u); check(u == [0, 1, 2, 3], "tie normalisation")
    cases += 1
}

// --- Non-UTF-8 bytes: Latin-1, invalid UTF-8, lone CR, very long line -------------------------------------------
do {
    let (g, dir) = try await makeRepo("bytes")
    let baseLines: [[UInt8]] = [Array("one".utf8), Array("caf".utf8) + [0xE9], Array("three".utf8), Array("fin".utf8) + [0xFF, 0xFE, 0x80], Array("tail".utf8)]
    putBytes(dir, "b.txt", baseLines.joined(separator: [10]) + [10])
    try await g.run("add", "-A"); try await g.run("commit", "-q", "-m", "base")
    // remove the Latin-1 line, add Latin-1 and invalid UTF-8 lines, lone CR inside a line, change the invalid line
    let newLines: [[UInt8]] = [Array("one".utf8), Array("three".utf8), Array("four ".utf8) + [0xE9], Array("cr".utf8) + [13] + Array("only".utf8) + [13],
                               Array("fin2".utf8) + [0xC3, 0x28, 0xFF], Array("tail".utf8)]
    putBytes(dir, "b.txt", newLines.joined(separator: [10]) + [10])
    let p = FilePatch.parse(try await g.changesFileDiffData(fileChange("b.txt", untracked: false), hasHead: true))!
    let n = p.changeCount
    check(n == 5, "bytes fixture: \(n) changes")
    for mask in 0..<(1 << n) {
        let u = Set((0..<n).filter { mask >> $0 & 1 == 1 })
        try await stageCase("bytes stage mask \(mask)", g, dir, file: "b.txt", untracked: false, unselected: u)
        try await discardCase("bytes discard mask \(mask)", g, dir, file: "b.txt", unselected: u)
    }
    // explicit exact-byte assertions: stage only the added Latin-1 line
    let keys = p.keys
    let four = keys.firstIndex { $0.added && $0.text == Array("four ".utf8) + [0xE9] }!
    try await stageCase("bytes only Latin-1 add", g, dir, file: "b.txt", untracked: false, unselected: Set(0..<n).subtracting([four]))
    let idx = try await raw(g, ["show", ":b.txt"])
    check(containsSeq(idx, Array("four ".utf8) + [0xE9, 10]), "index holds the exact Latin-1 byte")
    check(!containsSeq(idx, [0xEF, 0xBF, 0xBD]), "index must not contain U+FFFD")
    // discard only the removed Latin-1 line: it must come back byte-exact in the working tree
    let cafe = keys.firstIndex { !$0.added && $0.text == Array("caf".utf8) + [0xE9] }!
    let fc = fileChange("b.txt", untracked: false)
    let pp = FilePatch.parse(try await g.changesFileDiffData(fc, hasHead: true))!
    try await g.unstageAll()
    try await g.changesReverseApplyToWorktree(pp.patch(unselected: Set(0..<n).subtracting([cafe]), mode: .discard)!)
    let wt = bytes(dir, "b.txt")
    check(containsSeq(wt, Array("caf".utf8) + [0xE9, 10]), "worktree got the exact Latin-1 line back")
    check(!containsSeq(wt, [0xEF, 0xBF, 0xBD]), "worktree must not contain U+FFFD")
    check(containsSeq(wt, Array("four ".utf8) + [0xE9, 10]) && containsSeq(wt, Array("cr".utf8) + [13] + Array("only".utf8) + [13, 10]), "other lines untouched")
}
do {
    let (g, dir) = try await makeRepo("longline")
    let long = [UInt8](repeating: UInt8(ascii: "x"), count: 2_000_000)
    putBytes(dir, "l.txt", Array("a\n".utf8) + long + [10] + Array("z\n".utf8)); try await g.run("add", "-A"); try await g.run("commit", "-q", "-m", "base")
    putBytes(dir, "l.txt", Array("a\n".utf8) + long + [0xE9, 10] + Array("z\nnew\n".utf8))
    let p = FilePatch.parse(try await g.changesFileDiffData(fileChange("l.txt", untracked: false), hasHead: true))!
    for mask in 0..<(1 << p.changeCount) {
        try await stageCase("longline mask \(mask)", g, dir, file: "l.txt", untracked: false, unselected: Set((0..<p.changeCount).filter { mask >> $0 & 1 == 1 }))
    }
}

// --- New untracked file, partial ----------------------------------------------------------------------------------
do {
    let (g, dir) = try await makeRepo("untracked")
    put(dir, "seed.txt", "x\n"); try await g.run("add", "-A"); try await g.run("commit", "-q", "-m", "base")
    putBytes(dir, "new.txt", (1...12).flatMap { Array("new\($0)".utf8) + ($0 == 7 ? [0xE9] : []) + [10] })
    for (label, u) in [("middle", Set([4, 5])), ("latin1", Set([6])), ("first+last", Set([0, 11])), ("odd", Set(stride(from: 0, to: 12, by: 2))), ("none", Set<Int>()), ("all", Set(0..<12))] {
        try await stageCase("untracked \(label)", g, dir, file: "new.txt", untracked: true, unselected: u)
    }
    // commit the partial selection, then the worktree must still hold every line
    let fc = fileChange("new.txt", untracked: true)
    let p = FilePatch.parse(try await g.changesFileDiffData(fc, hasHead: true))!
    _ = try await g.changesStageSelection(paths: [], partials: [(fc, Set([p.keys[3], p.keys[4]]))], hasHead: true)
    try await g.run("commit", "-q", "-m", "partial new")
    let committed = try await raw(g, ["show", "HEAD:new.txt"])
    check(!containsSeq(committed, Array("new4\n".utf8)) && !containsSeq(committed, Array("new5\n".utf8)) && containsSeq(committed, Array("new6\n".utf8)), "untracked commit content")
    check(containsSeq(committed, Array("new7".utf8) + [0xE9, 10]), "untracked Latin-1 line committed byte-exact")
    check(containsSeq(bytes(dir, "new.txt"), Array("new4\nnew5\n".utf8)), "untracked: worktree lost unselected lines after commit")
    check(changes(try await raw(g, ["diff", "--", "new.txt"])) == [hex(Array("+new4".utf8)), hex(Array("+new5".utf8))].sorted(), "untracked: remaining changes after commit")
    cases += 1
}

// --- File changed between selecting and committing ------------------------------------------------------------------
do {
    let (g, dir) = try await makeRepo("stale")
    let base = (1...30).map { "line\($0)" }
    put(dir, "s.txt", base.joined(separator: "\n") + "\n"); try await g.run("add", "-A"); try await g.run("commit", "-q", "-m", "base")
    var new = base; new.insert("ADD-A", at: 3); new.insert("ADD-B", at: 20)
    put(dir, "s.txt", new.joined(separator: "\n") + "\n")
    let fc = fileChange("s.txt", untracked: false)
    let p = FilePatch.parse(try await g.changesFileDiffData(fc, hasHead: true))!
    let keys = p.keys
    let unticked = Set([keys.firstIndex { String(decoding: $0.text, as: UTF8.self) == "ADD-B" }!].map { keys[$0] })
    // (a) lines added ABOVE the unticked one (numbers shift): still found, still excluded
    var shifted = new; shifted.insert("EXTRA", at: 0); shifted.insert("EXTRA2", at: 1)
    put(dir, "s.txt", shifted.joined(separator: "\n") + "\n")
    _ = try await g.changesStageSelection(paths: [], partials: [(fc, unticked)], hasHead: true)
    let cached = String(decoding: try await raw(g, ["diff", "--cached", "--", "s.txt"]), as: UTF8.self)
    check(cached.contains("+ADD-A") && cached.contains("+EXTRA") && !cached.contains("ADD-B"), "shifted lines: unticked line must stay out of the index")
    cases += 1
    // (b) the unticked line itself was edited: abort, index untouched, nothing staged
    try await g.unstageAll()
    let treeBefore = try await g.run("write-tree")
    var edited = new; edited[edited.firstIndex(of: "ADD-B")!] = "ADD-B edited"
    put(dir, "s.txt", edited.joined(separator: "\n") + "\n")
    do { _ = try await g.changesStageSelection(paths: [], partials: [(fc, unticked)], hasHead: true); check(false, "edited unticked line must abort") }
    catch is ChangesPartialError {} catch { check(false, "wrong error \(error)") }
    check(try await g.run("write-tree") == treeBefore, "abort must leave the index as it was")
    check(String(decoding: bytes(dir, "s.txt"), as: UTF8.self).contains("ADD-B edited"), "worktree untouched on abort")
    cases += 1
    // (c) the file became non-selectable (deleted): abort instead of staging the whole file
    try FileManager.default.removeItem(at: dir.appendingPathComponent("s.txt"))
    do { _ = try await g.changesStageSelection(paths: [], partials: [(fc, unticked)], hasHead: true); check(false, "deleted file must abort") }
    catch is ChangesPartialError {} catch { check(false, "wrong error \(error)") }
    check(try await g.run("write-tree") == treeBefore, "abort (deleted) must leave the index as it was")
    cases += 1
}

// --- Mid-way failure across two partial files restores the previous index ---------------------------------------------
do {
    let (g, dir) = try await makeRepo("midway")
    for f in ["one.txt", "two.txt", "keep.txt"] { put(dir, f, (1...20).map { "\(f)-\($0)" }.joined(separator: "\n") + "\n") }
    try await g.run("add", "-A"); try await g.run("commit", "-q", "-m", "base")
    for f in ["one.txt", "two.txt", "keep.txt"] { put(dir, f, "TOP-\(f)\n" + (1...20).map { "\(f)-\($0)" }.joined(separator: "\n") + "\nEND-\(f)\n") }
    try await g.run("add", "keep.txt")   // the user's earlier staging
    let treeBefore = try await g.run("write-tree")
    let worktree = ["one.txt", "two.txt", "keep.txt"].map { bytes(dir, $0) }
    func keysFor(_ f: String, _ text: String) async throws -> Set<FilePatch.Key> {
        let p = FilePatch.parse(try await g.changesFileDiffData(fileChange(f, untracked: false), hasHead: true))!
        return Set(p.keys.filter { String(decoding: $0.text, as: UTF8.self) == text })
    }
    let k1 = try await keysFor("one.txt", "END-one.txt"), k2 = try await keysFor("two.txt", "END-two.txt")
    // two.txt changes after selection: its apply fails after one.txt was already applied
    put(dir, "two.txt", String(decoding: bytes(dir, "two.txt"), as: UTF8.self).replacingOccurrences(of: "END-two.txt", with: "END-two.txt!"))
    let worktree2 = ["one.txt", "two.txt", "keep.txt"].map { bytes(dir, $0) }
    do { _ = try await g.changesStageSelection(paths: [], partials: [(fileChange("one.txt", untracked: false), k1), (fileChange("two.txt", untracked: false), k2)], hasHead: true)
         check(false, "second file changed: must throw") } catch is ChangesPartialError {} catch { check(false, "wrong error \(error)") }
    check(try await g.run("write-tree") == treeBefore, "index (incl. earlier staging of keep.txt) restored after mid-way failure")
    check(["one.txt", "two.txt", "keep.txt"].map({ bytes(dir, $0) }) == worktree2 && worktree.count == 3, "worktree unchanged after failure")
    check(try await g.run("diff", "--cached", "--name-only").trimmingCharacters(in: .whitespacesAndNewlines) == "keep.txt", "only keep.txt staged")
    cases += 1
}

// --- Non-selectable diffs ------------------------------------------------------------------------------------------
do {
    let (g, dir) = try await makeRepo("nosel")
    put(dir, "a.txt", "1\n2\n3\n"); try await g.run("add", "-A"); try await g.run("commit", "-q", "-m", "base")
    try await g.run("mv", "a.txt", "b.txt"); put(dir, "b.txt", "1\n2\n3\n4\n")
    try await g.run("add", "-A")
    check(FilePatch.parse(try await raw(g, ["diff", "HEAD", "-M", "--", "b.txt", "a.txt"])) == nil, "rename must not be line-selectable")
    try await g.run("rm", "-q", "-f", "b.txt")
    check(FilePatch.parse(try await raw(g, ["diff", "HEAD", "-M", "--", "b.txt", "a.txt"])) == nil, "deletion must not be line-selectable")
    put(dir, "m.sh", "x\n"); try await g.run("add", "m.sh"); try await g.run("commit", "-q", "-m", "m")
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: dir.appendingPathComponent("m.sh").path); put(dir, "m.sh", "x\ny\n")
    check(FilePatch.parse(try await raw(g, ["diff", "HEAD", "--", "m.sh"])) == nil, "mode change must not be line-selectable")
    cases += 1
}

print(failures == 0 ? "PartialStageCheck OK (\(cases) cases)" : "PartialStageCheck FAILED (\(failures) failures)")
exit(failures == 0 ? 0 : 1)
