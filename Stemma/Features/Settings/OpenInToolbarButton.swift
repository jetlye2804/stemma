import AppKit

/// Installed editors / terminals, detected by bundle ID.
enum InstalledApps {
    struct App { let name: String; let bundleID: String; let url: URL
        var icon: NSImage {
            let i = NSWorkspace.shared.icon(forFile: url.path)
            i.size = NSSize(width: 16, height: 16)
            return i
        }
    }

    /// Known apps: name (also the `/Applications/<name>.app` fallback when no bundle ID matches), bundle IDs, download page.
    typealias Known = (name: String, ids: [String], download: String?)
    private static let editorIDs: [Known] = [
        ("VS Code", ["com.microsoft.VSCode"], "https://code.visualstudio.com"),
        ("Grok Build", ["com.todesktop.230313mzl4w4u92"], "https://cursor.com/download"),   // Cursor until 2026-11-30: same bundle ID, download still on cursor.com
        ("Antigravity", ["com.google.antigravity", "com.google.antigravity-ide"], "https://antigravity.google"),
        ("Windsurf", ["com.exafunction.windsurf"], "https://windsurf.com"),
        ("Kiro", ["dev.kiro.desktop"], "https://kiro.dev"),
        ("Trae", [], "https://www.trae.ai"),
        ("Zed", ["dev.zed.Zed"], "https://zed.dev"),
        ("Xcode", ["com.apple.dt.Xcode"], "https://apps.apple.com/app/xcode/id497799835"),
        ("Android Studio", ["com.google.android.studio"], "https://developer.android.com/studio"),
        ("IntelliJ IDEA", ["com.jetbrains.intellij", "com.jetbrains.intellij.ce"], "https://www.jetbrains.com/idea/"),
        ("PhpStorm", ["com.jetbrains.PhpStorm"], "https://www.jetbrains.com/phpstorm/"),
        ("WebStorm", ["com.jetbrains.WebStorm"], "https://www.jetbrains.com/webstorm/"),
        ("PyCharm", ["com.jetbrains.pycharm", "com.jetbrains.pycharm.ce"], "https://www.jetbrains.com/pycharm/"),
        ("GoLand", ["com.jetbrains.goland"], "https://www.jetbrains.com/go/"),
        ("Rider", ["com.jetbrains.rider"], "https://www.jetbrains.com/rider/"),
        ("Fleet", ["fleet.app", "com.jetbrains.fleet"], nil),   // discontinued: detected, not offered
        ("Sublime Text", ["com.sublimetext.4"], "https://www.sublimetext.com"),
        ("VSCodium", ["com.vscodium"], "https://vscodium.com"),
        ("Nova", ["com.panic.Nova"], "https://nova.app"),
        ("BBEdit", ["com.barebones.bbedit"], "https://www.barebones.com/products/bbedit/"),
    ]
    private static let shellIDs: [Known] = [
        (String(localized: "Terminal", comment: "Fallback terminal app name"), ["com.apple.Terminal"], nil), ("iTerm2", ["com.googlecode.iterm2"], "https://iterm2.com"),
        ("Warp", ["dev.warp.Warp-Stable"], "https://www.warp.dev"), ("Ghostty", ["com.mitchellh.ghostty"], "https://ghostty.org"),
        ("kitty", ["net.kovidgoyal.kitty"], "https://sw.kovidgoyal.net/kitty/"), ("WezTerm", ["com.github.wez.wezterm"], "https://wezterm.org"),
        ("Alacritty", ["org.alacritty"], "https://alacritty.org"),
    ]

    /// Known apps that aren't installed and can be downloaded (Settings › Integrations "Not Installed").
    static var missingEditors: [(name: String, download: URL)] { missing(editorIDs, installed: editors) }
    static var missingShells: [(name: String, download: URL)] { missing(shellIDs, installed: shells) }
    private static func missing(_ list: [Known], installed: [App]) -> [(name: String, download: URL)] {
        let have = Set(installed.map(\.name))
        return list.compactMap { k in have.contains(k.name) ? nil : k.download.flatMap(URL.init(string:)).map { (k.name, $0) } }
    }

    private(set) static var editors = installed(editorIDs)
    private(set) static var shells = installed(shellIDs)

    /// Re-scans for installed apps (call when Settings opens / the app becomes active).
    static func refresh() {
        editors = installed(editorIDs)
        shells = installed(shellIDs)
    }

    /// Preferred editor if installed, else Xcode for Xcode projects, Android Studio for Android/Flutter, else VS Code, else first installed.
    static func editor(for repo: Repo) -> App? {
        if let id = AppSettings.editorBundleID, let a = app(id) { return a }
        let names = (try? FileManager.default.contentsOfDirectory(atPath: repo.path)) ?? []
        if names.contains(where: { $0.hasSuffix(".xcodeproj") || $0.hasSuffix(".xcworkspace") }), let a = app("com.apple.dt.Xcode") { return a }
        if ["pubspec.yaml", "build.gradle", "build.gradle.kts", "settings.gradle"].contains(where: names.contains), let a = app("com.google.android.studio") { return a }
        return app("com.microsoft.VSCode") ?? editors.first
    }

    static func icon(forBundleID id: String, size: CGFloat) -> NSImage? {
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: id) else { return nil }
        let i = NSWorkspace.shared.icon(forFile: url.path)
        i.size = NSSize(width: size, height: size)
        return i
    }

    /// "Open in iTerm2"; Terminal (or no shell) uses the own catalog entry, so CJK reads 在终端中打开 without spaces around the name.
    static func openInShellTitle(_ shell: App?) -> String {
        guard let shell, shell.bundleID != "com.apple.Terminal" else { return String(localized: "Open in Terminal", comment: "Main menu item or menu title") }
        return String(localized: "Open in \(shell.name)", comment: "Menu item; terminal app name")
    }

    static func app(_ bundleID: String) -> App? { (editors + shells).first { $0.bundleID == bundleID } }

    private static func installed(_ list: [Known]) -> [App] {
        list.compactMap { k in
            for id in k.ids {
                if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: id) { return App(name: k.name, bundleID: id, url: url) }
            }
            // Fallback for unknown/changed bundle IDs: the app in /Applications or ~/Applications, under its usual name.
            for dir in ["/Applications", NSHomeDirectory() + "/Applications"] {
                let url = URL(fileURLWithPath: "\(dir)/\(k.name).app")
                if let id = Bundle(url: url)?.bundleIdentifier { return App(name: k.name, bundleID: id, url: url) }
            }
            return nil
        }
    }
}

/// Native toolbar menu item: click = open the repo in the preferred editor (its real app icon is the item image);
/// the standard dropdown indicator opens the menu. AppKit draws the single Liquid Glass capsule.
final class OpenInToolbarItem: NSMenuToolbarItem, NSMenuDelegate {
    private weak var controller: MainWindowController?
    private var repo: Repo? { controller?.repo }

    init(controller: MainWindowController) {
        self.controller = controller
        super.init(itemIdentifier: MainWindowController.openInItem)
        label = String(localized: "Open In", comment: "Toolbar item label")
        showsIndicator = true
        target = self
        action = #selector(openPrimary)
        menu = NSMenu()
        menu.delegate = self
        let nc = NotificationCenter.default
        nc.addObserver(self, selector: #selector(update), name: .repoListDidChange, object: nil)
        nc.addObserver(self, selector: #selector(update), name: UserDefaults.didChangeNotification, object: nil)
        nc.addObserver(self, selector: #selector(appActivated), name: NSApplication.didBecomeActiveNotification, object: nil)
        update()
    }

    @objc private func appActivated() { InstalledApps.refresh(); update() }

    @objc private func update() {
        isEnabled = repo != nil
        if CustomEditor.isSelected {
            image = CustomEditor.icon(size: 18)
            toolTip = String(localized: "Open in \(CustomEditor.name)", comment: "Toolbar tooltip; editor app name")
        } else if let repo, let app = InstalledApps.editor(for: repo) {
            image = InstalledApps.icon(forBundleID: app.bundleID, size: 18)
            toolTip = String(localized: "Open in \(app.name)", comment: "Toolbar tooltip; editor app name")
        } else {
            image = NSImage(systemSymbolName: "arrow.up.forward.app", accessibilityDescription: String(localized: "Open In", comment: "Accessibility description for icon"))
            toolTip = String(localized: "Open in Editor", comment: "Tooltip")
        }
    }

    @objc private func openPrimary() { NSApp.sendAction(#selector(MainWindowController.openInEditor(_:)), to: nil, from: nil) }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        for app in InstalledApps.editors {
            let item = NSMenuItem(title: app.name, action: #selector(MainWindowController.openInEditor(_:)), keyEquivalent: "")
            item.image = app.icon
            item.representedObject = app.bundleID
            menu.addItem(item)
        }
        if !CustomEditor.path.isEmpty {
            let item = NSMenuItem(title: CustomEditor.name, action: #selector(MainWindowController.openInEditor(_:)), keyEquivalent: "")
            item.image = CustomEditor.icon(size: 16)
            item.representedObject = CustomEditor.id
            menu.addItem(item)
        }
        if !menu.items.isEmpty { menu.addItem(.separator()) }
        let shell = InstalledApps.app(AppSettings.shellBundleID) ?? InstalledApps.app("com.apple.Terminal")
        let term = menu.addItem(withTitle: InstalledApps.openInShellTitle(shell), action: #selector(MainWindowController.openInTerminal(_:)), keyEquivalent: "")
        term.image = shell?.icon
        let finder = menu.addItem(withTitle: String(localized: "Show in Finder", comment: "Menu item title"), action: #selector(MainWindowController.showInFinder(_:)), keyEquivalent: "")
        finder.image = InstalledApps.icon(forBundleID: "com.apple.finder", size: 16)
        if repo?.githubSlug != nil {
            let hub = menu.addItem(withTitle: String(localized: "View on GitHub", comment: "Menu item title"), action: #selector(MainWindowController.viewOnGitHub(_:)), keyEquivalent: "")
            hub.image = NSImage(systemSymbolName: "globe", accessibilityDescription: nil)
        }
    }
}

extension MainWindowController {
    @objc func openInEditor(_ sender: Any?) {
        guard let repo else { return }
        let rep = (sender as? NSMenuItem)?.representedObject as? String
        if rep == CustomEditor.id || (rep == nil && CustomEditor.isSelected) { return CustomEditor.open(repo.url, window: window) }
        let picked = rep.flatMap { InstalledApps.app($0) }
        guard let app = picked ?? InstalledApps.editor(for: repo) else {
            let r = Alerts.modal(String(localized: "No supported editor found", comment: "Alert title"),
                                 String(localized: "Install an editor such as Visual Studio Code, Grok Build or Xcode, then choose it in Settings > Integrations.", comment: "Alert message"),
                                 buttons: [String(localized: "Open Settings", comment: "Button title"), String(localized: "Cancel", comment: "Button title")])
            if r == 0 { SettingsWindowController.shared.show(paneIndex: 3) }
            return
        }
        open(repo.url, with: app.url)
    }

    @objc func openInTerminal(_ sender: Any?) {
        guard let repo else { return }
        let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: AppSettings.shellBundleID)
            ?? NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.Terminal")
        if let url { open(repo.url, with: url) }
    }

    @objc func showInFinder(_ sender: Any?) {
        guard let repo else { return }
        NSWorkspace.shared.activateFileViewerSelecting([repo.url])
    }

    @objc func viewOnGitHub(_ sender: Any?) {
        guard let url = repo?.githubURL else { return }
        NSWorkspace.shared.open(url)
    }

    private func open(_ folder: URL, with app: URL) {
        Task {
            do { try await NSWorkspace.shared.open([folder], withApplicationAt: app, configuration: NSWorkspace.OpenConfiguration()) }
            catch { Alerts.show(error, on: nil) }
        }
    }
}
