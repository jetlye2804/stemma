// Core git layer self-check against a throwaway repo in /tmp. Run:
//   swiftc -o /tmp/corecheck Stemma/Core/{Shell,Git,GitModels,GitOps}.swift Tests/CoreCheck/main.swift && /tmp/corecheck
import Foundation

func check(_ c: Bool, _ msg: String, line: Int = #line) { if !c { print("FAIL line \(line): \(msg)"); exit(1) } }

let root = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("corecheck-\(UUID().uuidString)")
let remoteDir = root.appendingPathComponent("remote.git"), dir = root.appendingPathComponent("work")
try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
defer { try? FileManager.default.removeItem(at: root) }
func write(_ name: String, _ s: String) { try! s.write(to: dir.appendingPathComponent(name), atomically: true, encoding: .utf8) }

let g = GitClient(dir)
_ = try await GitClient.global(["init", "--bare", "-q", "-b", "main", remoteDir.path])
try await g.run("init", "-q", "-b", "main")
try await g.run("config", "user.name", "Test"); try await g.run("config", "user.email", "t@example.com")
try await g.run("remote", "add", "origin", remoteDir.path)

var s = try await g.status()
check(s.branch == "main" && s.headSHA == nil, "initial status")

write("a.txt", "one\n"); write("spaced name.txt", "x\n")
s = try await g.status()
check(s.files.count == 2 && s.files.allSatisfy(\.isUntracked), "untracked: \(s.files)")
try await g.stageAll()
try await g.commit(message: "first\n\nbody")
try await g.push(branch: "main", setUpstream: true)

// modify, rename, stage partially
write("a.txt", "two\n")
try await g.run("mv", "spaced name.txt", "renamed file.txt")
s = try await g.status()
check(s.files.contains { $0.path == "a.txt" && $0.worktree == "M" && !$0.isStaged }, "modified unstaged")
check(s.files.contains { $0.kind == .renamed && $0.path == "renamed file.txt" && $0.oldPath == "spaced name.txt" }, "rename: \(s.files)")
let d = try await g.diff(file: s.files.first { $0.path == "a.txt" }!, staged: false)
check(d.contains("+two"), "diff")
try await g.stageAll(); try await g.commit(message: "second")
s = try await g.status()
check(s.ahead == 1 && s.behind == 0 && s.upstream == "origin/main", "ahead/behind: \(s)")
// status sharing: concurrent calls share one run, but a status asked after a mutation is never the pre-mutation one
write("shared.txt", "x\n")
async let s1 = g.status(); async let s2 = g.status()
let (r1, r2) = try await (s1, s2)
check(r1.files == r2.files && r1.files.contains { $0.path == "shared.txt" }, "shared status")
async let inflight = g.status()
try await g.stageAll()   // mutation ends the sharing window
let after = try await g.status()
_ = try await inflight
check(after.files.first { $0.path == "shared.txt" }?.isStaged == true, "status after mutation is fresh")
try await g.run("reset", "-q"); try FileManager.default.removeItem(at: dir.appendingPathComponent("shared.txt"))

let log = try await g.log()
check(log.count == 2 && log[0].subject == "second" && log[1].parents.isEmpty && log[0].refs.contains { $0.contains("HEAD -> main") }, "log: \(log)")
let files = try await g.files(inCommit: log[0].sha)
check(files.contains { $0.kind == .renamed } && files.contains { $0.path == "a.txt" && $0.index == "M" }, "name-status: \(files)")

// branches + conflict
try await g.createBranch("feature")
write("a.txt", "feature\n"); try await g.stageAll(); try await g.commit(message: "feat")
try await g.checkout("main")
write("a.txt", "main\n"); try await g.stageAll(); try await g.commit(message: "main change")
let br = try await g.branches()
check(br.contains { $0.name == "main" && $0.isCurrent && $0.ahead == 2 } && br.contains { $0.name == "origin/main" && $0.isRemote }, "branches: \(br)")
do { try await g.merge("feature"); check(false, "merge should conflict") } catch {}
check(await g.operationState() == .merge, "merge state")
s = try await g.status()
check(s.conflicted.map(\.path) == ["a.txt"], "conflicted: \(s.files)")
try await g.abortOperation(.merge)
check(await g.operationState() == .none, "aborted")

// stash + discard (new file goes to Trash)
write("a.txt", "dirty\n"); write("new.txt", "n\n")
try await g.stash(message: "wip")
let st = try await g.stashes()
check(st.count == 1 && st[0].index == 0 && st[0].message.contains("wip"), "stash: \(st)")
check(try await g.status().files.isEmpty, "clean after stash")
try await g.stashPop(st[0])
s = try await g.status()
try await g.discard(s.files)
check(try await g.status().files.isEmpty, "clean after discard")

// worktree + tag + reset + revert
let wt = root.appendingPathComponent("wt").path
try await g.addWorktree(path: wt, branch: "wt-branch", createBranch: true)
let wts = try await g.worktrees()
check(wts.count == 2 && wts[0].isMain && wts[1].branch == "wt-branch", "worktrees: \(wts)")
try await g.removeWorktree(path: wt)
try await g.createTag("v1", message: "release")
check(try await g.tags() == ["v1"], "tags")
try await g.revert(try await g.log(limit: 1)[0].sha)
try await g.reset(to: "HEAD~1", mode: .hard)
check(try await g.log(limit: 1)[0].subject == "main change", "reset")
check(GitClient.githubSlug(fromRemote: "git@github.com:acme/x.git") == "acme/x", "slug ssh")
check(GitClient.githubSlug(fromRemote: "https://github.com/a/b") == "a/b", "slug https")
check(GitClient.githubSlug(fromRemote: "https://gitlab.com/a/b") == nil, "slug other")
// explicit lease: a stale expected SHA must be rejected even after a fetch updated origin/main
let clone2 = root.appendingPathComponent("clone2")
_ = try await GitClient.global(["clone", "-q", remoteDir.path, clone2.path])
let g2 = GitClient(clone2)
try await g2.run("config", "user.name", "T2"); try await g2.run("config", "user.email", "t2@example.com")
try await g.push(branch: "main")
try await g2.run("pull", "-q", "--no-rebase")
let staleLease = try await g.run("rev-parse", "origin/main").trimmingCharacters(in: .whitespacesAndNewlines)
try "teammate\n".write(to: clone2.appendingPathComponent("t.txt"), atomically: true, encoding: .utf8)
try await g2.stageAll(); try await g2.commit(message: "teammate"); try await g2.push(branch: "main")
try await g.fetch()   // auto-fetch: origin/main now includes the teammate commit
try await g.run("commit", "--allow-empty", "-q", "-m", "local rewrite")
do { try await g.push(branch: "main", forceWithLeaseExpecting: staleLease); check(false, "stale lease must fail") } catch {}
check(try await g2.run("log", "-1", "--format=%s", "origin/main").contains("teammate"), "teammate commit survives")
try await g.reset(to: "origin/main", mode: .hard)

// literal pathspecs via stdin: glob chars, many files, missing staged-add discard
write("[1].txt", "g\n"); write("1.txt", "h\n")
try await g.stage(["[1].txt"])
s = try await g.status()
check(s.files.first { $0.path == "[1].txt" }?.isStaged == true && s.files.first { $0.path == "1.txt" }?.isStaged == false, "literal pathspec: \(s.files)")
let many = (0..<3000).map { "many/file-\($0)-with-a-fairly-long-name-to-blow-past-arg-max.txt" }
try FileManager.default.createDirectory(at: dir.appendingPathComponent("many"), withIntermediateDirectories: true)
for p in many { write(p, "x\n") }
try await g.stage(many)
check(try await g.status().files.filter(\.isStaged).count == 3001, "stage many")
try await g.unstage(many + ["[1].txt"])
try FileManager.default.removeItem(at: dir.appendingPathComponent("1.txt"))
try await g.stage(["[1].txt"]); try FileManager.default.removeItem(at: dir.appendingPathComponent("[1].txt"))
try await g.discard(try await g.status().files)
check(try await g.status().files.isEmpty, "discard incl. missing staged add: \(try await g.status().files.prefix(3))")

// cancelling the Task terminates the child process
let sleeper = Task { try await Shell.run("/bin/sleep", ["30"]) }
try await Task.sleep(for: .milliseconds(300))
let t0 = Date(); sleeper.cancel()
do { _ = try await sleeper.value; check(false, "cancel should throw") } catch is CancellationError {} catch { check(false, "wrong error \(error)") }
check(Date().timeIntervalSince(t0) < 2, "cancel terminates promptly")
// a folder that is not a repository gives the readable error, with git's own text kept in gitOutput
do { try await GitClient(root).run("status"); check(false, "status outside a repo should throw") } catch {
    let e = error as NSError
    check(!e.localizedDescription.contains("fatal") && ((error as? GitError)?.gitOutput ?? "").contains("fatal: not a git repository"), "not-a-repo error: \(e.localizedDescription)")
}
// usual git failures get plain words; git's own text stays in the detail; a text with no match stays as it is
let rejected = GitError(args: ["push"], status: 1, message: " ! [rejected]        main -> main (fetch first)\nerror: failed to push some refs")
check(rejected.localizedDescription == "The remote has commits that you do not have." && (rejected.gitOutput ?? "").contains("(fetch first)") && !(rejected.recoverySuggestion ?? "").contains("(fetch first)"), "friendly push error: \(rejected.localizedDescription)")
check(GitError.friendly(for: "git@github.com: Permission denied (publickey).\nfatal: Could not read from remote repository.")?.title == "The SSH connection to the remote failed.", "specific row wins")
check(GitError.friendly(for: "fatal: destination path 'x' already exists and is not an empty directory.") == nil, "clone sheet tests this text itself")
let odd = GitError(args: ["x"], status: 1, message: "fatal: some rare failure")
check(odd.localizedDescription == "fatal: some rare failure" && odd.recoverySuggestion == nil && odd.gitOutput == nil, "no match keeps git's text")
print("CoreCheck OK")
