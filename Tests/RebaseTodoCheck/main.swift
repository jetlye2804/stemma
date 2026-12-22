// Interactive rebase check on a throwaway repo in the temp dir. Run:
//   swiftc -o /tmp/rebasecheck Stemma/Core/{Shell,Git,GitModels,GitOps,GH}.swift Stemma/Features/Branches/BranchRebaseTodo.swift Tests/RebaseTodoCheck/main.swift && /tmp/rebasecheck
import Foundation

nonisolated(unsafe) var failures = 0
func check(_ c: Bool, _ msg: String, line: Int = #line) { if !c { print("FAIL line \(line): \(msg)"); failures += 1 } }

// A quote in the path exercises the shell quoting of GIT_SEQUENCE_EDITOR and the exec lines.
let root = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("rebase'check-\(UUID().uuidString)")
try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
defer { try? FileManager.default.removeItem(at: root) }

/// Repo with commits c1...c5, each adding its own file; c3 has a body.
func makeRepo(_ name: String) async throws -> GitClient {
    let dir = root.appendingPathComponent(name)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    let g = GitClient(dir)
    try await g.run("init", "-q", "-b", "main")
    try await g.run("config", "user.name", "T"); try await g.run("config", "user.email", "t@example.com")
    for i in 1...5 {
        try Data("\(i)\n".utf8).write(to: dir.appendingPathComponent("f\(i).txt"))
        try await g.run("add", "-A")
        try await g.run("commit", "-q", "-m", i == 3 ? "c3\n\nbody of c3" : "c\(i)")
    }
    return g
}
func subjects(_ g: GitClient) async throws -> [String] {
    try await g.run("log", "--reverse", "--format=%s").split(separator: "\n").map(String.init)
}
func sha(_ g: GitClient, _ rev: String) async throws -> String { try await g.run("rev-parse", rev).trimmingCharacters(in: .whitespacesAndNewlines) }

// 1. Reorder + reword + squash + fixup + drop in one run, starting above the root commit.
do {
    let g = try await makeRepo("mixed")
    let base = try await sha(g, "HEAD~4")                      // c1
    var s = try await g.branchRebaseSteps(base: base)          // c2 c3 c4 c5
    check(s.map(\.subject) == ["c2", "c3", "c4", "c5"], "steps oldest first: \(s.map(\.subject))")
    check(s[1].message == "c3\n\nbody of c3", "full message kept: \(s[1].message)")
    let original = s.map(\.sha)
    check(RebaseTodo.problem(s, original: original) == .unchanged, "untouched list is unchanged")
    s.swapAt(0, 1)                                             // c3 c2 c4 c5
    s[0].action = .reword; s[0].subject = "c3 reworded"
    s[1].action = .squash                                      // c2 into c3
    s[2].action = .drop                                        // c4 gone
    s[3].action = .pick
    check(RebaseTodo.problem(s, original: original) == nil, "valid plan")
    try await g.branchRebaseInteractive(base: base, steps: s)
    check(await g.operationState() == .none, "rebase finished")
    check(try await subjects(g) == ["c1", "c3 reworded", "c5"], "history: \(try await subjects(g))")
    let msg = try await g.run("log", "-1", "--format=%B", "HEAD~1")
    check(msg.contains("body of c3") && msg.contains("c2") && !msg.contains("#"), "squash keeps both messages, no comment lines: \(msg)")
    let files = try await g.run("ls-files").split(separator: "\n").map(String.init)
    check(files == ["f1.txt", "f2.txt", "f3.txt", "f5.txt"], "dropped commit's file is gone, squashed one stays: \(files)")
    check(try await g.status().files.isEmpty, "clean worktree")
}

// 2. From the root commit (--root), with a fixup.
do {
    let g = try await makeRepo("root")
    var s = try await g.branchRebaseSteps(base: nil)
    check(s.count == 5, "all five commits")
    s[1].action = .fixup
    try await g.branchRebaseInteractive(base: nil, steps: s)
    check(try await subjects(g) == ["c1", "c3", "c4", "c5"], "fixup into root: \(try await subjects(g))")
    check(try await g.run("log", "-1", "--format=%B", "HEAD~3").trimmingCharacters(in: .whitespacesAndNewlines) == "c1", "fixup drops its message")
}

// 3. Validation.
do {
    let g = try await makeRepo("validate")
    var s = try await g.branchRebaseSteps(base: nil)
    let original = s.map(\.sha)
    s[0].action = .squash
    check(RebaseTodo.problem(s, original: original) == .squashFirst, "squash needs a commit before it")
    s[0].action = .drop; s[1].action = .fixup
    check(RebaseTodo.problem(s, original: original) == .squashFirst, "…also when the ones before are dropped")
    for i in s.indices { s[i].action = .drop }
    check(RebaseTodo.problem(s, original: original) == .allDropped, "all dropped")
    s[0].action = .reword; s[0].subject = "  "
    check(RebaseTodo.problem(s, original: original) == .emptySubject, "empty reword subject")
}

// 4. A conflict stops the rebase; aborting restores the branch.
do {
    let g = try await makeRepo("conflict")
    let dir = g.directory
    try Data("changed\n".utf8).write(to: dir.appendingPathComponent("f2.txt"))
    try await g.run("commit", "-q", "-am", "c6 edits f2")
    let before = try await sha(g, "HEAD")
    let base = try await sha(g, "HEAD~5")
    var s = try await g.branchRebaseSteps(base: base)          // c2 c3 c4 c5 c6
    s.swapAt(0, 4)                                             // c6 before c2: c6's change to f2.txt has nothing to apply to
    do { try await g.branchRebaseInteractive(base: base, steps: s); check(false, "expected a conflict") } catch {}
    check(await g.operationState() == .rebase, "stopped mid-rebase")
    try await g.abortOperation(.rebase)
    check(try await sha(g, "HEAD") == before, "abort restores HEAD")
}

print(failures == 0 ? "RebaseTodoCheck OK" : "RebaseTodoCheck FAILED (\(failures) failures)")
exit(failures == 0 ? 0 : 1)
