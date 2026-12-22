// Fetch + fast-forward check on throwaway repos in the temp dir (the remote is a local bare repo). Run:
//   swiftc -o /tmp/ffcheck Stemma/Core/{Shell,Git,GitModels,GitOps,GH}.swift Stemma/Features/Branches/BranchFastForward.swift Tests/FastForwardCheck/main.swift && /tmp/ffcheck
import Foundation

nonisolated(unsafe) var failures = 0
func check(_ c: Bool, _ msg: String, line: Int = #line) { if !c { print("FAIL line \(line): \(msg)"); failures += 1 } }

let root = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("ffcheck-\(UUID().uuidString)").resolvingSymlinksInPath()
try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
defer { try? FileManager.default.removeItem(at: root) }

func clone(_ name: String) async throws -> GitClient {
    _ = try await GitClient.global(["clone", "-q", root.appendingPathComponent("remote.git").path, name], cwd: root)
    let g = GitClient(root.appendingPathComponent(name))
    try await g.run("config", "user.name", "T"); try await g.run("config", "user.email", "t@example.com")
    return g
}
func commit(_ g: GitClient, _ msg: String) async throws { try await g.run("commit", "-q", "--allow-empty", "-m", msg) }
func sha(_ g: GitClient, _ ref: String) async throws -> String { try await g.run("rev-parse", ref).trimmingCharacters(in: .whitespacesAndNewlines) }

_ = try await GitClient.global(["init", "-q", "--bare", "-b", "main", "remote.git"], cwd: root)
let a = try await clone("a")
try await a.run("checkout", "-q", "-b", "main"); try await commit(a, "1"); try await a.run("push", "-q", "-u", "origin", "main")
let names = ["behind", "diverged", "wt", "gone"]
for b in names { try await a.run("branch", b); try await a.run("push", "-q", "-u", "origin", b) }
try await a.run("branch", "local-only")
try await a.run("worktree", "add", "-q", root.appendingPathComponent("wt").path, "wt")

// A second clone moves every branch on the remote and deletes one.
let b = try await clone("b")
for n in ["main", "behind", "diverged", "wt"] { try await b.run("checkout", "-q", n); try await commit(b, "remote \(n)"); try await b.run("push", "-q") }
try await b.run("push", "-q", "origin", "--delete", "gone")

try await a.run("checkout", "-q", "diverged"); try await commit(a, "local"); try await a.run("checkout", "-q", "main")
var before: [String: String] = [:]
for n in names + ["main", "local-only"] { before[n] = try await sha(a, n) }

try await a.fetchAndFastForward()

check(try await sha(a, "behind") == sha(a, "origin/behind"), "a branch that is only behind is fast-forwarded")
check(try await sha(a, "main") == before["main"]!, "the current branch stays")
check(try await sha(a, "main") != sha(a, "origin/main"), "the current branch is behind its fetched upstream")
check(try await sha(a, "diverged") == before["diverged"]!, "a diverged branch stays")
check(try await sha(a, "wt") == before["wt"]!, "a branch checked out in a worktree stays")
check(try await sha(a, "gone") == before["gone"]!, "a branch with a deleted upstream stays")
check(try await sha(a, "local-only") == before["local-only"]!, "a branch with no upstream stays")
check(try await a.run("reflog", "-1", "behind").contains("pull"), "the reflog entry says pull")
try await a.fetchAndFastForward()   // nothing left to do: must not throw

print(failures == 0 ? "FastForwardCheck: all passed" : "FastForwardCheck: \(failures) FAILED")
exit(failures == 0 ? 0 : 1)
