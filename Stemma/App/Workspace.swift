import AppKit

/// Owns every open main window (one repo per native window tab): opens/dedupes repos, tracks the frontmost one,
/// and persists/restores the open tabs (repo IDs in tab order, selected tab, frame, each tab's `MainTab`).
final class Workspace {
    static let shared = Workspace()

    private(set) var controllers: [MainWindowController] = []
    /// The most recently key main window; new repos open as a tab next to it.
    private(set) weak var lastKey: MainWindowController?
    /// Debug snapshot runs must not overwrite the user's saved session.
    var persistenceEnabled = true
    private var terminating = false
    private var saveWork: DispatchWorkItem?

    var repos: [Repo] { controllers.compactMap(\.repo) }
    var keyController: MainWindowController? { lastKey ?? controllers.first }

    func controller(for repo: Repo) -> MainWindowController? { controllers.first { $0.repo?.id == repo.id } }

    // MARK: Opening

    /// Opens `repo` as a new tab (next to the frontmost main window), or focuses its existing tab. Never duplicates.
    @discardableResult
    func open(_ repo: Repo, tab: MainTab? = nil, inNewWindow: Bool = false) -> MainWindowController {
        if let existing = controller(for: repo) {
            if let tab { existing.select(tab) }
            reveal(existing)
            return existing
        }
        let wc = MainWindowController(repo: repo, tab: tab ?? .changes)
        let host = inNewWindow ? nil : lastKey?.window ?? controllers.last?.window
        controllers.append(wc)
        RepoStore.shared.markOpened(repo)
        if let host, let w = wc.window {
            w.setFrame(host.frame, display: false)
            host.addTabbedWindow(w, ordered: .above)
            w.makeKeyAndOrderFront(nil)
        } else {
            wc.window?.tabbingMode = .disallowed   // a restored/detached group must not be merged into another one
            wc.showWindow(nil)
            wc.window?.tabbingMode = .preferred
            wc.showTabBar()
        }
        WelcomeWindowController.shared.closeIfVisible()
        save()
        return wc
    }

    private func reveal(_ wc: MainWindowController) {
        guard let w = wc.window else { return }
        if w.isMiniaturized { w.deminiaturize(nil) }
        w.tabGroup?.selectedWindow = w
        w.makeKeyAndOrderFront(nil)
        WelcomeWindowController.shared.closeIfVisible()
    }

    /// Closes the tab of a repo (e.g. after "Remove from List").
    func close(_ repo: Repo) { controller(for: repo)?.window?.close() }

    func becameKey(_ wc: MainWindowController) {
        lastKey = wc
        save()
    }

    func closed(_ wc: MainWindowController) {
        controllers.removeAll { $0 === wc }
        if terminating { return }
        DispatchQueue.main.async { [self] in
            if controllers.isEmpty { WelcomeWindowController.shared.show() }
            save()
        }
    }

    // MARK: Persistence

    private struct Entry: Codable { var repo: UUID; var tab: Int }
    private struct Group: Codable { var tabs: [Entry]; var selected: Int; var frame: String }
    private struct Session: Codable { var groups: [Group] }

    private var defaultsKey: String {
        #if DEBUG
        if let k = UserDefaults.standard.string(forKey: "sessionKey") { return "OpenSession.\(k)" }   // test runs: `-sessionKey foo`
        #endif
        return "OpenSession"
    }

    func save() {
        guard persistenceEnabled, !terminating else { return }
        saveWork?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.saveNow() }
        saveWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3, execute: work)
    }

    func saveNow() {
        guard persistenceEnabled, !terminating else { return }
        var seen = Set<ObjectIdentifier>()
        var groups: [Group] = []
        for wc in controllers {
            guard let w = wc.window else { continue }
            let members = (w.tabGroup?.windows ?? [w]).compactMap { $0.windowController as? MainWindowController }.filter { controllers.contains($0) }
            guard let first = members.first, seen.insert(ObjectIdentifier(first)).inserted else { continue }
            let entries = members.compactMap { m in m.repo.map { Entry(repo: $0.id, tab: m.selectedTab.rawValue) } }
            let selectedWindow = w.tabGroup?.selectedWindow ?? w
            let selected = members.firstIndex { $0.window === selectedWindow } ?? 0
            groups.append(Group(tabs: entries, selected: selected, frame: NSStringFromRect(selectedWindow.frame)))
        }
        if let data = try? JSONEncoder().encode(Session(groups: groups)) { UserDefaults.standard.set(data, forKey: defaultsKey) }
    }

    func applicationWillTerminate() {
        saveNow()
        terminating = true
    }

    /// Reopens the saved tabs (same order, selected tab and view per tab). Repos removed from the list or missing on disk are skipped.
    /// Returns false when there was nothing to restore.
    func restore() -> Bool {
        guard let data = UserDefaults.standard.data(forKey: defaultsKey), let session = try? JSONDecoder().decode(Session.self, from: data) else { return false }
        var opened = 0
        for g in session.groups {
            var members: [MainWindowController] = []
            for e in g.tabs {
                guard let repo = RepoStore.shared.repos.first(where: { $0.id == e.repo }),
                      FileManager.default.fileExists(atPath: repo.path), controller(for: repo) == nil else { continue }
                let wc = MainWindowController(repo: repo, tab: MainTab(rawValue: e.tab) ?? .changes)
                controllers.append(wc)
                guard let w = wc.window else { continue }
                if let prev = members.last?.window {
                    w.setFrame(prev.frame, display: false)
                    prev.addTabbedWindow(w, ordered: .above)   // after the previous tab, so the saved order is kept
                } else {
                    let r = NSRectFromString(g.frame)
                    if r.width >= 820, NSScreen.screens.contains(where: { $0.visibleFrame.intersects(r) }) { w.setFrame(r, display: false) }
                    w.tabbingMode = .disallowed
                    wc.showWindow(nil)
                    w.tabbingMode = .preferred
                    wc.showTabBar()
                }
                members.append(wc)
                RepoStore.shared.markOpened(repo)
            }
            opened += members.count
            if !members.isEmpty { members[min(g.selected, members.count - 1)].window?.makeKeyAndOrderFront(nil) }
        }
        return opened > 0
    }
}
