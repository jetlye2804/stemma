import AppKit

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        AppSettings.applyAppearance()
        NSApp.mainMenu = MainMenu.build()
        GitCheck.checkAtLaunch()
        Task { await GitHubAccounts.refresh() }
        #if DEBUG
        let snapshotPath = UserDefaults.standard.string(forKey: "snapshot")
        if snapshotPath != nil { Workspace.shared.persistenceEnabled = false }
        #endif
        if !Workspace.shared.restore() {
            #if DEBUG
            if snapshotPath != nil, let first = UserDefaults.standard.string(forKey: "snapshotRepo").flatMap({ n in RepoStore.shared.repos.first { $0.name == n } }) ?? RepoStore.shared.repos.first { Workspace.shared.open(first) } else { WelcomeWindowController.shared.show() }
            #else
            WelcomeWindowController.shared.show()
            #endif
        }
        Task { await RepoStore.shared.backfillWorktreeParents(); await ProjectType.backfill() }   // detect unknown project types + GitHub visibility for saved repos
        #if DEBUG
        // `Stemma -debugShow mergeeditor` (repo stopped on merge conflicts): opens the Conflicts sheet and, on top of it, the merge
        // editor for the first conflicted file, then keeps running, for a manual look at the real dialogs.
        if UserDefaults.standard.string(forKey: "debugShow") == "mergeeditor" {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                if Workspace.shared.keyController == nil, let first = RepoStore.shared.repos.first { Workspace.shared.open(first) }
                guard let wc = Workspace.shared.keyController, let r = wc.repo, let w = wc.window else { return }
                ConflictsSheet.present(repo: r, on: w)
                Task {
                    try? await Task.sleep(for: .seconds(1))
                    guard let f = (try? await r.git.status())?.conflicted.first else { return }
                    let incoming = await r.git.nameRev("MERGE_HEAD"), current = await r.git.currentBranch() ?? "HEAD"
                    _ = await MergeEditorViewController.present(repo: r, path: f.path, oursIsCurrent: true, current: current, incoming: incoming, on: w.attachedSheet ?? w) {
                        ConflictsSheet.present(repo: r, on: w)   // already open: just refreshes its list
                    }
                }
            }
        }
        // `Stemma -snapshot /tmp/x.png [-snapshotTab 2]` renders the key main window to PNG and quits
        // (no Screen Recording permission needed). Glass/vibrancy is not captured, layout is.
        func capture(_ window: NSWindow?, to path: String) {
            guard let v = window?.contentView?.superview, let rep = v.bitmapImageRepForCachingDisplay(in: v.bounds) else { return }
            v.cacheDisplay(in: v.bounds, to: rep)
            try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path))
        }
        if let path = snapshotPath {
            if let tab = UserDefaults.standard.string(forKey: "snapshotTab").flatMap(Int.init), let t = MainTab(rawValue: tab) { Workspace.shared.keyController?.select(t) }
            // `-snapshotShow switcher|cleanup|compare|welcome|prpreview [-snapshotRepo name]` also renders that UI to <path>-<what>.png
            // (popovers and sheets are separate windows the main-window capture does not include).
            if UserDefaults.standard.bool(forKey: "wtTest"), let wc = Workspace.shared.keyController, let r = wc.repo, let w = wc.window {
                for n in ["wt-merged-a"] { if let x = RepoStore.shared.repos.first(where: { $0.name == n }) { Workspace.shared.open(x) } }
                w.makeKeyAndOrderFront(nil)
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { Task { await DebugWorktreeTest.run(window: w, repo: r) } }
            }
            if UserDefaults.standard.bool(forKey: "snapshotSelectFirst"), let w = Workspace.shared.keyController?.window {
                // Select the first row of the visible list and focus it (exercises toolbar validation through the responder chain).
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                    @MainActor func tables(_ v: NSView) -> [NSTableView] { (v as? NSTableView).map { [$0] } ?? v.subviews.flatMap(tables) }
                    if let t = tables(w.contentView!).first(where: { $0.numberOfRows > 0 && $0.visibleRect.height > 0 }) {
                        t.selectRowIndexes([0], byExtendingSelection: false); w.makeFirstResponder(t); w.toolbar?.validateVisibleItems()
                    }
                }
            }
            if let title = UserDefaults.standard.string(forKey: "snapshotSidebarSelect"), let w = Workspace.shared.keyController?.window {
                // Select the last sidebar row with this title and focus the sidebar, to check how a row looks on the accent selection.
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                    @MainActor func outlines(_ v: NSView) -> [NSOutlineView] { (v as? NSOutlineView).map { [$0] } ?? v.subviews.flatMap(outlines) }
                    guard let o = outlines(w.contentView!).first else { return }
                    o.expandItem(nil, expandChildren: true)
                    for r in (0..<o.numberOfRows).reversed() where (o.view(atColumn: 0, row: r, makeIfNecessary: true) as? NSTableCellView)?.textField?.stringValue == title {
                        NSApp.activate(); o.selectRowIndexes([r], byExtendingSelection: false); w.makeKeyAndOrderFront(nil); w.makeFirstResponder(o)
                        o.rowView(atRow: r, makeIfNecessary: false)?.isEmphasized = true   // macOS may refuse activation when another app has focus
                        break
                    }
                }
            }
            if let parts = UserDefaults.standard.string(forKey: "snapshotSize")?.split(separator: "x").compactMap({ Double($0) }), parts.count == 2 {
                DispatchQueue.main.asyncAfter(deadline: .now() + 2.5) {   // after session restore; e.g. -snapshotSize 820x500
                    Workspace.shared.keyController?.window?.setContentSize(NSSize(width: parts[0], height: parts[1]))
                }
            }
            let show = UserDefaults.standard.string(forKey: "snapshotShow")
            if let show, let wc = Workspace.shared.keyController {
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                    switch show {
                    case "switcher": if let h = wc.window?.contentView?.firstDescendant(id: "sidebar.header") { RepoSwitcherController.toggle(relativeTo: h, host: wc.window) }
                    case "cleanup": if let r = wc.repo { Task { await WorktreeCleanupSheet.present(repo: r, window: wc.window) } }
                    case "compare":
                        if let r = wc.repo { Task {
                            WorktreeStatusCache.shared.load((try? await r.git.worktrees()) ?? [], repo: r)
                            if let w = (try? await r.git.worktrees())?.first(where: { $0.branch == "feat/unmerged" }) { await WorktreeActions.compare(w, repo: r, window: wc.window) }
                        } }
                    case "welcome": WelcomeWindowController.shared.show()
                    case "branches": wc.window?.toolbar?.items.compactMap { $0.view?.firstDescendant(of: BranchToolbarButton.self) ?? ($0.view as? BranchToolbarButton) }.first?.toggle()
                    case "refs":   // Graph tab (-snapshotTab 2): open the "+N" popover of the first row that has one
                        DispatchQueue.main.asyncAfter(deadline: .now() + 3) {
                            @MainActor func cells(_ v: NSView) -> [HistoryCommitCell] { ((v as? HistoryCommitCell).map { [$0] } ?? []) + v.subviews.flatMap { cells($0) } }
                            NSApp.windows.compactMap(\.contentView).flatMap { cells($0) }.first(where: \.hasMorePill)?.showAllRefs()
                        }
                    case "graphgroup": wc.tabs.children.compactMap { $0 as? GraphViewController }.first?.editGroup(UserDefaults.standard.string(forKey: "snapshotGroup"))   // -snapshotTab 2; no -snapshotGroup = new group
                    case "prpreview": wc.previewPullRequest(nil)   // + `-snapshotPRFiles YES` for the Files tab
                    case "merge": if let r = wc.repo { Task { await BranchActions.merge(repo: r, window: wc.window, preselect: UserDefaults.standard.string(forKey: "snapshotBranch")) } }
                    case "prcreate": wc.createPullRequest(nil)
                    case "rebase":   // interactive rebase of the last 4 commits (needs a clean repo); `-snapshotRebase 1,0,2,4` presets the row actions
                        if let r = wc.repo { Task { if let c = (try? await r.git.log(["HEAD~3"], limit: 1))?.first { await BranchActions.interactiveRebase(repo: r, window: wc.window, from: c) } } }
                    case "mergeeditor":   // merge editor on the first conflicted file (needs a merge stopped on conflicts)
                        if let r = wc.repo { Task { if let f = (try? await r.git.status())?.conflicted.first {
                            _ = await MergeEditorViewController.present(repo: r, path: f.path, oursIsCurrent: true, current: "main", incoming: "feature/conflict", on: wc.window) {}
                        } } }
                    case "submodule": if let r = wc.repo { Task { await SubmoduleActions.add(repo: r, window: wc.window) } }
                    case "subtree": if let r = wc.repo { Task { await SubtreeActions.add(repo: r, window: wc.window) } }
                    case "blame": if let r = wc.repo { HistoryBlameSheet.present(repo: r, path: UserDefaults.standard.string(forKey: "snapshotBlamePath") ?? "README.md", rev: nil, on: wc.window) }
                    case "mermaid":   // -snapshotHTML <file with GitHub body_html>: renders it like an issue description
                        let v = GHRenderedView(frame: NSRect(x: 0, y: 0, width: 700, height: 500))
                        let w = NSWindow(contentRect: v.frame, styleMask: [.titled], backing: .buffered, defer: false)
                        w.contentView = v; w.orderFront(nil)
                        let body = (try? String(contentsOfFile: UserDefaults.standard.string(forKey: "snapshotHTML") ?? "", encoding: .utf8)) ?? ""
                        var sections = [GHSection(title: "Description", entries: [GHEntry(login: "", raw: "", html: body)], plain: true, emptyNote: "")]
                        if UserDefaults.standard.bool(forKey: "snapshotComments") {   // -snapshotComments YES [-snapshotFold YES]: two comment cards, the first one folded
                            sections.append(GHSection(title: "Comments", entries: ["first", "second"].map { GHEntry(login: "qa-\($0)", date: Date(timeIntervalSinceNow: -3600), raw: "", html: "<p>The \($0) comment.</p><p>A second paragraph, so that folding changes the height.</p>") }, emptyNote: ""))
                        }
                        v.show(html: GHHTML.document(sections))
                        if UserDefaults.standard.bool(forKey: "snapshotFold") { DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { v.debugFoldFirst() } }
                        DispatchQueue.main.asyncAfter(deadline: .now() + 3) { print("GHVIEW height=\(Int(v.debugHeight))"); v.debugSnapshot(to: (path as NSString).deletingPathExtension + "-mermaid.png") { exit(0) } }
                    case "prdiff":   // PR tab, key window: All filter, select PRs in Diff mode, scroll each (repro for the Diff crash)
                        wc.select(.pullRequests)
                        NSApp.activate(ignoringOtherApps: true); wc.window?.makeKeyAndOrderFront(nil)
                        @MainActor func views<T: NSView>(_ v: NSView, _ t: T.Type) -> [T] { ((v as? T).map { [$0] } ?? []) + v.subviews.flatMap { views($0, t) } }
                        @MainActor func log(_ s: String) { FileHandle.standardError.write(Data("PRDIFF \(s)\n".utf8)) }
                        Task { @MainActor in
                            guard let w = wc.window, let root = w.contentView else { return }
                            try? await Task.sleep(for: .seconds(2))
                            if let f = views(root, NSSegmentedControl.self).first(where: { $0.segmentCount == 4 }) { f.selectedSegment = 3; _ = f.sendAction(f.action, to: f.target) }
                            try? await Task.sleep(for: .seconds(4))
                            guard let table = views(root, NSTableView.self).first(where: { $0.numberOfRows > 3 && $0.visibleRect.height > 0 }) else { log("no table"); exit(1) }
                            w.makeFirstResponder(table)
                            let prRow = UserDefaults.standard.string(forKey: "snapshotPRRow").flatMap(Int.init) ?? 1
                            table.selectRowIndexes([prRow], byExtendingSelection: false)
                            try? await Task.sleep(for: .seconds(2))
                            if let seg = views(root, NSSegmentedControl.self).first(where: { $0.segmentCount == 2 && $0.label(forSegment: 1) == String(localized: "Diff", comment: "Segment title in PR detail") }) {
                                seg.selectedSegment = 1; _ = seg.sendAction(seg.action, to: seg.target)
                            }
                            for row in [prRow] {
                                table.selectRowIndexes([row], byExtendingSelection: false); w.makeFirstResponder(table)
                                for _ in 0..<120 {   // wait (≤30 s) for the diff and its highlighting
                                    try? await Task.sleep(for: .milliseconds(250))
                                    if let d = views(root, DiffView.self).first(where: { !$0.isHidden }), !d.debugState.contains("jobs=0 ") || !d.debugState.contains("chars=13 ") && !d.debugState.contains("chars=0 ") { try? await Task.sleep(for: .seconds(3)); break }
                                }
                                if let d = views(root, DiffView.self).first(where: { !$0.isHidden }) {
                                    log("row \(row) \(d.debugState)")
                                    let maxY = max(0, (d.documentView?.frame.height ?? 0) - d.contentView.bounds.height)
                                    for i in 1...15 { d.contentView.scroll(to: NSPoint(x: 0, y: min(CGFloat(i) * 500, maxY))); d.reflectScrolledClipView(d.contentView); w.displayIfNeeded() }
                                    d.scrollToTop()
                                }
                            }
                            capture(w, to: (path as NSString).deletingPathExtension + "-prdiff.png"); log("done"); exit(0)
                        }
                    case "clone": AddRepoFlow.clone(on: wc.window)
                    case "newrepo": AddRepoFlow.create(on: wc.window)
                    case "settings": SettingsWindowController.shared.show(paneIndex: UserDefaults.standard.integer(forKey: "snapshotPane"))
                    case "bgerror":   // self-check: a repo that breaks while its window tab is in the background must not put a sheet (and so its window) on screen.
                        // Run with -snapshotTab 2 -snapshotDelay 15 and move the first repo's .git away from outside within 4 s.
                        guard let other = RepoStore.shared.repos.first(where: { $0.id != wc.repo?.id }) else { break }
                        Workspace.shared.open(other)   // the first repo's tab is now in the background
                        @MainActor func state(_ s: String) { print("BGERROR \(s): selectedTab=\(wc.window?.tabGroup?.selectedWindow === wc.window) isVisible=\(wc.window?.isVisible == true) onScreen=\(wc.window?.occlusionState.contains(.visible) == true) sheet=\(wc.window?.attachedSheet != nil)") }
                        DispatchQueue.main.asyncAfter(deadline: .now() + 4) { state("before"); wc.repo?.notifyChanged() }
                        DispatchQueue.main.asyncAfter(deadline: .now() + 7) { state("background"); wc.window.map { w in
                            w.tabGroup?.selectedWindow = w; w.makeKeyAndOrderFront(nil)
                            // macOS may refuse to activate a test app, and then the window never becomes key: post what a user's click on the tab posts.
                            if !w.isKeyWindow { NotificationCenter.default.post(name: NSWindow.didBecomeKeyNotification, object: w) }
                        } }
                        DispatchQueue.main.asyncAfter(deadline: .now() + 10) { state("selected"); exit(0) }
                    case "tabcontrol":   // the control AppKit builds for the tab toolbar group (the lens tint needs its frame)
                        print("TABCONTROL \(wc.tabControl.map { "\(type(of: $0)) segments=\($0.segmentCount) frame=\($0.frame) window=\($0.convert($0.bounds, to: nil))" } ?? "not found")")
                    case "tabs":   // a worktree tab next to its main repo (tab titles)
                        for n in ["shop", "wt-merged-dirty"] { if let r = RepoStore.shared.repos.first(where: { $0.name == n }) { Workspace.shared.open(r) } }
                    default: break
                    }
                }
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + max(3.5, UserDefaults.standard.double(forKey: "snapshotDelay"))) {   // -snapshotDelay 10 for slow data (gh lists)
                guard show != "mermaid", show != "prdiff" else { return }   // exits itself after the web snapshot
                if let grow = UserDefaults.standard.string(forKey: "snapshotGrow").flatMap(Double.init),
                   let sh = show == "settings" ? SettingsWindowController.shared.window : Workspace.shared.keyController?.window?.attachedSheet {
                    var f = sh.frame; f.size.height += grow; f.origin.y -= grow; sh.setFrame(f, display: true); sh.layoutIfNeeded()
                }
                capture(Workspace.shared.keyController?.window, to: path)
                if show == "tabs" { for c in Workspace.shared.controllers { print("TAB title=\(c.window?.title ?? "") tip=\(c.window?.tab.toolTip ?? "") attr=\(c.window?.tab.attributedTitle?.string ?? "-")") } }
                if let show {
                    let w: NSWindow? = switch show {
                    case "switcher": RepoSwitcherController.popover?.contentViewController?.view.window
                    case "welcome": WelcomeWindowController.shared.window
                    case "branches": NSApp.windows.first { $0.className.contains("Popover") && $0.isVisible }
                    case "refs": NSApp.windows.first { $0.contentView?.firstDescendant(of: HistoryBadgeListView.self) != nil }
                    case "settings": SettingsWindowController.shared.window
                    case "gitcheck": GitCheck.debugWindow   // with -simulateNoGit YES
                    default: Workspace.shared.keyController?.window?.attachedSheet
                    }
                    capture(w, to: (path as NSString).deletingPathExtension + "-\(show).png")
                }
                if show != nil { exit(0) }   // terminate(_:) can hang with a sheet / popover attached
                NSApp.terminate(nil)
            }
        }
        #endif
    }

    func applicationDidBecomeActive(_ notification: Notification) {
        // Refresh on focus, like GitHub Desktop. Only repos whose window is on screen: background window tabs
        // refresh when they become key (MainWindowController.windowDidBecomeKey).
        Workspace.shared.controllers.filter { $0.window?.occlusionState.contains(.visible) == true }.compactMap(\.repo).forEach { $0.notifyChanged() }
    }

    func applicationWillTerminate(_ notification: Notification) { Workspace.shared.applicationWillTerminate() }

    /// The app lives on after the last tab closes (the Welcome window takes over).
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if Workspace.shared.controllers.isEmpty { WelcomeWindowController.shared.show(); return false }
        return true
    }

    @objc func showWelcome(_ sender: Any?) { WelcomeWindowController.shared.show() }

    // Fallbacks when no main/Welcome window is in the responder chain (e.g. Settings is key).
    @objc func cloneRepository(_ sender: Any?) { WelcomeWindowController.shared.show(); AddRepoFlow.clone(on: WelcomeWindowController.shared.window) }
    @objc func newRepository(_ sender: Any?) { WelcomeWindowController.shared.show(); AddRepoFlow.create(on: WelcomeWindowController.shared.window) }
    @objc func addExistingRepository(_ sender: Any?) { WelcomeWindowController.shared.show(); AddRepoFlow.addExisting(on: WelcomeWindowController.shared.window) }

    @objc func showSettings(_ sender: Any?) {
        SettingsWindowController.shared.showWindow(sender)
    }
}

/// Main menu. Items use nil-targeted string selectors so feature modules can implement them in
/// `extension MainWindowController` files without touching this file. An item is auto-disabled until
/// something in the responder chain implements its action.
enum MainMenu {
    static func build() -> NSMenu {
        let main = NSMenu()
        main.addItem(submenu(String(localized: "Stemma", comment: "Main menu item or menu title"), [
            item(String(localized: "About Stemma", comment: "Main menu item or menu title"), "orderFrontStandardAboutPanel:"),
            .separator(),
            item(String(localized: "Settings…", comment: "Main menu item or menu title"), "showSettings:", ","),
            .separator(),
            item(String(localized: "Hide Stemma", comment: "Main menu item or menu title"), "hide:", "h"),
            item(String(localized: "Hide Others", comment: "Main menu item or menu title"), "hideOtherApplications:", "h", [.command, .option]),
            item(String(localized: "Show All", comment: "Main menu item or menu title"), "unhideAllApplications:"),
            .separator(),
            item(String(localized: "Quit Stemma", comment: "Main menu item or menu title"), "terminate:", "q"),
        ]))
        main.addItem(submenu(String(localized: "File", comment: "Main menu item or menu title"), [
            // Clone / create / add existing live only on the Welcome screen.
            item(String(localized: "Welcome to Stemma", comment: "Main menu item or menu title"), "showWelcome:", "n"),
            item(String(localized: "New Tab", comment: "Main menu item or menu title"), "newWindowForTab:", "t"),
            .separator(),
            item(String(localized: "Close", comment: "Main menu item or menu title"), "performClose:", "w"),
        ]))
        main.addItem(submenu(String(localized: "Edit", comment: "Main menu item or menu title"), [
            item(String(localized: "Undo", comment: "Main menu item or menu title"), "undo:", "z"),
            item(String(localized: "Redo", comment: "Main menu item or menu title"), "redo:", "z", [.command, .shift]),
            .separator(),
            item(String(localized: "Cut", comment: "Main menu item or menu title"), "cut:", "x"),
            item(String(localized: "Copy", comment: "Main menu item or menu title"), "copy:", "c"),
            item(String(localized: "Paste", comment: "Main menu item or menu title"), "paste:", "v"),
            item(String(localized: "Select All", comment: "Main menu item or menu title"), "selectAll:", "a"),
        ]))
        let tabs = MainTab.allCases.map { tab in
            let i = item(tab.title, "showTab:", "\(tab.rawValue + 1)")
            i.tag = tab.rawValue
            return i
        }
        main.addItem(submenu(String(localized: "View", comment: "Main menu item or menu title"), tabs + [
            .separator(),
            item(String(localized: "Toggle Sidebar", comment: "Main menu item or menu title"), "toggleSidebar:", "s", [.command, .control]),
            item(String(localized: "Enter Full Screen", comment: "Main menu item or menu title"), "toggleFullScreen:", "f", [.command, .control]),
        ]))
        main.addItem(submenu(String(localized: "Repository", comment: "Main menu item or menu title"), [
            item(String(localized: "Push", comment: "Main menu item or menu title"), "push:", "p"),
            item(String(localized: "Force Push with Lease…", comment: "Main menu item or menu title"), "forcePushWithLease:", "p", [.command, .option]),
            item(String(localized: "Pull", comment: "Main menu item or menu title"), "pull:", "p", [.command, .shift]),
            item(String(localized: "Fetch", comment: "Main menu item or menu title"), "fetch:", "t", [.command, .shift]),
            .separator(),
            item(String(localized: "Stash All Changes", comment: "Main menu item or menu title"), "stashChanges:", "s", [.command, .option]),
            item(String(localized: "Pop Stash", comment: "Main menu item or menu title"), "popStash:", "s", [.command, .option, .shift]),
            .separator(),
            item(String(localized: "Open in Editor", comment: "Main menu item or menu title"), "openInEditor:", "a", [.command, .shift]),
            item(String(localized: "Open in Terminal", comment: "Main menu item or menu title"), "openInTerminal:", "`", [.control]),
            item(String(localized: "Show in Finder", comment: "Main menu item or menu title"), "showInFinder:", "f", [.command, .shift]),
            item(String(localized: "View on GitHub", comment: "Main menu item or menu title"), "viewOnGitHub:", "g", [.command, .shift]),
            .separator(),
            item(String(localized: "Preview Pull Request", comment: "Main menu item or menu title"), "previewPullRequest:", "r", [.command, .option]),
            item(String(localized: "Create Pull Request", comment: "Main menu item or menu title"), "createPullRequest:", "r"),
            .separator(),
            item(String(localized: "Remove from List…", comment: "Main menu item or menu title"), "removeRepository:"),
        ]))
        main.addItem(submenu(String(localized: "Branch", comment: "Main menu item or menu title"), [
            item(String(localized: "New Branch…", comment: "Main menu item or menu title"), "newBranch:", "n", [.command, .shift]),
            item(String(localized: "Rename Branch…", comment: "Main menu item or menu title"), "renameBranch:"),
            item(String(localized: "Delete Branch…", comment: "Main menu item or menu title"), "deleteBranch:"),
            .separator(),
            item(String(localized: "Merge into Current Branch…", comment: "Main menu item or menu title"), "mergeIntoCurrentBranch:", "m", [.command, .shift]),
            item(String(localized: "Rebase Current Branch…", comment: "Main menu item or menu title"), "rebaseCurrentBranch:", "e", [.command, .shift]),
            .separator(),
            item(String(localized: "New Tag…", comment: "Main menu item or menu title"), "newTag:"),
            item(String(localized: "New Worktree…", comment: "Main menu item or menu title"), "newWorktree:"),
            item(String(localized: "Clean Up Merged Worktrees…", comment: "Main menu item or menu title"), "cleanUpMergedWorktrees:"),
        ]))
        let window = submenu(String(localized: "Window", comment: "Main menu item or menu title"), [
            item(String(localized: "Minimize", comment: "Main menu item or menu title"), "performMiniaturize:", "m"),
            item(String(localized: "Zoom", comment: "Main menu item or menu title"), "performZoom:"),
            .separator(),
            item(String(localized: "Welcome to Stemma", comment: "Main menu item or menu title"), "showWelcome:", "1", [.command, .shift]),
            .separator(),
            item(String(localized: "Show Previous Tab", comment: "Main menu item or menu title"), "selectPreviousTab:", "\t", [.control, .shift]),
            item(String(localized: "Show Next Tab", comment: "Main menu item or menu title"), "selectNextTab:", "\t", [.control]),
            item(String(localized: "Move Tab to New Window", comment: "Main menu item or menu title"), "moveTabToNewWindow:"),
            item(String(localized: "Merge All Windows", comment: "Main menu item or menu title"), "mergeAllWindows:"),
            item(String(localized: "Show Tab Bar", comment: "Main menu item or menu title"), "toggleTabBar:"),
            item(String(localized: "Show All Tabs", comment: "Main menu item or menu title"), "toggleTabOverview:"),
            .separator(),
            item(String(localized: "Bring All to Front", comment: "Main menu item or menu title"), "arrangeInFront:"),
        ])
        main.addItem(window)
        NSApp.windowsMenu = window.submenu
        return main
    }

    private static func submenu(_ title: String, _ items: [NSMenuItem]) -> NSMenuItem {
        let m = NSMenu(title: title)
        items.forEach(m.addItem)
        let i = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        i.submenu = m
        return i
    }

    private static func item(_ title: String, _ action: String, _ key: String = "",
                             _ mods: NSEvent.ModifierFlags = .command) -> NSMenuItem {
        let i = NSMenuItem(title: title, action: Selector(action), keyEquivalent: key)
        i.keyEquivalentModifierMask = key.isEmpty ? [] : mods
        return i
    }
}

#if DEBUG
extension NSView {
    /// Depth-first lookup by view class (DEBUG snapshot helper).
    func firstDescendant<T: NSView>(of type: T.Type) -> T? {
        if let t = self as? T { return t }
        for v in subviews { if let f = v.firstDescendant(of: type) { return f } }
        return nil
    }
    /// Depth-first lookup by accessibility identifier (DEBUG snapshot helper).
    func firstDescendant(id: String) -> NSView? {
        if accessibilityIdentifier() == id { return self }
        for v in subviews { if let f = v.firstDescendant(id: id) { return f } }
        return nil
    }
}
#endif
