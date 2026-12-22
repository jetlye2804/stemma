// Submodule + subtree check on throwaway repos in the temp dir (remotes are local repos). Run:
//   swiftc -o /tmp/submodulecheck Stemma/Core/{Shell,Git,GitModels,GitOps,GH}.swift Stemma/Features/Submodules/SubmoduleGit.swift Tests/SubmoduleCheck/main.swift && /tmp/submodulecheck
import Foundation

nonisolated(unsafe) var failures = 0
func check(_ c: Bool, _ msg: String, line: Int = #line) { if !c { print("FAIL line \(line): \(msg)"); failures += 1 } }

// git refuses local-path submodule URLs by default; allow them for this process only (inherited by the git children).
setenv("GIT_CONFIG_COUNT", "1", 1); setenv("GIT_CONFIG_KEY_0", "protocol.file.allow", 1); setenv("GIT_CONFIG_VALUE_0", "always", 1)

let root = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("submodulecheck-\(UUID().uuidString)").resolvingSymlinksInPath()
try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
defer { try? FileManager.default.removeItem(at: root) }

func makeRepo(_ name: String, file: String) async throws -> GitClient {
    let dir = root.appendingPathComponent(name)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    let g = GitClient(dir)
    try await g.run("init", "-q", "-b", "main")
    try await g.run("config", "user.name", "T"); try await g.run("config", "user.email", "t@example.com")
    try Data("one\n".utf8).write(to: dir.appendingPathComponent(file))
    try await g.run("add", "-A"); try await g.run("commit", "-q", "-m", "\(name) 1")
    return g
}
func commit(_ g: GitClient, _ file: String, _ text: String, _ msg: String) async throws {
    try Data(text.utf8).write(to: g.directory.appendingPathComponent(file))
    try await g.run("add", "-A"); try await g.run("commit", "-q", "-m", msg)
}
func exists(_ g: GitClient, _ path: String) -> Bool { FileManager.default.fileExists(atPath: g.directory.appendingPathComponent(path).path) }

// Parsers.
check(GitClient.parseSubmoduleStatus(" aaa1 libs/a b (v1.0-2-gaaa1)\n-bbb2 libs/new\n+ccc3 c (heads/main)\nUddd4 d\n") == [
    Submodule(path: "libs/a b", sha: "aaa1", state: .current), Submodule(path: "libs/new", sha: "bbb2", state: .uninitialized),
    Submodule(path: "c", sha: "ccc3", state: .modified), Submodule(path: "d", sha: "ddd4", state: .conflicted)], "submodule status parser")
check(GitClient.parseSubtrees("stemma-subtree.vendor/b.lib.url\nhttps://x/y.git\0stemma-subtree.vendor/b.lib.ref\nmain\0stemma-subtree.vendor/b.lib.squash\ntrue\0stemma-subtree.a.url\nu\0")
      == [Subtree(prefix: "a", url: "u", ref: "", squash: false), Subtree(prefix: "vendor/b.lib", url: "https://x/y.git", ref: "main", squash: true)], "subtree config parser")

// Submodules: add, clone (uninitialized), update, modified, remove, add again.
do {
    let lib = try await makeRepo("lib", file: "lib.txt")
    let app = try await makeRepo("app", file: "app.txt")
    check(await app.submodules().isEmpty, "no submodules yet")
    try await app.submoduleAdd(url: lib.directory.path, path: "libs/lib")
    try await app.run("commit", "-q", "-m", "add submodule")
    var subs = await app.submodules()
    check(subs.count == 1 && subs[0].path == "libs/lib" && subs[0].state == .current, "added: \(subs)")

    let clone = GitClient(root.appendingPathComponent("clone"))
    try await GitClient(root).run("clone", "-q", app.directory.path, "clone")
    check(await clone.submodules().map(\.state) == [.uninitialized], "fresh clone: not initialized")
    try await clone.submoduleUpdate()
    check(await clone.submodules().map(\.state) == [.current] && exists(clone, "libs/lib/lib.txt"), "update initializes and checks out")

    try await commit(lib, "lib.txt", "two\n", "lib 2")
    let inner = GitClient(app.directory.appendingPathComponent("libs/lib"))
    try await inner.run("pull", "-q")
    subs = await app.submodules()
    check(subs.map(\.state) == [.modified], "submodule moved to another commit: \(subs)")
    try await app.submoduleUpdate("libs/lib")
    check(await app.submodules().map(\.state) == [.current], "update returns to the recorded commit")

    try await app.submoduleRemove(path: "libs/lib")
    check(await app.submodules().isEmpty && !exists(app, "libs/lib"), "removed")
    check(!exists(app, ".git/modules/libs/lib"), "its clone under .git/modules is gone")
    try await app.run("commit", "-q", "-m", "remove submodule")
    try await app.submoduleAdd(url: lib.directory.path, path: "libs/lib")
    check(await app.submodules().count == 1, "can be added again at the same path")
}

// Subtrees: add (squash), pull, push to a bare repo, track / untrack.
do {
    let lib = try await makeRepo("treelib", file: "lib.txt")
    let app = try await makeRepo("treeapp", file: "app.txt")
    let s = Subtree(prefix: "vendor/lib", url: lib.directory.path, ref: "main", squash: true)
    check(await app.subtrees().isEmpty, "no subtrees yet")
    try await app.subtreeAdd(s)
    check(exists(app, "vendor/lib/lib.txt"), "subtree files imported")
    check(await app.subtrees() == [s], "remembered: \(await app.subtrees())")

    try await commit(lib, "lib.txt", "two\n", "lib 2")
    try await app.subtreePull(s)
    check(try String(contentsOf: app.directory.appendingPathComponent("vendor/lib/lib.txt"), encoding: .utf8) == "two\n", "pull brings the new commit")
    let state = await app.operationState(), dirty = try await app.status().files
    check(state == .none && dirty.isEmpty, "clean after pull")

    try await GitClient(root).run("init", "-q", "--bare", "pushed.git")
    try await commit(app, "vendor/lib/local.txt", "from app\n", "change inside the subtree")
    let target = Subtree(prefix: "vendor/lib", url: root.appendingPathComponent("pushed.git").path, ref: "main", squash: true)
    try await app.subtreePush(target)
    let pushed = try await GitClient(root.appendingPathComponent("pushed.git")).run("ls-tree", "--name-only", "main")
    check(pushed.split(separator: "\n").sorted() == ["lib.txt", "local.txt"], "push sends the subtree's own files: \(pushed)")

    try await app.subtreeUntrack(prefix: "vendor/lib")
    check(await app.subtrees().isEmpty && exists(app, "vendor/lib/lib.txt"), "untrack forgets it but keeps the files")
}

print(failures == 0 ? "SubmoduleCheck OK" : "SubmoduleCheck FAILED (\(failures) failures)")
exit(failures == 0 ? 0 : 1)
