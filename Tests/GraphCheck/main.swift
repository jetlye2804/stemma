// Lane layout self-check (pure). Run:
//   swiftc -o /tmp/graphcheck Stemma/Features/History/GraphLaneLayout.swift Stemma/Core/GitModels.swift Tests/GraphCheck/main.swift && /tmp/graphcheck
import Foundation

func check(_ c: Bool, _ msg: String, line: Int = #line) { if !c { print("FAIL line \(line): \(msg)"); exit(1) } }
func c(_ sha: String, _ parents: [String]) -> Commit {
    Commit(sha: sha, shortSHA: sha, parents: parents, author: "a", email: "a@x", date: .now, subject: sha, refs: [])
}
func lay(_ cs: [Commit]) -> [GraphRow] { var l = GraphLayout(); return l.append(cs) }

// linear: everything in lane 0, one colour
var r = lay([c("c", ["b"]), c("b", ["a"]), c("a", [])])
check(r.allSatisfy { $0.lane == 0 && $0.color == r[0].color }, "linear lane/colour")
check(r[0].incoming.isEmpty && r[1].incoming == [GraphSeg(lane: 0, color: r[0].color)] && r[2].outgoing.isEmpty, "linear edges")

// branch + merge:  m(merge of b,f) ; f -> a ; b -> a   (topo: m f b a)
r = lay([c("m", ["b", "f"]), c("f", ["a"]), c("b", ["a"]), c("a", [])])
check(r[0].lane == 0 && r[0].outgoing.map(\.lane) == [0, 1], "merge fans out to lanes 0,1: \(r[0].outgoing)")
check(r[1].lane == 1 && r[1].through.map(\.lane) == [0], "f on lane 1, lane 0 passes through")
check(r[2].lane == 0, "b continues lane 0")
check(r[2].outgoing.map(\.lane) == [1], "b joins lane 1 diagonally: \(r[2].outgoing)")
check(r[3].lane == 1 && r[3].incoming.map(\.lane) == [1], "a sits on lane 1: \(r[3].incoming)")
check(r[3].outgoing.isEmpty && r[1].color != r[0].color, "root ends lane; side branch has own colour")

// octopus: o(a,b,c) then a,b,c -> z
r = lay([c("o", ["a", "b", "c"]), c("a", ["z"]), c("b", ["z"]), c("c", ["z"]), c("z", [])])
check(r[0].outgoing.map(\.lane) == [0, 1, 2] && r[0].laneCount == 3, "octopus 3 lanes")
check(Set(r[0].outgoing.map(\.color)).count == 3, "octopus colours distinct")
check(r[2].outgoing.map(\.lane) == [0] && r[3].outgoing.map(\.lane) == [0] && r[4].lane == 0, "octopus arms rejoin lane 0 diagonally")

// lane reuse: a merged side lane frees up and is taken again by the next branch
r = lay([c("m", ["x", "s"]), c("s", ["x"]), c("x", ["y"]), c("n", ["y", "t"]), c("t", ["y"]), c("y", [])])
check(r[1].lane == 1, "side lane 1")
check(r.map(\.laneCount).max()! == 2, "lanes reused, never exceed 2: \(r.map(\.laneCount))")

// incremental paging == one-shot
let all = [c("m", ["b", "f"]), c("f", ["a"]), c("b", ["a"]), c("a", [])]
var inc = GraphLayout(); let part = inc.append(Array(all[..<2])) + inc.append(Array(all[2...]))
check(part == lay(all), "incremental equals one-shot")
// branch tip appearing mid-list takes the freed middle lane
r = lay([c("o", ["a", "b", "c"]), c("b", []), c("t", ["q"]), c("a", []), c("c", []), c("q", [])])
check(r[1].lane == 1 && r[2].lane == 1, "tip reuses freed middle lane: \(r[2].lane)")
check(r[2].incoming.isEmpty && r[5].lane == 1, "tip has no incoming; its parent continues lane 1")

// shared parent: the second child's first parent already sits in another lane -> diagonal, never two lanes per sha
r = lay([c("x", ["p"]), c("y", ["p"]), c("p", [])])
check(r[1].lane == 1 && r[1].outgoing == [GraphSeg(lane: 0, color: r[0].color)], "y joins p's lane diagonally: \(r[1].outgoing)")
check(r[2].incoming.count == 1 && r[2].lane == 0, "p has exactly one incoming lane")

// parents outside the loaded window: lanes stay open, and the next page continues them
var win = GraphLayout()
let page1 = win.append([c("m", ["off1", "off2"]), c("n", ["off1"])])
check(page1[0].outgoing.map(\.lane) == [0, 1] && page1[1].outgoing.map(\.lane) == [0], "open lanes at window end: \(page1)")
let page2 = win.append([c("off1", []), c("off2", [])])
check(page2[0].lane == 0 && page2[0].incoming.map(\.lane) == [0] && page2[1].lane == 1, "next page resumes lanes: \(page2)")

// page boundary at every position (including inside open merges) == one-shot
let big = [c("m", ["b", "f"]), c("f", ["a"]), c("n", ["a", "g"]), c("g", ["b"]), c("b", ["a"]), c("a", ["z"]), c("z", [])]
for cut in 0...big.count {
    var l = GraphLayout(); let got = l.append(Array(big[..<cut])) + l.append(Array(big[cut...]))
    check(got == lay(big), "split at \(cut)")
}
print("GraphCheck OK")

// "Uncommitted changes" row (empty sha) on top: its lane goes through newer commits of other branches and ends at HEAD
var w = GraphLayout()
let top = w.append(sha: "", parents: ["h"])
r = [top] + w.append([c("x", ["a"]), c("h", ["a"]), c("a", [])])
check(r[0].lane == 0 && r[0].incoming.isEmpty && r[0].outgoing.map(\.lane) == [0], "uncommitted row starts lane 0")
check(r[1].lane == 1 && r[1].through.map(\.lane) == [0], "other branch tip beside the uncommitted lane")
check(r[2].lane == 0 && r[2].incoming.map(\.lane) == [0] && r[2].color == r[0].color, "HEAD ends the uncommitted lane")
print("uncommitted row OK")
