import AppKit

/// Line-level commit selection in the diff: which changed lines are ticked, and discarding the selected ones.
extension ChangesViewController {
    // MARK: - Line selection

    /// Whole-file only for: no commits yet, merge/rebase in progress, conflicts, renames, deletions, images (binary).
    func lineSelectable(_ f: FileChange) -> Bool {
        headSHA != nil && opState == .none && conflicts.isEmpty && !f.isConflicted && f.oldPath == nil
            && [.modified, .added, .untracked].contains(f.kind) && !DiffView.isImage(f.path)
    }

    func checkState(_ f: FileChange) -> NSControl.StateValue {
        guard checked.contains(f.path) else { return .off }
        return !(partial[f.path] ?? []).isEmpty && lineSelectable(f) ? .mixed : .on
    }

    /// Selection for a freshly loaded diff. Un-ticked lines are found by content + neighbours; `missing` = stored ones that vanished.
    private func selection(for patch: FilePatch, path: String) -> (sel: DiffLineSelection, missing: Bool) {
        let n = patch.changeCount
        guard checked.contains(path) else { return (DiffLineSelection(changeCount: n, unselected: Set(0..<n), ties: patch.ties), false) }
        let r = patch.resolve(partial[path] ?? [])
        return (DiffLineSelection(changeCount: n, unselected: r.unselected, ties: patch.ties), !r.missing.isEmpty)
    }

    func adopt(_ patch: FilePatch, data: Data, for f: FileChange) -> DiffLineSelection {
        let (picked, stale) = selection(for: patch, path: f.path)
        #if DEBUG
        var sel = picked
        // snapshot runs: `-snapshotUnselect 1,2,5` pre-unticks change indices of the shown file
        if let s = UserDefaults.standard.string(forKey: "snapshotUnselect"), sel.unselected.isEmpty {
            sel.unselected = Set(s.split(separator: ",").compactMap { Int($0) }.filter { $0 < sel.changeCount })
        }
        #else
        let sel = picked
        #endif
        shownPatch = (f.path, patch, data)
        if stale { staleFiles.insert(f.path); updateChrome() }   // keep the stored keys; never silently re-tick
        else {
            staleFiles.remove(f.path)
            if checked.contains(f.path) { storeSelection(sel, path: f.path, patch: patch) }
        }
        return sel
    }

    /// Mirrors a line selection into the file checkbox state: none ticked -> off, some -> mixed, all -> on.
    private func storeSelection(_ sel: DiffLineSelection, path: String, patch: FilePatch) {
        staleFiles.remove(path)
        let keys = patch.keys
        partial[path] = sel.unselected.isEmpty ? nil : Set(sel.unselected.map { keys[$0] })
        if !keys.isEmpty && sel.unselected.count == keys.count { checked.remove(path) } else { checked.insert(path) }
        if let i = files.firstIndex(where: { $0.path == path }) {
            (table.view(atColumn: 0, row: i, makeIfNecessary: false) as? ChangesFileCell)?.checkbox.state = checkState(files[i])
        }
        updateChrome()
    }

    func lineSelectionChanged(_ sel: DiffLineSelection) {
        guard let (path, patch, _) = shownPatch else { return }
        storeSelection(sel, path: path, patch: patch)
    }

    /// File checkbox changed: push the new selection into the visible diff.
    func syncDiffSelection() {
        guard let (path, patch, _) = shownPatch else { return }
        diffView.setLineSelection(selection(for: patch, path: path).sel)
    }

    func discardSelectedLines(_ sel: DiffLineSelection) {
        guard let repo, let window = view.window, let (path, patch, shown) = shownPatch, !staleFiles.contains(path),
              let file = files.first(where: { $0.path == path }), patch.patch(unselected: sel.unselected, mode: .discard) != nil else { return }
        let n = sel.changeCount - sel.unselected.count
        Task {
            guard await Alerts.confirm(
                String(localized: "Discard \(n) selected lines in “\((path as NSString).lastPathComponent)”?", comment: "Alert title; number of changed lines; file name"),
                String(localized: "These changes will be removed from the file and cannot be recovered. Lines that are not selected are kept.", comment: "Discard selected lines alert detail"),
                action: String(localized: "Discard Lines", comment: "Destructive alert button"), on: window) else { return }
            do {
                // Re-diff right before applying: refuse if the file is no longer exactly what the user was looking at.
                let fresh = try await repo.git.changesFileDiffData(file, hasHead: true)
                guard fresh == shown, let p = FilePatch.parse(fresh), let text = p.patch(unselected: sel.unselected, mode: .discard) else { throw ChangesPartialError(path: path) }
                try await repo.git.changesReverseApplyToWorktree(text)
            } catch { present(error: error) }
            repo.notifyChanged()
        }
    }
}
