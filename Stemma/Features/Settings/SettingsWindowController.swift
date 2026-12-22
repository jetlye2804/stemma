import AppKit

/// Xcode-style Settings window: sidebar of panes + scrolling content.
final class SettingsWindowController: NSWindowController, NSTableViewDataSource, NSTableViewDelegate {
    static let shared = SettingsWindowController()

    private let panes: [(title: String, symbol: String, pane: NSViewController)] = [
        (String(localized: "General", comment: "Settings pane title"), "gearshape", GeneralSettingsPane()),
        (String(localized: "Appearance", comment: "Settings pane title"), "circle.lefthalf.filled", AppearanceSettingsPane()),
        (String(localized: "Account", comment: "Settings pane title"), "person.crop.circle", AccountSettingsPane()),
        (String(localized: "Integrations", comment: "Settings pane title"), "puzzlepiece.extension", IntegrationsSettingsPane()),
        (String(localized: "Git", comment: "Settings pane title"), "arrow.triangle.branch", GitSettingsPane()),
    ]
    private let table = NSTableView()
    private let content = NSViewController()
    private var current: NSViewController?

    init() {
        let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 760, height: 520),
                         styleMask: [.titled, .closable, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
        w.tabbingMode = .disallowed   // never join the repo windows' tab group
        super.init(window: w)

        // Sidebar
        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("pane"))
        table.addTableColumn(column)
        table.headerView = nil
        table.style = .sourceList
        table.rowSizeStyle = .default
        table.dataSource = self
        table.delegate = self
        let scroll = NSScrollView()
        scroll.documentView = table
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        let sidebarVC = NSViewController()
        let box = NSView()
        scroll.translatesAutoresizingMaskIntoConstraints = false
        box.addSubview(scroll)
        NSLayoutConstraint.activate([
            scroll.topAnchor.constraint(equalTo: box.topAnchor), scroll.bottomAnchor.constraint(equalTo: box.bottomAnchor),
            scroll.leadingAnchor.constraint(equalTo: box.leadingAnchor), scroll.trailingAnchor.constraint(equalTo: box.trailingAnchor),
        ])
        sidebarVC.view = box
        let sidebar = NSSplitViewItem(sidebarWithViewController: sidebarVC)
        sidebar.minimumThickness = 200
        sidebar.maximumThickness = 200
        sidebar.canCollapse = false

        content.view = NSView()
        let split = NSSplitViewController()
        split.addSplitViewItem(sidebar)
        split.addSplitViewItem(NSSplitViewItem(viewController: content))

        w.contentViewController = split
        w.isReleasedWhenClosed = false
        w.contentMinSize = NSSize(width: 680, height: 460)
        w.setContentSize(NSSize(width: 760, height: 520))
        w.center()
        w.setFrameAutosaveName("SettingsWindow")

        let last = UserDefaults.standard.integer(forKey: "settingsPane")
        select(panes.indices.contains(last) ? last : 0)
    }

    required init?(coder: NSCoder) { fatalError() }

    override func showWindow(_ sender: Any?) {
        InstalledApps.refresh()
        super.showWindow(sender)
    }

    /// Shows the window with a pane selected (0 General, 1 Appearance, 2 Account, 3 Integrations, 4 Git).
    func show(paneIndex index: Int) {
        select(index)
        showWindow(nil)
    }

    private func select(_ index: Int) {
        guard panes.indices.contains(index) else { return }
        table.selectRowIndexes([index], byExtendingSelection: false)   // triggers tableViewSelectionDidChange
    }

    private func display(_ index: Int) {
        let item = panes[index]
        window?.title = item.title
        UserDefaults.standard.set(index, forKey: "settingsPane")
        if let old = current { old.view.removeFromSuperview(); old.removeFromParent() }
        content.addChild(item.pane)
        let v = item.pane.view
        v.translatesAutoresizingMaskIntoConstraints = false
        content.view.addSubview(v)
        NSLayoutConstraint.activate([
            v.topAnchor.constraint(equalTo: content.view.topAnchor),
            v.bottomAnchor.constraint(equalTo: content.view.bottomAnchor),
            v.leadingAnchor.constraint(equalTo: content.view.leadingAnchor),
            v.trailingAnchor.constraint(equalTo: content.view.trailingAnchor),
        ])
        current = item.pane
    }

    // MARK: Sidebar

    func numberOfRows(in tableView: NSTableView) -> Int { panes.count }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let item = panes[row]
        let icon = NSImageView(image: NSImage(systemSymbolName: item.symbol, accessibilityDescription: nil)!)
        icon.symbolConfiguration = .init(pointSize: 15, weight: .regular)
        icon.contentTintColor = .controlAccentColor
        icon.widthAnchor.constraint(equalToConstant: 22).isActive = true
        let label = NSTextField(labelWithString: item.title)
        let stack = NSStackView(views: [icon, label])
        stack.spacing = 6
        stack.alignment = .centerY
        let cell = NSTableCellView()
        stack.translatesAutoresizingMaskIntoConstraints = false
        cell.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 4),
            stack.trailingAnchor.constraint(lessThanOrEqualTo: cell.trailingAnchor),
            stack.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
        ])
        return cell
    }

    func tableView(_ tableView: NSTableView, heightOfRow row: Int) -> CGFloat { 30 }

    func tableViewSelectionDidChange(_ notification: Notification) {
        if table.selectedRow >= 0 { display(table.selectedRow) }
    }
}

// MARK: - Panes

private final class GeneralSettingsPane: SettingsPane {
    private static let intervals = [0, 1, 5, 15, 30]
    private let fetch = NSPopUpButton()

    override func makeSections() -> [NSView] {
        for m in Self.intervals { fetch.addItem(withTitle: m == 0 ? String(localized: "Off", comment: "Auto-fetch interval option") : m == 1 ? String(localized: "Every minute", comment: "Auto-fetch interval option") : String(localized: "Every \(m) minutes", comment: "Auto-fetch interval option; number of minutes")) }
        fetch.selectItem(at: Self.intervals.firstIndex(of: AppSettings.autoFetchMinutes) ?? 2)
        fetch.target = self; fetch.action = #selector(fetchChanged)
        language.removeAllItems()
        language.addItem(withTitle: String(localized: "System Default", comment: "Language option: follow the macOS language"))
        language.menu?.addItem(.separator())
        for code in Self.languages {   // each language in its own name, so it can be found whatever the current language is
            language.addItem(withTitle: Locale(identifier: code).localizedString(forIdentifier: code)?.capitalized(with: Locale(identifier: code)) ?? code)
            language.lastItem?.representedObject = code
        }
        let chosen = Self.appLanguage.flatMap { Bundle.preferredLocalizations(from: Self.languages, forPreferences: [$0]).first }
        language.selectItem(at: chosen.flatMap { language.indexOfItem(withRepresentedObject: $0) } ?? 0)
        language.target = self; language.action = #selector(languageChanged)
        return [
            SettingsForm.section(title: String(localized: "Background Fetch", comment: "Title or description text"), rows: [
                FormRow(title: String(localized: "Auto-fetch", comment: "Title or description text"), subtitle: String(localized: "Periodically fetch the selected repository in the background.", comment: "Title or description text"), control: fetch),
            ]),
            SettingsForm.section(title: String(localized: "Language", comment: "Settings section title"), rows: [
                FormRow(title: String(localized: "Language", comment: "Settings row title: app language"), subtitle: String(localized: "Takes effect after Stemma restarts.", comment: "Settings row subtitle under the app language choice"), control: language),
            ]),
        ]
    }

    @objc private func fetchChanged() { AppSettings.autoFetchMinutes = Self.intervals[fetch.indexOfSelectedItem] }

    // MARK: Language
    // The per-app language override is the standard `AppleLanguages` default in this app's own domain: the same value
    // System Settings › Language & Region › Applications writes, so the two stay in sync. It is read at launch only.

    private let language = NSPopUpButton()
    private static let languages = Bundle.main.localizations.filter { $0 != "Base" }.sorted()

    /// The language chosen for this app only; nil = follow macOS.
    private static var appLanguage: String? {
        (UserDefaults.standard.persistentDomain(forName: Bundle.main.bundleIdentifier ?? "")?["AppleLanguages"] as? [String])?.first
    }

    @objc private func languageChanged() {
        let code = language.selectedItem?.representedObject as? String
        guard code != Self.appLanguage else { return }
        if let code { UserDefaults.standard.set([code], forKey: "AppleLanguages") } else { UserDefaults.standard.removeObject(forKey: "AppleLanguages") }
        guard let window = view.window else { return }
        Task {
            let r = await Alerts.ask(String(localized: "Restart Stemma to change the language?", comment: "Alert title after choosing another app language"),
                                     String(localized: "The new language is used the next time Stemma opens.", comment: "Alert detail after choosing another app language"),
                                     buttons: [String(localized: "Restart Now", comment: "Alert button: quit and reopen the app"), String(localized: "Later", comment: "Alert button")], on: window)
            guard r == 0 else { return }
            let config = NSWorkspace.OpenConfiguration()
            config.createsNewApplicationInstance = true
            NSWorkspace.shared.openApplication(at: Bundle.main.bundleURL, configuration: config) { _, error in
                DispatchQueue.main.async { if let error { Alerts.show(error, on: nil) } else { NSApp.terminate(nil) } }
            }
        }
    }
}

private final class AppearanceSettingsPane: SettingsPane {
    override func makeSections() -> [NSView] {
        func icon(_ s: String) -> NSImage? { NSImage(systemSymbolName: s, accessibilityDescription: nil) }
        let items: [(icon: NSImage?, title: String, subtitle: String?, id: String)] = [
            (icon("circle.lefthalf.filled"), String(localized: "System", comment: "Appearance option"), String(localized: "Match the appearance of macOS.", comment: "Appearance option description"), AppSettings.Appearance.system.rawValue),
            (icon("sun.max"), String(localized: "Light", comment: "Appearance option"), nil, AppSettings.Appearance.light.rawValue),
            (icon("moon"), String(localized: "Dark", comment: "Appearance option"), nil, AppSettings.Appearance.dark.rawValue),
        ]
        let rows = SettingsForm.choiceRows(items, selected: AppSettings.appearance.rawValue) {
            AppSettings.appearance = AppSettings.Appearance(rawValue: $0) ?? .system
        }
        return [SettingsForm.section(title: String(localized: "Appearance", comment: "Title or description text"), rows: rows)]
    }
}

private final class AccountSettingsPane: SettingsPane {
    private let account = AccountViewController()

    override func makeSections() -> [NSView] {
        addChild(account)
        let v = account.view
        v.translatesAutoresizingMaskIntoConstraints = false
        let compact = v.heightAnchor.constraint(equalToConstant: 340)   // module B's view sets its own height once it has content
        compact.priority = .init(1)
        compact.isActive = true
        // The Account view isn't a FormRow, so wrap it in a bare group.
        let group = RoundedGroup()
        group.addSubview(v)
        NSLayoutConstraint.activate([
            v.topAnchor.constraint(equalTo: group.topAnchor), v.bottomAnchor.constraint(equalTo: group.bottomAnchor),
            v.leadingAnchor.constraint(equalTo: group.leadingAnchor), v.trailingAnchor.constraint(equalTo: group.trailingAnchor),
        ])
        let title = NSTextField(labelWithString: String(localized: "GitHub", comment: "Label text"))
        title.font = .systemFont(ofSize: NSFont.systemFontSize, weight: .semibold)
        let s = NSStackView(views: [title, group])
        s.orientation = .vertical
        s.alignment = .width
        s.spacing = 6
        s.pinArrangedWidths()
        return [s]
    }
}

private final class IntegrationsSettingsPane: SettingsPane {
    override func viewWillAppear() {
        super.viewWillAppear()
        reload()   // installed apps may have changed
    }

    override func makeSections() -> [NSView] {
        func items(_ apps: [InstalledApps.App]) -> [(icon: NSImage?, title: String, subtitle: String?, id: String)] {
            apps.map { app in
                let icon = InstalledApps.icon(forBundleID: app.bundleID, size: 24)
                return (icon, app.name, nil, app.bundleID)
            }
        }
        let auto: (icon: NSImage?, title: String, subtitle: String?, id: String) =
            (NSImage(systemSymbolName: "wand.and.stars", accessibilityDescription: nil), String(localized: "Automatic", comment: "Editor choice: pick editor by project type"),
             String(localized: "Xcode for Xcode projects, Android Studio for Android/Flutter, otherwise VS Code.", comment: "Description of the automatic editor choice"), "")
        let custom: (icon: NSImage?, title: String, subtitle: String?, id: String) = CustomEditor.path.isEmpty
            ? (NSImage(systemSymbolName: "terminal", accessibilityDescription: nil), String(localized: "Custom…", comment: "Editor choice: user-defined app or command"),
               String(localized: "Any app or command-line editor.", comment: "Description of the custom editor choice"), CustomEditor.id)
            : (CustomEditor.icon(size: 24), String(localized: "Custom: \(CustomEditor.name)", comment: "Editor choice; custom editor name"), CustomEditor.path, CustomEditor.id)
        let customSection = customEditorSection()
        customSection.isHidden = AppSettings.editorBundleID != CustomEditor.id
        let editors = SettingsForm.choiceRows([auto] + items(InstalledApps.editors) + [custom], selected: AppSettings.editorBundleID ?? "") { [weak self] id in
            AppSettings.editorBundleID = id.isEmpty ? nil : id
            customSection.isHidden = id != CustomEditor.id
            if id == CustomEditor.id, CustomEditor.path.isEmpty { self?.chooseCustomEditor() }
        }
        var shellID = AppSettings.shellBundleID
        if InstalledApps.app(shellID) == nil { shellID = "com.apple.Terminal" }   // same fallback as openInTerminal
        let shells = SettingsForm.choiceRows(items(InstalledApps.shells), selected: shellID) { AppSettings.shellBundleID = $0 }
        var sections = [SettingsForm.section(title: String(localized: "Editor", comment: "Title or description text"), rows: editors),
                        customSection,
                        SettingsForm.section(title: String(localized: "Terminal", comment: "Title or description text"), rows: shells)]
        let missing = InstalledApps.missingEditors + InstalledApps.missingShells
        if !missing.isEmpty {
            let rows = missing.map { app in
                let get = ClosureButton(title: String(localized: "Download", comment: "Settings: open an app's download page")) { NSWorkspace.shared.open(app.download) }
                get.bezelStyle = .glass
                get.controlSize = .small
                get.toolTip = app.download.absoluteString
                // Bundled 64px logos (AppIcons/appicon-<key>.png); dashed placeholder if one is missing.
                let key = ["IntelliJ IDEA": "intellij", "Sublime Text": "sublime", "VS Code": "vscode", "Android Studio": "androidstudio", "Grok Build": "grokbuild"][app.name] ?? app.name.lowercased()
                if let logo = Bundle.main.image(forResource: "appicon-\(key)") {
                    logo.size = NSSize(width: 24, height: 24)
                    return FormRow(icon: logo, title: app.name, control: get)
                }
                return FormRow(icon: NSImage(systemSymbolName: "app.dashed", accessibilityDescription: nil), iconTint: .tertiaryLabelColor, title: app.name, control: get)
            }
            sections.append(SettingsForm.section(title: String(localized: "Not Installed", comment: "Settings section: known editors/terminals that aren't installed"), rows: rows,
                                                 footer: String(localized: "Install one and it appears above, ready to pick.", comment: "Settings footnote under Not Installed")))
        }
        return sections
    }
}

extension IntegrationsSettingsPane {
    /// Path [Choose…] + Arguments for the custom editor; shown while "Custom…" is the selected editor.
    fileprivate func customEditorSection() -> NSView {
        let path = NSTextField(string: CustomEditor.path)
        path.placeholderString = String(localized: "App or executable", comment: "Custom editor path placeholder")
        path.lineBreakMode = .byTruncatingHead
        path.cell?.sendsActionOnEndEditing = true
        let choose = ClosureButton(title: String(localized: "Choose…", comment: "Button title")) { [weak self] in self?.chooseCustomEditor() }
        let clear = ClosureButton(title: String(localized: "Clear", comment: "Button: forget the custom editor")) { [weak self] in
            CustomEditor.path = ""
            CustomEditor.arguments = CustomEditor.placeholder
            if AppSettings.editorBundleID == CustomEditor.id { AppSettings.editorBundleID = nil }   // back to Automatic
            self?.reload()
        }
        clear.isEnabled = !CustomEditor.path.isEmpty
        clear.toolTip = String(localized: "Remove the custom editor and use Automatic", comment: "Tooltip for the Clear button")
        let pathRow = NSStackView(views: [path, choose, clear])
        pathRow.spacing = 8
        let args = NSTextField(string: CustomEditor.arguments)
        args.placeholderString = CustomEditor.placeholder
        args.cell?.sendsActionOnEndEditing = true
        let saver = CustomEditorFieldSaver(path: path, args: args) { [weak self] in self?.reload() }
        path.target = saver; path.action = #selector(CustomEditorFieldSaver.save(_:))
        args.target = saver; args.action = #selector(CustomEditorFieldSaver.save(_:))
        objc_setAssociatedObject(path, &CustomEditorFieldSaver.key, saver, .OBJC_ASSOCIATION_RETAIN)
        let pathFormRow = FormRow(title: String(localized: "Path", comment: "Form label: custom editor path"), control: pathRow)
        path.setContentHuggingPriority(.init(1), for: .horizontal)   // the field takes the slack, not Choose…
        for b in [choose, clear] { b.widthAnchor.constraint(equalToConstant: b.fittingSize.width).isActive = true }
        let argsFormRow = FormRow(title: String(localized: "Arguments", comment: "Form label: custom editor arguments"), control: args)
        for r in [pathFormRow, argsFormRow] { r.titleLabel.alignment = .right }
        defer {   // fields share edges, labels right-aligned against them; needs both rows in the section first
            path.leadingAnchor.constraint(equalTo: args.leadingAnchor).isActive = true
            clear.trailingAnchor.constraint(equalTo: args.trailingAnchor).isActive = true
            pathFormRow.titleLabel.trailingAnchor.constraint(equalTo: argsFormRow.titleLabel.trailingAnchor).isActive = true
        }
        return SettingsForm.section(title: String(localized: "Custom Editor", comment: "Settings section title"), rows: [
            pathFormRow,
            argsFormRow,
        ], footer: String(localized: "\(CustomEditor.placeholder) is replaced with the folder or file to open.", comment: "Footnote under custom editor; placeholder token"))
    }

    fileprivate func chooseCustomEditor() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.directoryURL = URL(fileURLWithPath: "/Applications")
        panel.prompt = String(localized: "Choose", comment: "Open panel button")
        panel.message = String(localized: "Choose an editor app or executable", comment: "Open panel message")
        let done: (NSApplication.ModalResponse) -> Void = { [weak self] r in
            guard r == .OK, let url = panel.url else { return }
            CustomEditor.path = url.path
            AppSettings.editorBundleID = CustomEditor.id
            self?.reload()
        }
        if let w = view.window { panel.beginSheetModal(for: w, completionHandler: done) } else { done(panel.runModal()) }
    }
}

private final class CustomEditorFieldSaver: NSObject {
    nonisolated(unsafe) static var key = 0
    weak var path: NSTextField?, args: NSTextField?
    let pathChanged: () -> Void
    init(path: NSTextField, args: NSTextField, pathChanged: @escaping () -> Void) { self.path = path; self.args = args; self.pathChanged = pathChanged }
    @objc func save(_ sender: NSTextField) {
        let v = sender.stringValue.trimmingCharacters(in: .whitespaces)
        if sender === args { CustomEditor.arguments = v.isEmpty ? CustomEditor.placeholder : v; return }
        guard v != CustomEditor.path else { return }
        CustomEditor.path = (v as NSString).expandingTildeInPath
        pathChanged()   // refresh the "Custom: <name>" row
    }
}

private final class GitSettingsPane: SettingsPane, NSTextFieldDelegate {
    private let name = NSTextField(), email = NSTextField(), branch = NSTextField()
    private lazy var fields: [(NSTextField, String)] = [(name, "user.name"), (email, "user.email"), (branch, "init.defaultBranch")]
    private var saved: [String: String] = [:]
    private var edited: Set<String> = []
    private let errorRow = FormRow(icon: NSImage(systemSymbolName: "exclamationmark.triangle.fill", accessibilityDescription: String(localized: "Error", comment: "Accessibility description for icon")),
                                   iconTint: .systemOrange, title: "")

    override func makeSections() -> [NSView] {
        name.placeholderString = String(localized: "Your Name", comment: "Text field placeholder")
        email.placeholderString = "you@example.com"
        branch.placeholderString = "main"
        for (f, _) in fields {
            f.delegate = self
            f.alignment = .right
            f.translatesAutoresizingMaskIntoConstraints = false
            f.widthAnchor.constraint(equalToConstant: 240).isActive = true
        }
        errorRow.isHidden = true
        defer { Task { await load() } }
        return [
            SettingsForm.section(title: String(localized: "Identity", comment: "Title or description text"), rows: [
                FormRow(title: String(localized: "Name", comment: "Title or description text"), control: name),
                FormRow(title: String(localized: "Email", comment: "Title or description text"), control: email),
                errorRow,
            ], footer: String(localized: "Used for your commits. Saved to your global git config (~/.gitconfig) when you finish editing.", comment: "Footer under Git identity settings")),
            SettingsForm.section(title: String(localized: "Defaults", comment: "Title or description text"), rows: [
                FormRow(title: String(localized: "Default branch name", comment: "Title or description text"), subtitle: String(localized: "Used when creating new repositories.", comment: "Title or description text"), control: branch),
            ]),
        ]
    }

    private func load() async {
        for (f, key) in fields {
            var v = ""
            do { v = try await GitClient.global(["config", "--global", "--get", key]).trimmingCharacters(in: .whitespacesAndNewlines) }
            catch let e as GitError where e.status == 1 {}   // key not set
            catch { show(error.localizedDescription) }
            saved[key] = v
            if !edited.contains(key) && f.currentEditor() == nil { f.stringValue = v }
        }
    }

    func controlTextDidChange(_ obj: Notification) {
        if let f = obj.object as? NSTextField, let key = fields.first(where: { $0.0 === f })?.1 { edited.insert(key) }
    }

    func controlTextDidEndEditing(_ obj: Notification) {
        guard let f = obj.object as? NSTextField, let key = fields.first(where: { $0.0 === f })?.1 else { return }
        let value = f.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        f.stringValue = value
        errorRow.isHidden = true
        guard value != saved[key] else { return }
        if key == "user.email", !value.isEmpty, value.range(of: #"^[^@\s]+@[^@\s]+$"#, options: .regularExpression) == nil {
            return show(String(localized: "“\(value)” doesn't look like an email address.", comment: "Validation error; entered value"))
        }
        if key == "init.defaultBranch", value.rangeOfCharacter(from: .whitespacesAndNewlines) != nil {
            return show(String(localized: "Branch names can't contain spaces.", comment: "Validation error for default branch name"))
        }
        Task {
            do {
                if value.isEmpty {
                    if saved[key]?.isEmpty == false { _ = try await GitClient.global(["config", "--global", "--unset", key]) }
                } else {
                    _ = try await GitClient.global(["config", "--global", key, value])
                }
                saved[key] = value
                edited.remove(key)
                errorRow.isHidden = true
            } catch { show(error.localizedDescription) }
        }
    }

    private func show(_ message: String) {
        errorRow.titleLabel.stringValue = message
        errorRow.isHidden = false
    }
}
