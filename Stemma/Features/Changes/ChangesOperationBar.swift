import AppKit

/// The banners above the file list: an operation in progress (resolve / abort) and the stashed-changes bar.
extension ChangesViewController {
    // MARK: - Conflicts & stash UI

    @objc func resolveConflicts() {
        guard let repo, let window = view.window else { return }
        ConflictsSheet.present(repo: repo, on: window)
    }

    @objc func abortOperation() {
        guard let repo, let window = view.window, opState != .none else { return }
        let state = opState
        Task {
            guard await Alerts.confirm(String(localized: "Abort the \(state.displayName ?? String(localized: "operation", comment: "Generic name for a git operation"))?", comment: "Alert title; operation name such as merge or rebase"),
                                       String(localized: "Progress made so far will be discarded.", comment: "Abort alert detail"), action: String(localized: "Abort", comment: "Destructive alert button"), on: window) else { return }
            do { try await repo.git.abortOperation(state) } catch { present(error: error) }
            repo.notifyChanged()
        }
    }

    func selectStash() {
        stashSelected = true
        suppressSelection = true
        table.deselectAll(nil)
        suppressSelection = false
        stashRow.isSelected = true
        refreshDiff()
    }

    @objc func restoreStash() {
        guard let repo, let stash else { return }
        Task { await ChangesStash.pop(repo: repo, stash: stash, window: view.window) }
    }

    @objc func discardStash() {
        guard let repo, let stash else { return }
        Task { await ChangesStash.drop(repo: repo, stash: stash, window: view.window) }
    }
}
