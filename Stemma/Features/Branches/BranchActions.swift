import AppKit

/// Branch / tag / worktree operations with their sheets. Used by the menu (below) and the branch popover.
@MainActor enum BranchActions {
    // MARK: Helpers

    static func localNames(_ all: [Branch]) -> [String] { all.filter { !$0.isRemote }.map(\.name) }

    /// After merge/rebase/pull/etc. throws: conflicts -> ConflictsSheet, otherwise show the error.
    static func handleFailure(_ title: String, _ error: Error, repo: Repo, window: NSWindow?) async {
        let state = await repo.git.operationState()
        let conflicts = (try? await repo.git.status())?.conflicted ?? []
        repo.notifyChanged()
        if state != .none || !conflicts.isEmpty, let w = window ?? BranchUI.mainWindow {
            ConflictsSheet.present(repo: repo, on: w)
        } else {
            await Alerts.fail(title, error, on: window)
        }
    }

    static func textField(_ placeholder: String, _ value: String = "", delegate: NSTextFieldDelegate) -> NSTextField {
        let f = NSTextField(string: value)
        f.placeholderString = placeholder
        f.delegate = delegate
        return f
    }

    static func popup(_ items: [String], select: String?, target: AnyObject, action: Selector) -> NSPopUpButton {
        let p = NSPopUpButton(frame: .zero, pullsDown: false)
        p.addItems(withTitles: items)
        if let select, items.contains(select) { p.selectItem(withTitle: select) }
        p.target = target
        p.action = action
        return p
    }

    // MARK: Checkout

    /// Runs a branch operation while the toolbar branch button shows a spinner and `title` (not modal: the window stays usable).
    static func busy<T>(_ title: String, repo: Repo, _ op: () async throws -> T) async rethrows -> T {
        let nc = NotificationCenter.default
        nc.post(name: .branchBusyDidChange, object: repo.path, userInfo: ["title": title])
        defer { nc.post(name: .branchBusyDidChange, object: repo.path) }
        return try await op()
    }

    /// Switches to `b`. With uncommitted changes asks GitHub-Desktop style: leave (stash) / bring / cancel.
    static func switchTo(_ b: Branch, repo: Repo, window: NSWindow?) async {
        guard !b.isCurrent else { return }
        let git = repo.git
        let all = (try? await git.branches()) ?? []
        let local = b.isRemote ? b.name.split(separator: "/", maxSplits: 1).last.map(String.init) ?? b.name : b.name
        var useLocal = false
        var alt: String?   // new tracking branch name when a same-named local branch tracks something else
        if b.isRemote, let existing = all.first(where: { !$0.isRemote && $0.name == local }) {
            if existing.upstream == b.name { useLocal = true } else {
                let remote = b.name.split(separator: "/").first.map(String.init) ?? "remote"
                let r = await Alerts.ask(String(localized: "A local branch “\(BranchUI.short(local))” already exists", comment: "Alert text"),
                                           String(localized: "It doesn't track “\(b.name)”. Switch to the existing local branch, or create “\(local)-\(remote)” tracking “\(b.name)”?", comment: "User-visible text in branch, sync or conflict UI"),
                                           buttons: [String(localized: "Switch to “\(BranchUI.short(local))”", comment: "Button or title text"), String(localized: "Create “\(BranchUI.short(local + "-" + remote))”", comment: "User-visible text in branch, sync or conflict UI"), String(localized: "Cancel", comment: "User-visible text in branch, sync or conflict UI")], on: window)
                switch r { case 0: useLocal = true; case 1: alt = "\(local)-\(remote)"; default: return }
            }
        }
        let switching = String(localized: "Switching to \(alt ?? local)…", comment: "Toolbar branch button while a checkout runs; branch name")
        func doSwitch() async throws {
            try await busy(switching, repo: repo) {
                if let alt { try await git.run("switch", "-c", alt, "--track", b.name) }
                else if b.isRemote && !useLocal { try await git.checkoutRemote(b.name) } else { try await git.checkout(useLocal ? local : b.name) }
            }
        }
        let st = try? await git.status()
        let current = st?.branch
        do {
            if st?.files.contains(where: { !$0.isUntracked }) == true {
                let cur = BranchUI.short(current ?? String(localized: "detached HEAD", comment: "User-visible text in branch, sync or conflict UI")), target = BranchUI.short(local)
                let r = await Alerts.ask(String(localized: "You have changes on “\(cur)”", comment: "Alert text"),
                                           String(localized: "Switching to “\(target)”: do you want to leave your changes on “\(cur)” (stashed, and restorable from the Changes tab) or bring them with you?", comment: "User-visible text in branch, sync or conflict UI"),
                                           buttons: [String(localized: "Leave my changes on \(cur)", comment: "Button or title text"), String(localized: "Bring my changes to \(target)", comment: "User-visible text in branch, sync or conflict UI"), String(localized: "Cancel", comment: "User-visible text in branch, sync or conflict UI")], on: window)
                switch r {
                case 0:
                    try await busy(switching, repo: repo) { try await git.stash(message: "!!GitHub_Desktop\(current ?? "HEAD")", includeUntracked: true) }
                    do { try await doSwitch() } catch {
                        _ = try? await git.run("stash", "pop")   // put changes back, then report
                        throw error
                    }
                case 1: try await doSwitch()
                default: return
                }
            } else {
                try await doSwitch()
            }
            repo.notifyChanged()
        } catch {
            repo.notifyChanged()
            await Alerts.fail(String(localized: "Couldn't switch to “\(local)”", comment: "Alert text"), error, on: window)
        }
    }

    // MARK: New / rename / delete

    static func newBranch(repo: Repo, window: NSWindow?, from: String? = nil) async {
        let git = repo.git
        let all = (try? await git.branches()) ?? []
        let current = await git.currentBranch()
        var starts = all.map(\.name)
        if current == nil { starts.insert("HEAD", at: 0) }
        let taken = Set(localNames(all))
        let sheet = BranchSheet(heading: String(localized: "New Branch", comment: "Sheet title or primary button"), primary: String(localized: "Create Branch", comment: "Sheet title or primary button"))
        let name = textField("feature/my-change", delegate: sheet)
        let start = popup(starts, select: from ?? current ?? "HEAD", target: sheet, action: #selector(BranchSheet.changed(_:)))
        let switchBox = NSButton(checkboxWithTitle: String(localized: "Switch to the new branch", comment: "Checkbox label"), target: nil, action: nil)
        switchBox.state = .on
        sheet.addRow(String(localized: "Name:", comment: "Label text"), name)
        sheet.addRow(String(localized: "Start point:", comment: "Label text"), start)
        sheet.addRow("", switchBox)
        sheet.focus = name
        sheet.validate = {
            let n = name.stringValue.trimmingCharacters(in: .whitespaces)
            if n.isEmpty { return .init(text: "", level: .error) }
            if taken.contains(n) { return .init(text: String(localized: "A branch named “\(n)” already exists.", comment: "Validation message in a sheet"), level: .error) }
            if await !git.isValidRefName(n) { return .init(text: String(localized: "“\(n)” is not a valid branch name.", comment: "Validation message in a sheet"), level: .error) }
            return .init(text: String(localized: "Creates “\(n)” from “\(start.titleOfSelectedItem ?? "HEAD")”.", comment: "Validation message in a sheet"), level: .ok)
        }
        sheet.onPrimary = {
            let n = name.stringValue.trimmingCharacters(in: .whitespaces), s = start.titleOfSelectedItem
            let sw = switchBox.state == .on
            Task {
                do {
                    try await busy(String(localized: "Creating \(n)…", comment: "Toolbar branch button while a branch is created; branch name"), repo: repo) { try await git.createBranch(n, from: s, checkout: sw) }
                    repo.notifyChanged()
                }
                catch { await Alerts.fail(String(localized: "Couldn't create branch", comment: "Alert text"), error, on: window) }
            }
        }
        BranchUI.presentSheet(sheet, on: window)
    }

    static func rename(repo: Repo, window: NSWindow?, branch: String? = nil) async {
        let git = repo.git
        let cur = await git.currentBranch()
        guard let old = branch ?? cur else {
            await Alerts.ask(String(localized: "No branch to rename", comment: "Alert text"), String(localized: "HEAD is detached.", comment: "User-visible text in branch, sync or conflict UI"), on: window); return
        }
        let taken = Set(localNames((try? await git.branches()) ?? []))
        let sheet = BranchSheet(heading: String(localized: "Rename “\(BranchUI.short(old, 30))”", comment: "Sheet title or primary button"), primary: String(localized: "Rename", comment: "Sheet title or primary button"))
        let name = textField(String(localized: "New name", comment: "User-visible text in branch, sync or conflict UI"), old, delegate: sheet)
        sheet.addRow(String(localized: "New name:", comment: "Label text"), name)
        sheet.focus = name
        sheet.validate = {
            let n = name.stringValue.trimmingCharacters(in: .whitespaces)
            if n.isEmpty || n == old { return .init(text: "", level: .error) }
            if taken.contains(n) { return .init(text: String(localized: "A branch named “\(n)” already exists.", comment: "Validation message in a sheet"), level: .error) }
            if await !git.isValidRefName(n) { return .init(text: String(localized: "“\(n)” is not a valid branch name.", comment: "Validation message in a sheet"), level: .error) }
            return nil
        }
        sheet.onPrimary = {
            let n = name.stringValue.trimmingCharacters(in: .whitespaces)
            Task {
                do { try await git.renameBranch(old, to: n); repo.notifyChanged() }
                catch { await Alerts.fail(String(localized: "Couldn't rename branch", comment: "Alert text"), error, on: window) }
            }
        }
        BranchUI.presentSheet(sheet, on: window)
    }

    /// `branch == nil` asks which local branch (menu action).
    static func delete(repo: Repo, window: NSWindow?, branch: Branch? = nil) async {
        let git = repo.git
        let all = (try? await git.branches()) ?? []
        guard let branch else {
            let candidates = all.filter { !$0.isRemote && !$0.isCurrent }.map(\.name)
            guard !candidates.isEmpty else { await Alerts.ask(String(localized: "No other local branches", comment: "Alert text"), String(localized: "The current branch can't be deleted.", comment: "User-visible text in branch, sync or conflict UI"), on: window); return }
            let sheet = BranchSheet(heading: String(localized: "Delete Branch", comment: "Sheet title or primary button"), primary: String(localized: "Continue", comment: "Sheet title or primary button"))
            let p = popup(candidates, select: nil, target: sheet, action: #selector(BranchSheet.changed(_:)))
            sheet.addRow(String(localized: "Branch:", comment: "Label text"), p)
            sheet.onPrimary = {
                if let b = all.first(where: { $0.name == p.titleOfSelectedItem && !$0.isRemote }) { Task { await delete(repo: repo, window: window, branch: b) } }
            }
            BranchUI.presentSheet(sheet, on: window)
            return
        }
        guard !branch.isRemote else { return }
        guard !branch.isCurrent else {
            await Alerts.ask(String(localized: "Can't delete the current branch", comment: "Alert text"), String(localized: "Switch to another branch first.", comment: "User-visible text in branch, sync or conflict UI"), on: window); return
        }
        let remoteName = branch.upstream ?? "origin/\(branch.name)"
        let hasRemote = all.contains { $0.isRemote && $0.name == remoteName }
        let box = NSButton(checkboxWithTitle: String(localized: "Also delete “\(remoteName)” on the remote", comment: "Checkbox label"), target: nil, action: nil)
        box.isHidden = !hasRemote
        if hasRemote { box.sizeToFit() }
        // Same test as `git branch -d`: merged into its upstream when that exists, else into HEAD. One alert instead of two.
        let target = branch.upstream.flatMap { u in all.contains { $0.isRemote && $0.name == u } ? u : nil } ?? "HEAD"
        let merged = (try? await git.runRaw(["merge-base", "--is-ancestor", "refs/heads/\(branch.name)", target]))?.status == 0
        let short = BranchUI.short(branch.name, 30)
        let r = await Alerts.ask(merged ? String(localized: "Delete branch “\(short)”?", comment: "Alert text")
                                        : String(localized: "“\(short)” isn't fully merged", comment: "Alert text"),
                                 merged ? String(localized: "This deletes the local branch.", comment: "User-visible text in branch, sync or conflict UI")
                                        : String(localized: "Commits that exist only on this branch will become unreachable (recoverable via reflog for a while).", comment: "User-visible text in branch, sync or conflict UI"),
                                 buttons: [merged ? String(localized: "Delete", comment: "Button or title text") : String(localized: "Delete Anyway", comment: "Button or title text"),
                                           String(localized: "Cancel", comment: "User-visible text in branch, sync or conflict UI")], destructive: true, accessory: hasRemote ? box : nil, on: window)
        guard r == 0 else { return }
        let deleting = String(localized: "Deleting \(branch.name)…", comment: "Toolbar branch button while a branch is deleted; branch name")
        do {
            do { try await busy(deleting, repo: repo) { try await git.deleteBranch(branch.name, force: !merged) } } catch {
                guard error.localizedDescription.contains("not fully merged") else { throw error }
                let f = await Alerts.ask(String(localized: "“\(BranchUI.short(branch.name, 30))” isn't fully merged", comment: "Alert text"),
                                           String(localized: "Commits that exist only on this branch will become unreachable (recoverable via reflog for a while).", comment: "User-visible text in branch, sync or conflict UI"),
                                           buttons: [String(localized: "Delete Anyway", comment: "Button or title text"), String(localized: "Cancel", comment: "User-visible text in branch, sync or conflict UI")], destructive: true, on: window)
                guard f == 0 else { return }
                try await busy(deleting, repo: repo) { try await git.deleteBranch(branch.name, force: true) }
            }
            if hasRemote, box.state == .on {
                let parts = remoteName.split(separator: "/", maxSplits: 1).map(String.init)
                if parts.count == 2 { try await busy(deleting, repo: repo) { try await git.deleteRemoteBranch(remote: parts[0], parts[1]) } }
            }
            repo.notifyChanged()
        } catch {
            repo.notifyChanged()
            await Alerts.fail(String(localized: "Couldn't delete branch", comment: "Alert text"), error, on: window)
        }
    }

    // MARK: Merge / rebase

    private static func baseSheet(heading: String, primary: String, repo: Repo, window: NSWindow?, preselect: String?,
                                  preview: @escaping (GitClient, String, String) async -> BranchSheet.Status,
                                  run: @escaping (GitClient, String) async throws -> Void, busyTitle: String, failTitle: String) async {
        let git = repo.git
        guard let current = await git.currentBranch() else {
            await Alerts.ask(String(localized: "Check out a branch first", comment: "Alert text"), String(localized: "HEAD is detached.", comment: "User-visible text in branch, sync or conflict UI"), on: window); return
        }
        let others = ((try? await git.branches()) ?? []).filter { $0.name != current }.map(\.name)
        guard !others.isEmpty else { await Alerts.ask(String(localized: "No other branches", comment: "Alert text"), on: window); return }
        let sheet = BranchSheet(heading: heading, primary: primary, width: 500)
        let p = popup(others, select: preselect, target: sheet, action: #selector(BranchSheet.changed(_:)))
        sheet.addRow(String(localized: "Branch:", comment: "Label text"), p)
        sheet.validate = { await preview(git, p.titleOfSelectedItem ?? "", current) }
        sheet.onPrimary = {
            let x = p.titleOfSelectedItem ?? ""
            Task {
                do { try await busy(busyTitle, repo: repo) { try await run(git, x) }; repo.notifyChanged() }
                catch { await handleFailure(failTitle, error, repo: repo, window: window) }
            }
        }
        BranchUI.presentSheet(sheet, on: window)
    }

    static func merge(repo: Repo, window: NSWindow?, preselect: String? = nil) async {
        await baseSheet(heading: String(localized: "Merge into Current Branch", comment: "Sheet title or primary button"), primary: String(localized: "Merge", comment: "Sheet title or primary button"), repo: repo, window: window, preselect: preselect,
                        preview: { git, x, cur in
            let n = await git.commitCount("HEAD..\(x)")
            if n == 0 { return .init(text: String(localized: "“\(x)” has no commits that aren't already in “\(cur)”. Nothing to merge.", comment: "Validation message in a sheet"), level: .error) }
            let text = String(localized: "This will merge \(n) commits from “\(x)” into “\(cur)”.", comment: "User-visible text in branch, sync or conflict UI")
            guard let files = await git.mergeConflicts(with: x) else { return .init(text: text) }
            if files.isEmpty { return .init(text: text, level: .ok) }
            return .init(text: String(localized: "\(text) There will be conflicts in \(files.count) files.", comment: "Validation message in a sheet"), level: .warn, files: files)
        }, run: { git, x in try await git.merge(x) }, busyTitle: String(localized: "Merging…", comment: "User-visible text in branch, sync or conflict UI"), failTitle: String(localized: "Merge failed", comment: "Alert title when a merge fails"))
    }

    static func rebase(repo: Repo, window: NSWindow?, base: String? = nil) async {
        await baseSheet(heading: String(localized: "Rebase Current Branch", comment: "Sheet title or primary button"), primary: String(localized: "Rebase", comment: "Sheet title or primary button"), repo: repo, window: window, preselect: base,
                        preview: { git, x, cur in
            let n = await git.commitCount("\(x)..HEAD")
            let behind = await git.commitCount("HEAD..\(x)")
            if behind == 0 { return .init(text: String(localized: "“\(cur)” already contains everything in “\(x)”. Nothing to rebase.", comment: "Validation message in a sheet"), level: .error) }
            var text = String(localized: "This will replay \(n) commits of “\(cur)” on top of “\(x)”.", comment: "User-visible text in branch, sync or conflict UI")
            if (try? await git.status())?.upstream != nil { text = String(localized: "\(text) Pushing afterwards will require a force push (with lease).", comment: "Rebase preview note appended to the previous sentence") }
            return .init(text: text)
        }, run: { git, x in try await git.rebase(onto: x) }, busyTitle: String(localized: "Rebasing…", comment: "User-visible text in branch, sync or conflict UI"), failTitle: String(localized: "Rebase failed", comment: "Alert title when a rebase fails"))
    }

    // MARK: Tags

    static func newTag(repo: Repo, window: NSWindow?) async {
        let git = repo.git
        let taken = Set((try? await git.tags()) ?? [])
        let sheet = BranchSheet(heading: String(localized: "New Tag on HEAD", comment: "Sheet title or primary button"), primary: String(localized: "Create Tag", comment: "Sheet title or primary button"))
        let name = textField("v1.0.0", delegate: sheet)
        let msg = textField(String(localized: "Optional message (creates an annotated tag)", comment: "User-visible text in branch, sync or conflict UI"), delegate: sheet)
        sheet.addRow(String(localized: "Name:", comment: "Label text"), name)
        sheet.addRow(String(localized: "Message:", comment: "Label text"), msg)
        sheet.focus = name
        sheet.validate = {
            let n = name.stringValue.trimmingCharacters(in: .whitespaces)
            if n.isEmpty { return .init(text: "", level: .error) }
            if taken.contains(n) { return .init(text: String(localized: "A tag named “\(n)” already exists.", comment: "Validation message in a sheet"), level: .error) }
            if await !git.isValidRefName(n, tag: true) { return .init(text: String(localized: "“\(n)” is not a valid tag name.", comment: "Validation message in a sheet"), level: .error) }
            return nil
        }
        sheet.onPrimary = {
            let n = name.stringValue.trimmingCharacters(in: .whitespaces)
            let m = msg.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
            Task {
                do { try await git.createTag(n, message: m.isEmpty ? nil : m); repo.notifyChanged() }
                catch { await Alerts.fail(String(localized: "Couldn't create tag", comment: "Alert text"), error, on: window) }
            }
        }
        BranchUI.presentSheet(sheet, on: window)
    }

    static func checkoutTag(_ tag: String, repo: Repo, window: NSWindow?) async {
        do {
            try await busy(String(localized: "Checking out \(tag)…", comment: "Toolbar branch button while a tag is checked out; tag name"), repo: repo) { try await repo.git.checkoutDetached(tag) }
            repo.notifyChanged()
        }
        catch { await Alerts.fail(String(localized: "Couldn't check out “\(tag)”", comment: "Alert text"), error, on: window) }
    }

    static func pushTag(_ tag: String, repo: Repo, window: NSWindow?) async {
        do { try await repo.git.pushTag(tag); repo.notifyChanged() }
        catch { await Alerts.fail(String(localized: "Couldn't push “\(tag)”", comment: "Alert text"), error, on: window) }
    }

    static func deleteTag(_ tag: String, repo: Repo, window: NSWindow?) async {
        let r = await Alerts.ask(String(localized: "Delete tag “\(tag)”?", comment: "Alert text"), String(localized: "This only deletes the local tag.", comment: "User-visible text in branch, sync or conflict UI"), buttons: [String(localized: "Delete", comment: "Button or title text"), String(localized: "Cancel", comment: "User-visible text in branch, sync or conflict UI")], destructive: true, on: window)
        guard r == 0 else { return }
        do { try await repo.git.deleteTag(tag); repo.notifyChanged() }
        catch { await Alerts.fail(String(localized: "Couldn't delete tag", comment: "Alert text"), error, on: window) }
    }

    // MARK: Worktrees

    static func newWorktree(repo: Repo, window: NSWindow?) async {
        let git = repo.git
        let all = (try? await git.branches()) ?? []
        let locals = localNames(all)
        let current = await git.currentBranch()
        let sheet = BranchSheet(heading: String(localized: "New Worktree", comment: "Sheet title or primary button"), primary: String(localized: "Create Worktree", comment: "Sheet title or primary button"), width: 520)
        let newBox = NSButton(checkboxWithTitle: String(localized: "Create a new branch", comment: "Checkbox label"), target: sheet, action: #selector(BranchSheet.changed(_:)))
        newBox.state = locals.isEmpty ? .on : .off
        let name = textField("new-branch-name", delegate: sheet)
        let start = popup(all.map(\.name), select: current, target: sheet, action: #selector(BranchSheet.changed(_:)))
        let existing = popup(locals, select: nil, target: sheet, action: #selector(BranchSheet.changed(_:)))
        let pathField = NSTextField(labelWithString: String(localized: "Not chosen", comment: "Label text"))
        pathField.lineBreakMode = .byTruncatingMiddle
        pathField.textColor = .secondaryLabelColor
        let holder = PathHolder()
        let choose = NSButton(title: String(localized: "Choose…", comment: "Button or title text"), target: holder, action: #selector(PathHolder.choose(_:)))
        holder.field = pathField
        holder.sheet = sheet
        holder.suggested = repo.url.deletingLastPathComponent().appendingPathComponent(repo.name + "-worktree")
        let pathRow = NSStackView(views: [pathField, choose])
        pathRow.spacing = 8
        pathField.setContentCompressionResistancePriority(.init(1), for: .horizontal)
        sheet.addRow(String(localized: "Folder:", comment: "Label text"), pathRow)
        sheet.addRow("", newBox)
        sheet.addRow(String(localized: "Branch:", comment: "Label text"), existing)
        sheet.addRow(String(localized: "New branch:", comment: "Label text"), name)
        sheet.addRow(String(localized: "Start point:", comment: "Label text"), start)
        sheet.validate = {
            let isNew = newBox.state == .on
            existing.isEnabled = !isNew
            name.isEnabled = isNew
            start.isEnabled = isNew
            guard holder.path != nil else { return .init(text: String(localized: "Choose a folder for the new worktree.", comment: "Validation message in a sheet"), level: .error) }
            if isNew {
                let n = name.stringValue.trimmingCharacters(in: .whitespaces)
                if n.isEmpty { return .init(text: String(localized: "Enter a name for the new branch.", comment: "Validation message in a sheet"), level: .error) }
                if locals.contains(n) { return .init(text: String(localized: "A branch named “\(n)” already exists.", comment: "Validation message in a sheet"), level: .error) }
                if await !git.isValidRefName(n) { return .init(text: String(localized: "“\(n)” is not a valid branch name.", comment: "Validation message in a sheet"), level: .error) }
            } else if existing.titleOfSelectedItem == nil {
                return .init(text: String(localized: "There are no local branches to check out.", comment: "Validation message in a sheet"), level: .error)
            }
            return nil
        }
        sheet.onPrimary = {
            guard let path = holder.path else { return }
            let isNew = newBox.state == .on
            let n = name.stringValue.trimmingCharacters(in: .whitespaces)
            Task {
                do {
                    if isNew { try await git.addWorktree(path: path, branch: n, createBranch: true, from: start.titleOfSelectedItem) }
                    else { try await git.addWorktree(path: path, branch: existing.titleOfSelectedItem ?? "") }
                    repo.notifyChanged()
                } catch { await Alerts.fail(String(localized: "Couldn't create worktree", comment: "Alert text"), error, on: window) }
            }
        }
        BranchUI.presentSheet(sheet, on: window)
    }

    static func openWorktree(_ w: Worktree, window: NSWindow?) async {
        do {
            let r = try await RepoStore.shared.add(path: w.path)
            Workspace.shared.open(r)
        } catch { await Alerts.fail(String(localized: "Couldn't open worktree", comment: "Alert text"), error, on: window) }
    }

    static func removeWorktree(_ w: Worktree, repo: Repo, window: NSWindow?) async {
        guard !w.isMain else { return }
        let r = await Alerts.ask(String(localized: "Remove worktree “\(URL(fileURLWithPath: w.path).lastPathComponent)”?", comment: "Alert text"),
                                   String(localized: "The worktree folder is deleted; its branch is kept.", comment: "User-visible text in branch, sync or conflict UI"), buttons: [String(localized: "Remove", comment: "Button or title text"), String(localized: "Cancel", comment: "User-visible text in branch, sync or conflict UI")], destructive: true, on: window)
        guard r == 0 else { return }
        do {
            do { try await repo.git.removeWorktree(path: w.path) } catch {
                guard error.localizedDescription.contains("--force") else { throw error }
                let f = await Alerts.ask(String(localized: "This worktree has uncommitted changes", comment: "Alert text"), String(localized: "Removing it will discard them.", comment: "User-visible text in branch, sync or conflict UI"),
                                           buttons: [String(localized: "Force Remove", comment: "Button or title text"), String(localized: "Cancel", comment: "User-visible text in branch, sync or conflict UI")], destructive: true, on: window)
                guard f == 0 else { return }
                try await repo.git.removeWorktree(path: w.path, force: true)
            }
            WorktreeActions.forget(path: w.path)   // close its tab, drop its saved entry
            repo.notifyChanged()
        } catch { await Alerts.fail(String(localized: "Couldn't remove worktree", comment: "Alert text"), error, on: window) }
    }
}

/// Target for the worktree folder chooser.
@MainActor private final class PathHolder: NSObject {
    var path: String?
    weak var field: NSTextField?
    weak var sheet: BranchSheet?
    var suggested = URL(fileURLWithPath: NSHomeDirectory())

    @objc func choose(_ sender: Any?) {
        let p = NSSavePanel()
        p.prompt = String(localized: "Choose", comment: "User-visible text in branch, sync or conflict UI")
        p.message = String(localized: "Choose a new folder for the worktree", comment: "User-visible text in branch, sync or conflict UI")
        p.canCreateDirectories = true
        p.directoryURL = suggested.deletingLastPathComponent()
        p.nameFieldStringValue = suggested.lastPathComponent
        guard let win = sheet?.view.window else { return }
        p.beginSheetModal(for: win) { [self] r in
            guard r == .OK, let url = p.url else { return }
            path = url.path
            field?.stringValue = (url.path as NSString).abbreviatingWithTildeInPath
            field?.textColor = .labelColor
            sheet?.revalidate()
        }
    }
}

extension MainWindowController {
    @objc func newBranch(_ sender: Any?) { guard let repo else { return }; Task { await BranchActions.newBranch(repo: repo, window: window) } }
    @objc func renameBranch(_ sender: Any?) { guard let repo else { return }; Task { await BranchActions.rename(repo: repo, window: window) } }
    @objc func deleteBranch(_ sender: Any?) { guard let repo else { return }; Task { await BranchActions.delete(repo: repo, window: window) } }
    @objc func mergeIntoCurrentBranch(_ sender: Any?) { guard let repo else { return }; Task { await BranchActions.merge(repo: repo, window: window) } }
    @objc func rebaseCurrentBranch(_ sender: Any?) { guard let repo else { return }; Task { await BranchActions.rebase(repo: repo, window: window) } }
    @objc func newTag(_ sender: Any?) { guard let repo else { return }; Task { await BranchActions.newTag(repo: repo, window: window) } }
    @objc func newWorktree(_ sender: Any?) { guard let repo else { return }; Task { await BranchActions.newWorktree(repo: repo, window: window) } }
}
