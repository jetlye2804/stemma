// Merge editor model check on throwaway repos in the temp dir. Run:
//   swiftc -o /tmp/mergecheck Stemma/Core/{Shell,Git,GitModels,GitOps,GH}.swift Stemma/Features/Branches/BranchMergeDoc.swift Tests/MergeEditorCheck/main.swift && /tmp/mergecheck
import Foundation

nonisolated(unsafe) var failures = 0
func check(_ c: Bool, _ msg: String, line: Int = #line) { if !c { print("FAIL line \(line): \(msg)"); failures += 1 } }

let root = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("mergecheck-\(UUID().uuidString)")
try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
defer { try? FileManager.default.removeItem(at: root) }

func put(_ g: GitClient, _ name: String, _ data: Data) { try! data.write(to: g.directory.appendingPathComponent(name)) }
func put(_ g: GitClient, _ name: String, _ s: String) { put(g, name, Data(s.utf8)) }
func commit(_ g: GitClient, _ msg: String) async throws { try await g.run("add", "-A"); try await g.run("commit", "-q", "-m", msg) }

/// main and `side` both change line 2 and line 8 of a.txt (two conflicts), both add new.txt, both change bin.dat,
/// main deletes gone.txt while side edits it.
func makeRepo(_ name: String) async throws -> GitClient {
    let dir = root.appendingPathComponent(name)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    let g = GitClient(dir)
    try await g.run("init", "-q", "-b", "main")
    try await g.run("config", "user.name", "T"); try await g.run("config", "user.email", "t@example.com")
    let lines = (1...9).map { "line \($0)" }
    func file(_ two: String, _ eight: String) -> String { var l = lines; l[1] = two; l[7] = eight; return l.joined(separator: "\n") + "\n" }
    put(g, "a.txt", file("line 2", "line 8")); put(g, "gone.txt", "x\n"); put(g, "bin.dat", Data([0, 1, 2, 0]))
    try await commit(g, "base")
    try await g.run("checkout", "-q", "-b", "side")
    put(g, "a.txt", file("side 2", "side 8")); put(g, "new.txt", "from side\n"); put(g, "gone.txt", "x\ny\n"); put(g, "bin.dat", Data([0, 9, 9, 0]))
    try await commit(g, "side")
    try await g.run("checkout", "-q", "main")
    put(g, "a.txt", file("main 2", "main 8")); put(g, "new.txt", "from main\n"); put(g, "bin.dat", Data([0, 7, 7, 0]))
    try FileManager.default.removeItem(at: dir.appendingPathComponent("gone.txt"))
    try await commit(g, "main")
    return g
}

// 1. Merge: current = main (ours), incoming = side.
do {
    let g = try await makeRepo("merge")
    _ = try? await g.run("merge", "side")
    check(await g.operationState() == .merge, "merge stopped on conflicts")
    guard let text = try await g.branchMergeText(path: "a.txt", oursIsCurrent: true) else { check(false, "a.txt merge text"); exit(1) }
    let segs = MergeDoc.parse(text)
    check(segs.count == 5, "text, conflict, text, conflict, text: \(segs)")
    check(segs[0] == .text("line 1\n"), "leading text: \(segs[0])")
    check(segs[1] == .conflict(current: "main 2\n", base: "line 2\n", incoming: "side 2\n"), "first conflict: \(segs[1])")
    check(segs[3] == .conflict(current: "main 8\n", base: "line 8\n", incoming: "side 8\n"), "second conflict: \(segs[3])")
    check(segs[4] == .text("line 9\n"), "trailing text: \(segs[4])")
    // Rebuilding the result with "current" for the first and "incoming" for the second conflict.
    let result = segs.map { s -> String in
        switch s { case .text(let t): t; case .conflict(let c, _, let i): c.hasPrefix("main 2") ? c : i }
    }.joined()
    check(result == "line 1\nmain 2\nline 3\nline 4\nline 5\nline 6\nline 7\nside 8\nline 9\n", "resolved text: \(result)")
    check(MergeDoc.unresolved(in: result) == 0 && MergeDoc.unresolved(in: MergeDoc.markerBlock(current: "a", incoming: "b\n") + result) == 1, "unresolved count")
    // Added on both sides: no base.
    let added = MergeDoc.parse(try await g.branchMergeText(path: "new.txt", oursIsCurrent: true) ?? "")
    check(added == [.conflict(current: "from main\n", base: "", incoming: "from side\n")], "add/add: \(added)")
    check(try await g.branchMergeText(path: "gone.txt", oursIsCurrent: true) == nil, "deleted on one side: not editable")
    check(try await g.branchMergeText(path: "bin.dat", oursIsCurrent: true) == nil, "binary: not editable")
}

// 2. Rebase of side onto main: git's "ours" is main, but the current branch (being replayed) is side.
do {
    let g = try await makeRepo("rebase")
    try await g.run("checkout", "-q", "side")
    _ = try? await g.run("rebase", "main")
    check(await g.operationState() == .rebase, "rebase stopped on conflicts")
    let segs = MergeDoc.parse(try await g.branchMergeText(path: "a.txt", oursIsCurrent: false) ?? "")
    check(segs.count == 5 && segs[1] == .conflict(current: "side 2\n", base: "line 2\n", incoming: "main 2\n"), "sides swapped for rebase: \(segs)")
}

// 3. CRLF content and text that merely looks like a separator.
do {
    let t = "a\r\n<<<<<<< current\r\nx\r\n||||||| base\r\n=======\r\ny\r\n=======\r\n>>>>>>> incoming\r\nb"
    check(MergeDoc.parse(t) == [.text("a\r\n"), .conflict(current: "x\r\n", base: "", incoming: "y\r\n=======\r\n"), .text("b")], "CRLF: \(MergeDoc.parse(t))")
}

print(failures == 0 ? "MergeEditorCheck OK" : "MergeEditorCheck FAILED (\(failures) failures)")
exit(failures == 0 ? 0 : 1)
