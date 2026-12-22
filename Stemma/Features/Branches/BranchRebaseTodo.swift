import Foundation

/// One row of the interactive-rebase sheet (covered by Tests/RebaseTodoCheck).
nonisolated struct RebaseStep: Equatable, Sendable {
    enum Action: Int, CaseIterable, Sendable { case pick, reword, squash, fixup, drop }
    let sha: String
    let shortSHA: String
    let message: String        // full original message
    var action = Action.pick
    var subject: String        // editable while `action == .reword`; the body is kept

    init(sha: String, shortSHA: String, message: String) {
        self.sha = sha; self.shortSHA = shortSHA; self.message = message
        subject = ""
        subject = originalSubject
    }

    var originalSubject: String { message.split(separator: "\n", omittingEmptySubsequences: false).first.map(String.init) ?? "" }

    /// Message of a reworded commit: the new subject + the original body.
    var rewordedMessage: String {
        let body = message.split(separator: "\n", maxSplits: 1, omittingEmptySubsequences: false).dropFirst().first.map(String.init) ?? ""
        return subject.trimmingCharacters(in: .whitespaces) + (body.isEmpty ? "" : "\n" + body) + "\n"
    }
}

nonisolated enum RebaseTodo {
    enum Problem: Equatable { case unchanged, allDropped, squashFirst, emptySubject }

    /// Why `steps` (oldest first) can't be run as they are; nil = fine.
    static func problem(_ steps: [RebaseStep], original: [String]) -> Problem? {
        let kept = steps.filter { $0.action != .drop }
        guard let first = kept.first else { return .allDropped }
        if first.action == .squash || first.action == .fixup { return .squashFirst }
        if kept.contains(where: { $0.action == .reword && $0.subject.trimmingCharacters(in: .whitespaces).isEmpty }) { return .emptySubject }
        if steps.map(\.sha) == original, steps.allSatisfy({ $0.action == .pick }) { return .unchanged }
        return nil
    }

    /// The `git-rebase-todo` text plus the message files it refers to (file name -> contents, to be written into `dir`).
    /// A reword is `pick` + `exec git commit --amend -F <file>`, so no editor is involved.
    static func script(_ steps: [RebaseStep], dir: String) -> (todo: String, files: [String: String]) {
        var lines: [String] = [], files: [String: String] = [:]
        for s in steps {
            switch s.action {
            case .pick: lines.append("pick \(s.sha)")
            case .squash: lines.append("squash \(s.sha)")
            case .fixup: lines.append("fixup \(s.sha)")
            case .drop: lines.append("drop \(s.sha)")
            case .reword:
                let name = "message-\(s.sha)"
                files[name] = s.rewordedMessage
                lines.append("pick \(s.sha)")
                lines.append("exec git commit --amend --quiet -F \(quote(dir + "/" + name))")
            }
        }
        return (lines.joined(separator: "\n") + "\n", files)
    }

    static func quote(_ s: String) -> String { "'" + s.replacingOccurrences(of: "'", with: "'\\''") + "'" }
}

nonisolated extension GitClient {
    /// Commits of `base..HEAD` (whole history when `base` is nil), oldest first, as rebase steps.
    func branchRebaseSteps(base: String?) async throws -> [RebaseStep] {
        let out = try await run(["log", "--reverse", "--format=%H%x1f%h%x1f%B%x1e", base.map { "\($0)..HEAD" } ?? "HEAD"])
        return out.split(separator: "\u{1e}").compactMap { rec in
            let f = rec.trimmingCharacters(in: .newlines).split(separator: "\u{1f}", maxSplits: 2, omittingEmptySubsequences: false).map(String.init)
            return f.count == 3 ? RebaseStep(sha: f[0], shortSHA: f[1], message: f[2].trimmingCharacters(in: .newlines)) : nil
        }
    }

    /// `git rebase -i` with our own todo list instead of an editor. The files live in the git dir (not /tmp) because a
    /// rebase that stops on a conflict still needs them when it is continued later.
    func branchRebaseInteractive(base: String?, steps: [RebaseStep]) async throws {
        let dir = try await gitDir().appendingPathComponent("stemma-rebase")
        try? FileManager.default.removeItem(at: dir)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let (todo, files) = RebaseTodo.script(steps, dir: dir.path)
        for (name, text) in files { try text.write(to: dir.appendingPathComponent(name), atomically: true, encoding: .utf8) }
        let todoFile = dir.appendingPathComponent("todo")
        try todo.write(to: todoFile, atomically: true, encoding: .utf8)
        // git runs `$GIT_SEQUENCE_EDITOR <its todo file>`: replace that file with ours.
        try await run(["rebase", "-i", base ?? "--root"], env: ["GIT_SEQUENCE_EDITOR": "cp \(RebaseTodo.quote(todoFile.path))"])
        try? FileManager.default.removeItem(at: dir)   // finished; after a conflict stop the files stay for `--continue`
    }
}
