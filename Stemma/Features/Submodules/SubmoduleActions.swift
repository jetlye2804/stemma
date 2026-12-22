import AppKit

/// Sidebar menus and sheets for submodules.
@MainActor enum SubmoduleActions {
    private static func task(_ run: @escaping () async -> Void) -> () -> Void { { Task { await run() } } }
    private static func url(_ path: String, in repo: Repo) -> URL { repo.url.appendingPathComponent(path) }

    static func stateText(_ m: Submodule) -> String {
        switch m.state {
        case .current: String(localized: "Up to date", comment: "Submodule state")
        case .uninitialized: String(localized: "Not initialized — choose Update to download it", comment: "Submodule state")
        case .modified: String(localized: "Checked out at a different commit than the one recorded", comment: "Submodule state")
        case .conflicted: String(localized: "Merge conflict", comment: "Submodule state")
        }
    }

    static func entries(for m: Submodule, repo: Repo, window: NSWindow?) -> [WorktreeMenu.Entry] {
        let ready = m.state != .uninitialized
        return [
            .item(title: String(localized: "Open", comment: "Submodule menu item: open in a tab"), symbol: "arrow.up.forward.app", enabled: ready, run: task { await open(m, repo: repo, window: window) }),
            .item(title: ready ? String(localized: "Update to Recorded Commit", comment: "Submodule menu item") : String(localized: "Initialize and Update", comment: "Submodule menu item"),
                  symbol: "arrow.triangle.2.circlepath", enabled: true, run: task { await update(repo: repo, path: m.path, window: window) }),
            .separator,
            .item(title: String(localized: "Show in Finder", comment: "Submodule menu item"), symbol: "folder", enabled: true,
                  run: { NSWorkspace.shared.activateFileViewerSelecting([url(m.path, in: repo)]) }),
            .item(title: String(localized: "Copy Path", comment: "Submodule menu item"), symbol: "doc.on.doc", enabled: true,
                  run: { NSPasteboard.copy(m.path) }),
            .separator,
            .item(title: String(localized: "Remove Submodule…", comment: "Submodule menu item"), symbol: "trash", enabled: true, run: task { await remove(m, repo: repo, window: window) }),
        ]
    }

    static func sectionEntries(repo: Repo, window: NSWindow?, hasAny: Bool) -> [WorktreeMenu.Entry] {
        [
            .item(title: String(localized: "Add Submodule…", comment: "Submodule section menu item"), symbol: "plus.circle", enabled: true, run: task { await add(repo: repo, window: window) }),
            .item(title: String(localized: "Update All Submodules", comment: "Submodule section menu item"), symbol: "arrow.triangle.2.circlepath", enabled: hasAny,
                  run: task { await update(repo: repo, path: nil, window: window) }),
        ]
    }

    /// Opens the submodule as its own repository tab.
    static func open(_ m: Submodule, repo: Repo, window: NSWindow?) async {
        guard m.state != .uninitialized else { return }
        do { Workspace.shared.open(try await RepoStore.shared.add(path: url(m.path, in: repo).path)) }
        catch { await Alerts.fail(String(localized: "Couldn't open submodule", comment: "Alert title"), error, on: window) }
    }

    static func update(repo: Repo, path: String?, window: NSWindow?) async {
        do {
            try await SyncCoordinator.shared.perform(String(localized: "Updating submodules…", comment: "Sync progress title"), repo: repo) { g, p in
                try await g.submoduleUpdate(path, onProgress: p)
            }
        } catch { await Alerts.fail(String(localized: "Couldn't update submodules", comment: "Alert title"), error, on: window) }
    }

    /// Folder name git would pick for `url` ("https://host/a/lib.git" -> "lib").
    nonisolated static func defaultPath(for url: String) -> String {
        var last = url.trimmingCharacters(in: CharacterSet(charactersIn: "/ ")).split(whereSeparator: { $0 == "/" || $0 == ":" }).last.map(String.init) ?? ""
        if last.hasSuffix(".git") { last = String(last.dropLast(4)) }
        return last
    }

    static func add(repo: Repo, window: NSWindow?) async {
        let sheet = BranchSheet(heading: String(localized: "Add Submodule", comment: "Sheet title or primary button"), primary: String(localized: "Add Submodule", comment: "Sheet title or primary button"), width: 500)
        let urlField = BranchActions.textField("https://github.com/owner/repo.git", delegate: sheet)
        let pathField = BranchActions.textField("", delegate: sheet)
        urlField.setAccessibilityIdentifier("submodule.url")
        pathField.setAccessibilityIdentifier("submodule.path")
        sheet.addRow(String(localized: "Repository URL:", comment: "Form label"), urlField)
        sheet.addRow(String(localized: "Folder:", comment: "Form label"), pathField)
        sheet.focus = urlField
        func values() -> (url: String, path: String) {
            let u = urlField.stringValue.trimmingCharacters(in: .whitespaces)
            let p = pathField.stringValue.trimmingCharacters(in: CharacterSet(charactersIn: "/ "))
            return (u, p.isEmpty ? defaultPath(for: u) : p)
        }
        sheet.validate = {
            let v = values()
            pathField.placeholderString = defaultPath(for: v.url)   // used when the folder field is left empty
            if v.url.isEmpty || v.path.isEmpty { return .init(text: "", level: .error) }
            if FileManager.default.fileExists(atPath: url(v.path, in: repo).path) {
                return .init(text: String(localized: "“\(v.path)” already exists in this repository.", comment: "Validation message in a sheet; folder path"), level: .error)
            }
            return .init(text: String(localized: "The repository is cloned into “\(v.path)” and the change is staged. Commit to finish.", comment: "Validation message in a sheet; folder path"))
        }
        sheet.onPrimary = {
            let v = values()
            Task {
                do {
                    try await SyncCoordinator.shared.perform(String(localized: "Adding submodule…", comment: "Sync progress title"), repo: repo) { g, p in
                        try await g.submoduleAdd(url: v.url, path: v.path, onProgress: p)
                    }
                } catch { await Alerts.fail(String(localized: "Couldn't add submodule", comment: "Alert title"), error, on: window) }
            }
        }
        BranchUI.presentSheet(sheet, on: window)
    }

    static func remove(_ m: Submodule, repo: Repo, window: NSWindow?) async {
        let r = await Alerts.ask(String(localized: "Remove submodule “\(m.path)”?", comment: "Alert title; submodule path"),
                                   String(localized: "Its folder is deleted, including any changes in it that were not pushed. The removal is staged; commit to finish.", comment: "Alert detail"),
                                   buttons: [String(localized: "Remove", comment: "Button or title text"), String(localized: "Cancel", comment: "Alert button")], destructive: true, on: window)
        guard r == 0 else { return }
        do { try await repo.git.submoduleRemove(path: m.path) }
        catch { await Alerts.fail(String(localized: "Couldn't remove submodule", comment: "Alert title"), error, on: window) }
        repo.notifyChanged()
    }
}

/// Sidebar menus and sheets for subtrees.
@MainActor enum SubtreeActions {
    private static func task(_ run: @escaping () async -> Void) -> () -> Void { { Task { await run() } } }

    static func entries(for s: Subtree, repo: Repo, window: NSWindow?) -> [WorktreeMenu.Entry] {
        [
            .item(title: String(localized: "Pull from “\(s.ref)”", comment: "Subtree menu item; branch name"), symbol: "arrow.down.circle", enabled: true, run: task { await pull(s, repo: repo, window: window) }),
            .item(title: String(localized: "Push to “\(s.ref)”…", comment: "Subtree menu item; branch name"), symbol: "arrow.up.circle", enabled: true, run: task { await push(s, repo: repo, window: window) }),
            .separator,
            .item(title: String(localized: "Show in Finder", comment: "Submodule menu item"), symbol: "folder", enabled: true,
                  run: { NSWorkspace.shared.activateFileViewerSelecting([repo.url.appendingPathComponent(s.prefix)]) }),
            .item(title: String(localized: "Copy Repository URL", comment: "Subtree menu item"), symbol: "doc.on.doc", enabled: true,
                  run: { NSPasteboard.copy(s.url) }),
            .separator,
            .item(title: String(localized: "Stop Tracking", comment: "Subtree menu item: remove from the list, keep the files"), symbol: "minus.circle", enabled: true, run: task {
                do { try await repo.git.subtreeUntrack(prefix: s.prefix) }
                catch { await Alerts.fail(String(localized: "Couldn't stop tracking the subtree", comment: "Alert title"), error, on: window) }
                repo.notifyChanged()
            }),
        ]
    }

    static func sectionEntries(repo: Repo, window: NSWindow?) -> [WorktreeMenu.Entry] {
        [.item(title: String(localized: "Add Subtree…", comment: "Subtree section menu item"), symbol: "plus.circle", enabled: true, run: task { await add(repo: repo, window: window) })]
    }

    static func add(repo: Repo, window: NSWindow?) async {
        let sheet = BranchSheet(heading: String(localized: "Add Subtree", comment: "Sheet title or primary button"), primary: String(localized: "Add Subtree", comment: "Sheet title or primary button"), width: 500)
        let urlField = BranchActions.textField("https://github.com/owner/repo.git", delegate: sheet)
        let refField = BranchActions.textField("main", "main", delegate: sheet)
        let prefixField = BranchActions.textField("vendor/lib", delegate: sheet)
        let squash = NSButton(checkboxWithTitle: String(localized: "Squash its history into one commit", comment: "Checkbox in the Add Subtree sheet"), target: sheet, action: #selector(BranchSheet.changed(_:)))
        squash.state = .on
        urlField.setAccessibilityIdentifier("subtree.url")
        prefixField.setAccessibilityIdentifier("subtree.prefix")
        sheet.addRow(String(localized: "Repository URL:", comment: "Form label"), urlField)
        sheet.addRow(String(localized: "Branch:", comment: "Label text"), refField)
        sheet.addRow(String(localized: "Folder:", comment: "Form label"), prefixField)
        sheet.addRow("", squash)
        sheet.focus = urlField
        func value() -> Subtree {
            Subtree(prefix: prefixField.stringValue.trimmingCharacters(in: CharacterSet(charactersIn: "/ ")), url: urlField.stringValue.trimmingCharacters(in: .whitespaces),
                    ref: refField.stringValue.trimmingCharacters(in: .whitespaces), squash: squash.state == .on)
        }
        func exists(_ s: Subtree) -> Bool { FileManager.default.fileExists(atPath: repo.url.appendingPathComponent(s.prefix).path) }
        sheet.validate = {
            let s = value()
            if s.url.isEmpty || s.ref.isEmpty || s.prefix.isEmpty { return .init(text: "", level: .error) }
            if await repo.git.subtrees().contains(where: { $0.prefix == s.prefix }) {
                return .init(text: String(localized: "“\(s.prefix)” is already listed as a subtree.", comment: "Validation message in a sheet; folder path"), level: .error)
            }
            if exists(s) {
                return .init(text: String(localized: "“\(s.prefix)” already exists. It is listed as an existing subtree; nothing is downloaded now.", comment: "Validation message in a sheet; folder path"))
            }
            if (try? await repo.git.status())?.files.contains(where: { !$0.isUntracked }) == true {
                return .init(text: String(localized: "Commit or stash your changes first: adding a subtree needs a clean working tree.", comment: "Validation message in a sheet"), level: .error)
            }
            return .init(text: String(localized: "The files of “\(s.ref)” are imported into “\(s.prefix)” as a new commit.", comment: "Validation message in a sheet; branch name, folder path"))
        }
        sheet.onPrimary = {
            let s = value(), existing = exists(s)
            Task {
                do {
                    if existing { try await repo.git.subtreeTrack(s); repo.notifyChanged() } else {
                        try await SyncCoordinator.shared.perform(String(localized: "Adding subtree…", comment: "Sync progress title"), repo: repo) { g, p in try await g.subtreeAdd(s, onProgress: p) }
                    }
                } catch { await Alerts.fail(String(localized: "Couldn't add subtree", comment: "Alert title"), error, on: window) }
            }
        }
        BranchUI.presentSheet(sheet, on: window)
    }

    static func pull(_ s: Subtree, repo: Repo, window: NSWindow?) async {
        do {
            try await SyncCoordinator.shared.perform(String(localized: "Pulling subtree…", comment: "Sync progress title"), repo: repo) { g, p in try await g.subtreePull(s, onProgress: p) }
        } catch { await BranchActions.handleFailure(String(localized: "Subtree pull failed", comment: "Alert title"), error, repo: repo, window: window) }
    }

    static func push(_ s: Subtree, repo: Repo, window: NSWindow?) async {
        let r = await Alerts.ask(String(localized: "Push “\(s.prefix)” to “\(s.ref)”?", comment: "Alert title; folder path, branch name"),
                                   String(localized: "The commits that changed this folder are pushed to \(s.url).", comment: "Alert detail; repository URL"),
                                   buttons: [String(localized: "Push", comment: "Alert button"), String(localized: "Cancel", comment: "Alert button")], style: .informational, on: window)
        guard r == 0 else { return }
        do {
            try await SyncCoordinator.shared.perform(String(localized: "Pushing subtree…", comment: "Sync progress title"), repo: repo) { g, p in try await g.subtreePush(s, onProgress: p) }
        } catch { await Alerts.fail(String(localized: "Subtree push failed", comment: "Alert title"), error, on: window) }
    }
}
