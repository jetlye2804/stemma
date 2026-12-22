import AppKit

/// Right-click menu of the changed-files list: discard, ignore, copy paths, blame, reveal.
extension ChangesViewController {
    // MARK: - Context menu

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        let clicked = table.clickedRow
        let rows = clicked >= 0 && !table.selectedRowIndexes.contains(clicked) ? IndexSet(integer: clicked) : table.selectedRowIndexes
        menuFiles = menu === table.menu ? rows.compactMap { files.indices.contains($0) ? files[$0] : nil } : []
        guard !files.isEmpty else { return }
        func add(_ title: String, _ sel: Selector) { menu.addItem(withTitle: title, action: sel, keyEquivalent: "").target = self }
        let discardAll = { add(String(localized: "Discard All Changes…", comment: "File context menu item: discard every changed file"), #selector(self.discardAllFiles)) }
        guard let first = menuFiles.first else { return discardAll() }   // header or empty area of the list
        let n = menuFiles.count
        add(n == 1 ? String(localized: "Discard Changes…", comment: "File context menu item") : String(localized: "Discard \(n) Files…", comment: "File context menu item; number of files"), #selector(discardFiles))
        if n < files.count { discardAll() }
        menu.addItem(.separator())
        add(n == 1 ? String(localized: "Ignore File", comment: "File context menu item") : String(localized: "Ignore \(n) Files", comment: "File context menu item; number of files"), #selector(ignoreFiles))
        let ext = (first.path as NSString).pathExtension
        if n == 1, !ext.isEmpty { add(String(localized: "Ignore All .\(ext) Files", comment: "File context menu item; file extension"), #selector(ignoreExtension)) }
        menu.addItem(.separator())
        add(String(localized: "Copy Path", comment: "File context menu item"), #selector(copyPath))
        add(String(localized: "Copy Relative Path", comment: "File context menu item"), #selector(copyRelativePath))
        if n == 1, ![.untracked, .added, .deleted].contains(first.kind) {
            menu.addItem(.separator())
            add(String(localized: "Blame", comment: "File context menu item; shows who last changed each line"), #selector(blameFile))
        }
        menu.addItem(.separator())
        add(String(localized: "Show in Finder", comment: "File context menu item"), #selector(showInFinder))
        add(String(localized: "Open with Default App", comment: "File context menu item"), #selector(openFile))
    }

    private func url(_ f: FileChange) -> URL { repo!.url.appendingPathComponent(f.path) }

    @objc private func copyPath() {
        NSPasteboard.copy(menuFiles.map { url($0).path }.joined(separator: "\n"))
    }
    @objc private func copyRelativePath() {
        NSPasteboard.copy(menuFiles.map(\.path).joined(separator: "\n"))
    }
    @objc private func showInFinder() { NSWorkspace.shared.activateFileViewerSelecting(menuFiles.map(url)) }
    @objc private func openFile() { menuFiles.forEach { NSWorkspace.shared.open(url($0)) } }
    @objc private func blameFile() {
        guard let repo, let f = menuFiles.first else { return }
        HistoryBlameSheet.present(repo: repo, path: f.path, rev: nil, on: view.window)
    }

    @objc private func discardAllFiles() { menuFiles = files; discardFiles() }

    @objc private func discardFiles() {
        guard let repo, !menuFiles.isEmpty, let window = view.window else { return }
        let targets = menuFiles
        Task {
            guard await Alerts.confirm(
                targets.count == 1 ? String(localized: "Discard changes to “\((targets[0].path as NSString).lastPathComponent)”?", comment: "Alert title; file name") : String(localized: "Discard changes to \(targets.count) files?", comment: "Alert title; number of files"),
                String(localized: "Your changes will be lost. New files are moved to the Trash.", comment: "Discard alert detail"), action: String(localized: "Discard Changes", comment: "Destructive alert button"), on: window) else { return }
            do { try await repo.git.discard(targets) } catch { present(error: error) }
            repo.notifyChanged()
        }
    }

    @objc private func ignoreFiles() { ignore(menuFiles, patterns: menuFiles.map { Self.escape("/" + $0.path) }) }
    @objc private func ignoreExtension() {
        if let f = menuFiles.first { ignore([], patterns: ["*." + Self.escape((f.path as NSString).pathExtension)]) }
    }

    /// Escapes gitignore metacharacters (`* ? [ \`, leading `#`/`!`, trailing spaces).
    private static func escape(_ s: String) -> String {
        var out = ""
        for c in s { if "*?[\\".contains(c) { out.append("\\") }; out.append(c) }
        if out.hasPrefix("#") || out.hasPrefix("!") { out = "\\" + out }
        var trailing = 0
        while out.hasSuffix(" ") { out.removeLast(); trailing += 1 }
        return out + String(repeating: "\\ ", count: trailing)
    }

    /// Appends patterns to the root .gitignore (skipping duplicates). Tracked files stay tracked unless the user opts to untrack them.
    private func ignore(_ targets: [FileChange], patterns: [String]) {
        guard let repo else { return }
        let tracked = targets.filter { !$0.isUntracked }
        Task {
            var untrack = false
            if !tracked.isEmpty, let window = view.window {
                let r = await Alerts.ask(
                    tracked.count == 1 ? String(localized: "“\((tracked[0].path as NSString).lastPathComponent)” is already tracked", comment: "Alert title; file name")
                                       : String(localized: "\(tracked.count) of these files are already tracked", comment: "Alert title; number of files"),
                    String(localized: "Ignoring does not affect tracked files. Stop tracking them (the files stay on disk)?", comment: "Alert detail"),
                    buttons: [String(localized: "Stop Tracking and Ignore", comment: "Button title"), String(localized: "Ignore Only", comment: "Button title"), String(localized: "Cancel", comment: "Button title")],
                    on: window)
                if r == 2 { return }
                untrack = r == 0
            }
            do {
                try Self.append(patterns, to: repo.url.appendingPathComponent(".gitignore"))
                if untrack { try await repo.git.changesUntrack(tracked.map(\.path)) }
            } catch { present(error: error) }
            repo.notifyChanged()
        }
    }

    /// In-place append (no atomic replace, so symlinked .gitignore files survive).
    private static func append(_ patterns: [String], to file: URL) throws {
        let existing = (try? String(contentsOf: file, encoding: .utf8)) ?? ""
        let have = Set(existing.split(separator: "\n").map(String.init))
        let new = patterns.filter { !have.contains($0) }
        guard !new.isEmpty else { return }
        let text = (!existing.isEmpty && !existing.hasSuffix("\n") ? "\n" : "") + new.joined(separator: "\n") + "\n"
        if !FileManager.default.fileExists(atPath: file.path) { FileManager.default.createFile(atPath: file.path, contents: nil) }
        let h = try FileHandle(forWritingTo: file)
        defer { try? h.close() }
        try h.seekToEnd()
        try h.write(contentsOf: Data(text.utf8))
    }
}
