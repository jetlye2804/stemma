import AppKit

/// The repo of the key main window (updated on `windowDidBecomeKey`). Only for code with no window of its own
/// (menu commands, app activation); anything shown inside a window uses that window's `MainWindowController.repo`.
enum AppState {
    static var repo: Repo? {
        didSet {
            AppSettings.lastSelectedRepoID = repo?.id.uuidString
            NotificationCenter.default.post(name: .currentRepoDidChange, object: repo)
        }
    }
}

/// Base class for the main tabs (Changes, History, Graph, Issues, Pull Requests).
/// Override `loadView()` and `reload()`. `reload()` runs when the selected repo changes or the repo's state
/// changes (`Repo.notifyChanged()`), but only while visible; hidden tabs and background window tabs reload when they reappear.
class RepoViewController: NSViewController {
    weak var mainWindow: MainWindowController?
    var repo: Repo? {
        mainWindow?.repo ?? (parent as? RepoViewController)?.repo ?? MainWindowController.repo(in: isViewLoaded ? view.window : nil)
    }
    private var isDirty = true

    override init(nibName: NSNib.Name? = nil, bundle: Bundle? = nil) {
        super.init(nibName: nil, bundle: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(repoStateChanged(_:)), name: .repoDidChange, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(windowBecameKey(_:)), name: NSWindow.didBecomeKeyNotification, object: nil)
    }

    convenience init() { self.init(nibName: nil, bundle: nil) }
    required init?(coder: NSCoder) { fatalError() }

    override func loadView() { view = NSView() }

    /// Reload content for `repo` (may be nil = nothing selected).
    func reload() {}

    override func viewWillAppear() {
        super.viewWillAppear()
        if isDirty { isDirty = false; reload() }
    }

    @objc private func repoStateChanged(_ n: Notification) {
        if (n.object as? String) == repo?.path { setNeedsReload() }
    }

    private func setNeedsReload() {
        if isViewLoaded, view.window != nil, !isBackgroundTab { isDirty = false; reload() } else { isDirty = true }
    }

    /// True while this view's window is a window tab that is not the selected one (it has a window, but is not on screen).
    private var isBackgroundTab: Bool {
        guard isViewLoaded, let w = view.window, let group = w.tabGroup else { return false }
        return group.selectedWindow !== w
    }
    private var deferredError: Error?

    /// The user selected this window tab: do what waited while it was in the background.
    @objc private func windowBecameKey(_ n: Notification) {
        guard isViewLoaded, let w = view.window, n.object as? NSWindow === w else { return }
        if let e = deferredError { deferredError = nil; present(error: e) }
        if isDirty { isDirty = false; reload() }
    }

    /// Shows an error to the user as a sheet on this view's window. Tabs whose repo folder is gone (moved to the Trash
    /// or deleted outside Stemma) close when the alert is dismissed, because git cannot run there anymore.
    func present(error: Error) {
        // A sheet on a background window tab makes AppKit bring that tab to the front (a repo that breaks while you work
        // in another tab would take over the window). The error waits until the user selects the tab.
        if isBackgroundTab { deferredError = error; return }
        let gone = Workspace.shared.controllers.compactMap(\.repo).filter { !FileManager.default.fileExists(atPath: $0.path) }
        // "No such file" = the working folder is gone; with no such tab left it came from a tab already closed (Remove and Move to Trash).
        if gone.isEmpty, (error as? CocoaError)?.code == .fileNoSuchFile { return }
        Alerts.show(error, on: view.window) { gone.forEach(Workspace.shared.close) }
    }
}
