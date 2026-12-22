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
/// changes (`Repo.notifyChanged()`), but only while visible; hidden tabs reload when they reappear.
class RepoViewController: NSViewController {
    weak var mainWindow: MainWindowController?
    var repo: Repo? {
        mainWindow?.repo ?? (parent as? RepoViewController)?.repo ?? MainWindowController.repo(in: isViewLoaded ? view.window : nil)
    }
    private var isDirty = true

    override init(nibName: NSNib.Name? = nil, bundle: Bundle? = nil) {
        super.init(nibName: nil, bundle: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(repoStateChanged(_:)), name: .repoDidChange, object: nil)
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
        if isViewLoaded, view.window != nil { isDirty = false; reload() } else { isDirty = true }
    }

    /// Shows an error to the user as a sheet on this view's window. Tabs whose repo folder is gone (moved to the Trash
    /// or deleted outside Stemma) close when the alert is dismissed, because git cannot run there anymore.
    func present(error: Error) {
        let gone = Workspace.shared.controllers.compactMap(\.repo).filter { !FileManager.default.fileExists(atPath: $0.path) }
        // "No such file" = the working folder is gone; with no such tab left it came from a tab already closed (Remove and Move to Trash).
        if gone.isEmpty, (error as? CocoaError)?.code == .fileNoSuchFile { return }
        Alerts.show(error, on: view.window) { gone.forEach(Workspace.shared.close) }
    }
}
