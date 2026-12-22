import Foundation

/// One lane crossing a row edge. `color` is an index into the palette (cycled by the drawer).
nonisolated struct GraphSeg: Equatable, Sendable { var lane: Int; var color: Int }

/// Per-row drawing instructions. The dot sits at (`lane`, mid-row).
nonisolated struct GraphRow: Equatable, Sendable {
    var lane: Int
    var color: Int
    var incoming: [GraphSeg]   // top edge -> dot (a different lane = diagonal join)
    var through: [GraphSeg]    // straight top -> bottom
    var outgoing: [GraphSeg]   // dot -> bottom edge (a different lane = diagonal fork / merge)
    var laneCount: Int
}

/// Incremental lane assignment. Feed commits in `git log --topo-order` order (children before parents);
/// append more later for paging and lanes stay consistent. Pure; safe off the main thread.
nonisolated struct GraphLayout: Sendable {
    private var lanes: [String?] = []   // lane -> sha it expects next
    private var colors: [Int] = []
    private var nextColor = 0

    private mutating func freeLane() -> Int {
        if let i = lanes.firstIndex(where: { $0 == nil }) { return i }
        lanes.append(nil); colors.append(0)
        return lanes.count - 1
    }

    private mutating func newColor() -> Int { defer { nextColor += 1 }; return nextColor }

    mutating func append(sha: String, parents: [String]) -> GraphRow {
        let matches = lanes.indices.filter { lanes[$0] == sha }
        let lane: Int
        if let m = matches.first { lane = m } else { lane = freeLane(); colors[lane] = newColor() }
        let color = colors[lane]
        let incoming = matches.map { GraphSeg(lane: $0, color: colors[$0]) }
        let through = lanes.indices.filter { lanes[$0] != nil && lanes[$0] != sha }.map { GraphSeg(lane: $0, color: colors[$0]) }
        for m in matches { lanes[m] = nil }
        var outgoing: [GraphSeg] = []
        for (i, p) in parents.enumerated() {
            if let j = lanes.firstIndex(of: p) { outgoing.append(GraphSeg(lane: j, color: colors[j])); continue }
            let t = i == 0 ? lane : freeLane()
            lanes[t] = p
            colors[t] = i == 0 ? color : newColor()
            outgoing.append(GraphSeg(lane: t, color: colors[t]))
        }
        let count = ([lane] + (incoming + through + outgoing).map(\.lane)).max()! + 1
        while let l = lanes.last, l == nil { lanes.removeLast(); colors.removeLast() }
        return GraphRow(lane: lane, color: color, incoming: incoming, through: through, outgoing: outgoing, laneCount: count)
    }

    mutating func append(_ commits: [Commit]) -> [GraphRow] { commits.map { append(sha: $0.sha, parents: $0.parents) } }
}
