import Foundation

/// A changed file, from `git status` (working copy) or `--name-status` (commit / range).
nonisolated struct FileChange: Hashable, Sendable {
    var path: String
    var oldPath: String?          // renames/copies
    var index: Character          // porcelain X (staged); for commits: the status letter
    var worktree: Character       // porcelain Y (unstaged); "." for commits
    var isConflicted = false
    var isUntracked = false

    enum Kind: Sendable { case added, modified, deleted, renamed, copied, typeChanged, conflicted, untracked }

    var kind: Kind {
        if isConflicted { return .conflicted }
        if isUntracked { return .untracked }
        switch index != "." ? index : worktree {
        case "A": return .added
        case "D": return .deleted
        case "R": return .renamed
        case "C": return .copied
        case "T": return .typeChanged
        default: return .modified
        }
    }

    var isStaged: Bool { !isUntracked && !isConflicted && index != "." }
    var hasUnstagedChanges: Bool { isUntracked || isConflicted || worktree != "." }
}

nonisolated struct StatusSummary: Sendable {
    var branch: String?           // nil = detached HEAD
    var headSHA: String?          // nil = no commits yet
    var upstream: String?
    var ahead = 0
    var behind = 0
    var files: [FileChange] = []
    var conflicted: [FileChange] { files.filter(\.isConflicted) }
}

nonisolated struct Commit: Hashable, Sendable, Identifiable {
    var sha: String
    var shortSHA: String
    var parents: [String]
    var author: String
    var email: String
    var date: Date
    var subject: String
    var refs: [String]            // decorations, e.g. ["HEAD -> main", "origin/main", "tag: v1.0"]
    var id: String { sha }
    var isMerge: Bool { parents.count > 1 }
}

nonisolated struct Branch: Hashable, Sendable {
    var name: String              // "main" or "origin/main"
    var fullRef: String           // "refs/heads/main"
    var sha: String
    var isRemote: Bool
    var isCurrent: Bool
    var upstream: String?
    var ahead = 0
    var behind = 0
    var upstreamGone = false
    var date: Date?
}

nonisolated struct Stash: Hashable, Sendable {
    var index: Int                // stash@{index}
    var sha: String
    var message: String
    var ref: String { "stash@{\(index)}" }
}

nonisolated struct Worktree: Hashable, Sendable {
    var path: String
    var head: String?
    var branch: String?           // short name; nil = detached
    var isBare = false
    var isMain = false            // first entry = main working tree
}

nonisolated struct Remote: Hashable, Sendable {
    var name: String
    var url: String
}

nonisolated enum ResetMode: String, Sendable { case soft, mixed, hard }
