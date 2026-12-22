import AppKit

/// Outline item for the sidebar. Rebuilt on every reload; `key` is the stable identity (selection, expansion).
final class SidebarNode {
    enum Section: String {
        case branches, remotes, tags, stashes, worktrees, submodules, subtrees

        var title: String {
            switch self {
            case .branches: String(localized: "Branches", comment: "Sidebar section header")
            case .remotes: String(localized: "Remotes", comment: "Sidebar section header")
            case .tags: String(localized: "Tags", comment: "Sidebar section header")
            case .stashes: String(localized: "Stashes", comment: "Sidebar section header")
            case .worktrees: String(localized: "Worktrees", comment: "Sidebar section header")
            case .submodules: String(localized: "Submodules", comment: "Sidebar section header")
            case .subtrees: String(localized: "Subtrees", comment: "Sidebar section header")
            }
        }

        /// Colour vocabulary from CLAUDE.md: local green, remote purple, tag orange, stash teal, worktree indigo.
        var symbol: (name: String, tint: NSColor) {
            switch self {
            case .branches: ("arrow.triangle.branch", .systemGreen)
            case .remotes: ("cloud", .systemPurple)
            case .tags: ("tag", .systemOrange)
            case .stashes: ("archivebox", .systemTeal)
            case .worktrees: ("square.stack.3d.up", .systemIndigo)
            case .submodules: ("shippingbox", .systemBrown)
            case .subtrees: ("tree", .systemMint)
            }
        }
    }

    enum Kind {
        case section(Section)
        case localBranch(Branch)
        case remoteGroup(String)
        case remoteBranch(Branch)
        case folder(String, remote: Bool)   // "feat" of feat/jet/revamp: branches nest by their "/" path
        case tag(String)
        case stash(Stash)
        case worktree(Worktree)
        case submodule(Submodule)
        case subtree(Subtree)
        case placeholder(String)   // dimmed "No tags" hint inside an empty section
    }

    let kind: Kind
    let key: String
    var children: [SidebarNode]

    init(_ kind: Kind, key: String, children: [SidebarNode] = []) {
        self.kind = kind; self.key = key; self.children = children
    }

    /// Text matched by the sidebar filter field (nil = container that is only kept when a child matches).
    var filterText: String? {
        switch kind {
        case .localBranch(let b), .remoteBranch(let b): b.name
        case .tag(let t): t
        case .stash(let s): SidebarSnapshot.stashTitle(s.message)
        case .worktree(let w): URL(fileURLWithPath: w.path).lastPathComponent + " " + (w.branch ?? "")
        case .submodule(let m): m.path
        case .subtree(let s): s.prefix
        case .section, .remoteGroup, .folder, .placeholder: nil
        }
    }

    /// Copy of this subtree keeping only refs that contain `q` (case-insensitive); nil when nothing matches.
    func filtered(_ q: String) -> SidebarNode? {
        if case .placeholder = kind { return nil }
        if let text = filterText { return text.localizedCaseInsensitiveContains(q) ? self : nil }
        let kept = children.compactMap { $0.filtered(q) }
        return kept.isEmpty ? nil : SidebarNode(kind, key: key, children: kept)
    }

    var isSection: Bool { if case .section = kind { return true } else { return false } }
    var isExpandable: Bool { !children.isEmpty }
    /// Children that are real refs (an empty section only holds its placeholder hint).
    var refCount: Int {
        children.reduce(0) { n, c in
            switch c.kind {
            case .placeholder: n
            case .folder: n + c.refCount   // folders are only grouping: count the branches inside
            default: n + 1
            }
        }
    }

    /// Last "/" component of a branch name: the row title once the folders above carry the rest.
    static func leafName(_ name: String) -> String { name.split(separator: "/").last.map(String.init) ?? name }

    /// Nests refs by their "/" path: `feat/jet/x` and `feat/y` become feat ▸ (jet ▸ x, y). Order of first appearance is kept.
    static func tree(_ refs: [(path: ArraySlice<Substring>, leaf: SidebarNode)], key: String, remote: Bool) -> [SidebarNode] {
        var out: [SidebarNode] = [], folders: [Substring: SidebarNode] = [:]
        var inside: [Substring: [(path: ArraySlice<Substring>, leaf: SidebarNode)]] = [:]
        for r in refs {
            guard r.path.count > 1, let head = r.path.first else { out.append(r.leaf); continue }
            if folders[head] == nil {
                let f = SidebarNode(.folder(String(head), remote: remote), key: "\(key)/\(head)")
                folders[head] = f; out.append(f)
            }
            inside[head, default: []].append((r.path.dropFirst(), r.leaf))
        }
        for (head, f) in folders { f.children = tree(inside[head] ?? [], key: f.key, remote: remote) }
        return out
    }
}

/// Everything shown in the sidebar for the window's repo.
struct SidebarSnapshot: Equatable {
    var repoID: UUID
    var branches: [Branch]
    var tags: [String]
    var stashes: [Stash]
    var worktrees: [Worktree]
    var submodules: [Submodule] = []
    var subtrees: [Subtree] = []

    var current: Branch? { branches.first { !$0.isRemote && $0.isCurrent } }

    static func load(_ repo: Repo) async -> SidebarSnapshot {
        let git = repo.git
        async let b = try? git.branches()
        async let t = try? git.tags()
        async let s = try? git.stashes()
        async let w = try? git.worktrees()
        async let m = git.submodules()
        async let st = git.subtrees()
        return SidebarSnapshot(repoID: repo.id, branches: await b ?? [], tags: await t ?? [], stashes: await s ?? [], worktrees: await w ?? [],
                               submodules: await m, subtrees: await st)
    }

    /// Branch / remote / tag / stash / worktree / submodule / subtree sections — always all of them; an empty one expands to a dimmed hint.
    func nodes() -> [SidebarNode] {
        typealias N = SidebarNode
        var out: [N] = []
        func section(_ s: SidebarNode.Section, _ children: [N], empty: String) {
            out.append(N(.section(s), key: "sec.\(s.rawValue)", children: children.isEmpty ? [N(.placeholder(empty), key: "ph.\(s.rawValue)")] : children))
        }
        let local = branches.filter { !$0.isRemote }.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        section(.branches, N.tree(local.map { (ArraySlice($0.name.split(separator: "/")), N(.localBranch($0), key: "lb.\($0.name)")) }, key: "lf", remote: false), empty: String(localized: "No branches", comment: "Sidebar hint in an empty section"))

        let remote = branches.filter { $0.isRemote && !$0.name.hasSuffix("/HEAD") }
        let byRemote = Dictionary(grouping: remote) { String($0.name.split(separator: "/", maxSplits: 1).first ?? "") }
        let groups = byRemote.keys.sorted().map { name in
            N(.remoteGroup(name), key: "rg.\(name)", children: N.tree(byRemote[name]!
                .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
                .map { (ArraySlice($0.name.split(separator: "/").dropFirst()), N(.remoteBranch($0), key: "rb.\($0.name)")) },   // path without the remote name
                key: "rf.\(name)", remote: true))
        }
        section(.remotes, groups, empty: String(localized: "No remotes", comment: "Sidebar hint in an empty section"))
        section(.tags, tags.map { N(.tag($0), key: "tag.\($0)") }, empty: String(localized: "No tags", comment: "Sidebar hint in an empty section"))
        section(.stashes, stashes.map { N(.stash($0), key: "st.\($0.sha)") }, empty: String(localized: "No stashes", comment: "Sidebar hint in an empty section"))
        // The main checkout alone isn't worth listing: worktrees show once there is a linked one.
        section(.worktrees, worktrees.count > 1 ? worktrees.map { N(.worktree($0), key: "wt.\($0.path)") } : [],
                empty: String(localized: "No linked worktrees", comment: "Sidebar hint in an empty section"))
        section(.submodules, submodules.map { N(.submodule($0), key: "sm.\($0.path)") }, empty: String(localized: "No submodules", comment: "Sidebar hint in an empty section"))
        section(.subtrees, subtrees.map { N(.subtree($0), key: "tree.\($0.prefix)") }, empty: String(localized: "No subtrees", comment: "Sidebar hint in an empty section"))
        return out
    }

    /// `!!GitHub_Desktop<branch>` becomes "Changes on <branch>"; other messages are shown as is.
    static func stashTitle(_ message: String) -> String {
        if let open = message.range(of: "!!GitHub_Desktop<"), message.hasSuffix(">") {
            let branch = String(message[open.upperBound...].dropLast())
            return String(localized: "Changes on \(branch)", comment: "Sidebar: stash created by GitHub Desktop-style stashing; the argument is a branch name")
        }
        return message
    }
}
