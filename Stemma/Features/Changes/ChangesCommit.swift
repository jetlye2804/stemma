import AppKit

/// Committing the ticked files and lines, amend, and undo of the last commit.
extension ChangesViewController {
    // MARK: - Commit

    func controlTextDidChange(_ obj: Notification) { updateChrome() }
    func textDidChange(_ notification: Notification) { descText.needsDisplay = true }

    func setDescription(_ s: String) {
        descText.string = s
        descText.needsDisplay = true
    }

    @objc func amendToggled() {
        guard let repo else { return }
        if amend.state == .on {
            amendDraft = (summary.stringValue, descText.string)
            amendLoading = true
            Task {
                let msg = (try? await repo.git.changesLastMessage()) ?? ""
                guard repo.path == self.repo?.path, amend.state == .on else { return }
                let (s, d) = Self.split(msg)
                summary.stringValue = s; setDescription(d)
                amendLoading = false
                updateChrome()
            }
        } else {
            amendLoading = false
            if let (s, d) = amendDraft { summary.stringValue = s; setDescription(d); amendDraft = nil }
        }
        updateChrome()
    }

    private static func split(_ msg: String) -> (String, String) {
        let parts = msg.split(separator: "\n", maxSplits: 1, omittingEmptySubsequences: false)
        return (String(parts.first ?? ""), parts.count > 1 ? parts[1].trimmingCharacters(in: .whitespacesAndNewlines) : "")
    }

    @objc func commit() {
        guard let repo, commitButton.isEnabled, !committing else { return }
        let title = summary.stringValue.trimmingCharacters(in: .whitespaces)
        let body = descText.string.trimmingCharacters(in: .whitespacesAndNewlines)
        let message = body.isEmpty ? title : title + "\n\n" + body
        let doAmend = amend.state == .on
        let inOperation = opState != .none || !conflicts.isEmpty   // never reset the index mid-merge: it would drop MERGE_HEAD and unmerged entries
        var paths: [String] = []
        var partials: [(file: FileChange, unselected: Set<FilePatch.Key>)] = []   // files committed line by line
        for f in files where checked.contains(f.path) && !f.isConflicted {
            if let keys = partial[f.path], !keys.isEmpty, lineSelectable(f) { partials.append((f, keys)); continue }
            paths.append(f.path); if let o = f.oldPath { paths.append(o) }
        }
        let partials_ = partials
        committing = true
        updateChrome()
        Task {
            let client = repo.git
            var finished: Committed?
            do {
                if doAmend, await client.changesHeadIsPushed(), let window = view.window {
                    guard await Alerts.confirm(String(localized: "This commit has already been pushed", comment: "Alert title when amending a pushed commit"),
                                               String(localized: "Amending rewrites it, so the next push will need to be a force push.", comment: "Alert detail when amending a pushed commit"),
                                               action: String(localized: "Amend Anyway", comment: "Destructive alert button"), on: window) else { throw CancellationError() }
                }
                let pre = await client.changesHeadSHA()
                // Index is restored to what it was if anything below fails (a failed partial apply, a rejecting commit hook).
                var snapshot: String?
                if inOperation { try await client.stage(paths) }
                else { snapshot = try await client.changesStageSelection(paths: paths, partials: partials_, hasHead: pre != nil) }
                do { try await client.commit(message: message, amend: doAmend) }
                catch { await client.changesRestoreIndex(snapshot); throw error }
                if let c = try? await client.log(["HEAD"], limit: 1).first {
                    finished = Committed(repo: repo, commit: c, preSHA: pre, message: message)
                }
            } catch is CancellationError {
            } catch { if repo.path == self.repo?.path { present(error: error) } }
            committing = false
            if repo.path == self.repo?.path {
                if let finished {
                    for (f, _) in partials_ { partial[f.path] = nil }   // the committed lines are gone; the rest defaults to ticked
                    summary.stringValue = ""; setDescription(""); amend.state = .off; amendDraft = nil
                    committed = finished
                }
                updateChrome()
            }
            repo.notifyChanged()
        }
    }

    @objc func undo() {
        guard let done = committed, let pre = done.preSHA, !committing else { return }
        let repo = done.repo
        committing = true
        Task {
            var restored = false
            do {
                // Only undo if our commit is still HEAD.
                if await repo.git.changesHeadSHA() == done.commit.sha {
                    try await repo.git.reset(to: pre, mode: .soft)
                    restored = true
                }
            } catch { if repo.path == self.repo?.path { present(error: error) } }
            committing = false
            if repo.path == self.repo?.path {
                if restored {
                    let (s, d) = Self.split(done.message)
                    summary.stringValue = s; setDescription(d)
                }
                committed = nil
                updateChrome()
            }
            repo.notifyChanged()
        }
    }
}
