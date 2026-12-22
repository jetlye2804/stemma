// GitHub JSON decoding self-check against samples captured from `gh` (cli/cli, read-only). Run:
//   swiftc -default-isolation MainActor -o /tmp/ghcheck Stemma/Core/{Shell,GH}.swift Stemma/UI/EmptyStateView.swift Stemma/Features/GitHub/{GitHubAPI,GitHubModels,GitHubStyle,AccountViewController}.swift Tests/GitHubCheck/main.swift && /tmp/ghcheck
import Foundation

func check(_ c: Bool, _ msg: String, line: Int = #line) { if !c { print("FAIL line \(line): \(msg)"); exit(1) } }
let dir = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
func sample(_ n: String) -> String { try! String(contentsOf: dir.appendingPathComponent(n), encoding: .utf8) }

let issues: [GitHubIssue] = try GitHubAPI.decode(sample("issues.json"))
check(issues.count == 2 && issues[0].number > 0, "issues")
check(issues.contains { !$0.labels.isEmpty && $0.labels[0].color.count == 6 }, "label colors")
check(issues.contains { ($0.commentCount ?? 0) > 0 }, "comment count")

let prs: [GitHubPullRequest] = try GitHubAPI.decode(sample("prs.json"))
check(prs.count == 3 && prs[0].headRefName.contains("/") && (prs[0].checks?.total ?? 0) > 0, "pr list")
check(prs[0].checks?.overall != nil, "checks overall")

let pr: GitHubPullRequest = try GitHubAPI.decode(sample("pr.json"))
check(pr.body != nil && pr.reviews?.isEmpty == false && pr.files?.first?.additions == 64, "pr detail")
check(pr.mergeable == "MERGEABLE" && pr.mergeStateStatus == "BLOCKED" && pr.state == "OPEN" && !pr.isMerged, "merge state")

let user: GitHubUser = try GitHubAPI.decode(#"{"login":"octo","name":null,"avatar_url":"https://avatars.githubusercontent.com/u/1"}"#)
check(user.login == "octo" && user.avatarURL != nil, "user")

let info: GitHubRepoInfo = try GitHubAPI.decode(#"{"nameWithOwner":"a/b","isPrivate":true,"description":null,"defaultBranchRef":{"name":"trunk"}}"#)
check(info.isPrivate && info.defaultBranch == "trunk", "repo info")

check(GitHubAPI.createPullRequestArguments("a/b", base: "main", head: "feat", title: "T", body: "B", draft: true)
      == ["pr", "create", "-R", "a/b", "--base", "main", "--head", "feat", "--title", "T", "--body", "B", "--draft"], "create args")
let created = try GitHubAPI.parseCreatedPR("\nhttps://github.com/a/b/pull/42\n")
check(created.number == 42, "created pr")
// Tolerance: "" URL, null rollup, fractional-second dates, commits, light list entry.
let odd: GitHubPullRequest = try GitHubAPI.decode(#"{"number":1,"title":"t","state":"MERGED","isDraft":false,"author":null,"headRefName":"a","baseRefName":"b","createdAt":"2026-01-01T00:00:00.123Z","updatedAt":"2026-01-01T00:00:00Z","url":"","reviewDecision":"","labels":[],"statusCheckRollup":null,"commits":[{"oid":"abc","messageHeadline":"h","messageBody":"","authoredDate":"2026-01-01T00:00:00Z","authors":[{"login":"x","name":""}]}]}"#)
check(odd.url == nil && odd.isMerged && odd.checks == nil && odd.commentCount == nil && odd.commits?.first?.oid == "abc", "tolerant decode")
check(GHLoginSession.parseCode("! First copy your one-time code: B6F1-") == nil, "partial code")
check(GHLoginSession.parseCode("! First copy your one-time code: B6F1-3354\nOpen this URL") == "B6F1-3354", "device code")
check(GHLoginSession.parseCode("nothing") == nil, "no code")
print("GitHubCheck OK")
