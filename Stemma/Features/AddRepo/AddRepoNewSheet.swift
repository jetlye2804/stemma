import AppKit

/// "New Repository" sheet: git init (+ README / .gitignore / initial commit), optional publish to GitHub.
final class AddRepoNewSheet: AddRepoSheetController {
    private let nameField = NSTextField(string: "")
    private let descField = NSTextField(string: "")
    private let branchField = NSTextField(string: "main")
    private let readmeCheck = NSButton(checkboxWithTitle: String(localized: "Initialize with a README", comment: "Button title"), target: nil, action: nil)
    private let ignorePopup = NSPopUpButton(frame: .zero, pullsDown: false)
    private let protocolRow = AddRepoProtocol.picker {}
    private let publishCheck = NSButton(checkboxWithTitle: String(localized: "Publish to GitHub", comment: "Button title"), target: nil, action: nil)
    private let privateCheck = NSButton(checkboxWithTitle: String(localized: "Keep this code private", comment: "Button title"), target: nil, action: nil)

    private var hintRow: NSGridRow?

    override func loadView() {
        nameField.placeholderString = "my-project"
        descField.placeholderString = String(localized: "Optional", comment: "Text field placeholder")
        nameField.delegate = self
        ignorePopup.addItems(withTitles: AddRepoIgnoreTemplate.allCases.map(\.title))
        readmeCheck.state = .on
        privateCheck.state = .on
        privateCheck.isEnabled = false
        publishCheck.target = self; publishCheck.action = #selector(publishToggled)
        publishCheck.isEnabled = false   // enabled once gh is confirmed signed in
        publishCheck.toolTip = String(localized: "Checking GitHub sign-in…", comment: "Tooltip")
        pathHint.textColor = .secondaryLabelColor
        pathHint.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        pathHint.lineBreakMode = .byTruncatingMiddle

        let title = NSTextField(labelWithString: String(localized: "New Repository", comment: "Label text"))
        title.font = .boldSystemFont(ofSize: 15)

        let grid = Self.makeGrid([
            [Self.makeLabel(String(localized: "Name:", comment: "Form label")), nameField],
            [Self.makeLabel(String(localized: "Local path:", comment: "Form label")), makeParentRow()],
            [NSGridCell.emptyContentView, pathHint],
            [Self.makeLabel(String(localized: "Description:", comment: "Form label")), descField],
            [Self.makeLabel(String(localized: "Default branch:", comment: "Form label")), branchField],
            [Self.makeLabel(".gitignore:"), ignorePopup],
            [NSGridCell.emptyContentView, readmeCheck],
            [NSGridCell.emptyContentView, publishCheck],
            [NSGridCell.emptyContentView, privateCheck],
            [Self.makeLabel(String(localized: "Protocol:", comment: "Form label: HTTPS or SSH")), protocolRow],
        ])
        grid.row(at: 2).topPadding = -4
        hintRow = grid.row(at: 2)
        grid.cell(for: protocolRow)?.row?.isHidden = true   // only matters when publishing

        primaryButton.title = String(localized: "Create Repository", comment: "Button title")
        installContent([title, grid])
        updateHint()
        branchField.stringValue = "main"
        Task {
            let b = (try? await GitClient.global(["config", "--global", "init.defaultBranch"]))?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            if !b.isEmpty { branchField.stringValue = b }
            let ok = await GH.isLoggedIn()
            publishCheck.isEnabled = ok
            publishCheck.toolTip = ok ? nil : GH.isInstalled ? String(localized: "Sign in under Settings › Account to publish", comment: "Tooltip on disabled Publish checkbox") : String(localized: "Install the GitHub CLI (brew install gh) to publish", comment: "Tooltip on disabled Publish checkbox")
        }
    }

    override func viewDidAppear() {
        super.viewDidAppear()
        view.window?.makeFirstResponder(nameField)
    }

    override func controlTextDidChange(_ obj: Notification) { updateHint() }

    private func updateHint() {
        let n = nameField.stringValue
        pathHint.stringValue = n.isEmpty ? "" : String(localized: "Will be created at \(parentURL.appendingPathComponent(n).path)", comment: "Path hint; folder path")
        hintRow?.isHidden = n.isEmpty
    }

    @objc private func publishToggled() {
        privateCheck.isEnabled = publishCheck.state == .on
        if let row = (protocolRow.superview as? NSGridView)?.cell(for: protocolRow)?.row { row.isHidden = publishCheck.state != .on }
        if publishCheck.state == .on { readmeCheck.state = .on }   // pushing needs at least one commit
        readmeCheck.isEnabled = publishCheck.state != .on
    }

    override func primaryAction() {
        let name = nameField.stringValue.trimmingCharacters(in: .whitespaces)
        let branch = branchField.stringValue.trimmingCharacters(in: .whitespaces)
        guard AddRepoSupport.validName(name) else { return showError(String(localized: "Enter a valid repository name (no slashes, colons or leading dot).", comment: "Validation error message")) }
        guard !branch.isEmpty, !branch.contains(" ") else { return showError(String(localized: "Enter a valid default branch name.", comment: "Validation error message")) }
        let dest = parentURL.appendingPathComponent(name)
        guard FileManager.default.fileExists(atPath: parentURL.path) else { return showError(String(localized: "The parent folder does not exist.", comment: "Validation error message")) }
        guard !FileManager.default.fileExists(atPath: dest.path) else { return showError(String(localized: "A folder named “\(name)” already exists there.", comment: "Validation error; folder name")) }
        showError(nil)
        setBusy(true)
        let desc = descField.stringValue
        let readme = readmeCheck.state == .on
        let ignore = AddRepoIgnoreTemplate.allCases[max(0, ignorePopup.indexOfSelectedItem)]
        let publish = publishCheck.state == .on, isPrivate = privateCheck.state == .on, useSSH = AddRepoProtocol.ssh
        let parent = view.window?.sheetParent
        task = Task {
            var created = false, added = false
            do {
                try FileManager.default.createDirectory(at: dest, withIntermediateDirectories: false)
                created = true
                let git = GitClient(dest)
                try await git.run("init", "-q", "-b", branch)
                if readme {
                    let d = desc.trimmingCharacters(in: .whitespacesAndNewlines)
                    try ("# \(name)\n" + (d.isEmpty ? "" : "\n\(d)\n")).write(to: dest.appendingPathComponent("README.md"), atomically: true, encoding: .utf8)
                }
                if ignore != .none { try ignore.contents.write(to: dest.appendingPathComponent(".gitignore"), atomically: true, encoding: .utf8) }
                if readme || ignore != .none {
                    try await git.run("add", "-A")
                    try await git.run("commit", "-q", "-m", "Initial commit")
                }
                try Task.checkCancellation()
                var repo = try await RepoStore.shared.add(path: dest.path)
                added = true
                if Task.isCancelled { RepoStore.shared.remove(repo); throw CancellationError() }
                task = nil   // committed to the result; Cancel now only closes the sheet
                var publishError: String?
                if publish {
                    do {
                        try await GH.run(AddRepoSupport.publishArguments(name: name, isPrivate: isPrivate, description: desc), cwd: dest)
                        if let remote = await git.remoteURL(), let slug = GitClient.githubSlug(fromRemote: remote) {
                            repo.githubSlug = slug
                            // gh picks the remote URL from its own git_protocol; use the protocol chosen here.
                            let wanted = AddRepoSupport.githubURL(slug: slug, ssh: useSSH)
                            if remote != wanted { _ = try? await git.run("remote", "set-url", "origin", wanted) }
                        }
                        repo.isPrivate = isPrivate
                        RepoStore.shared.update(repo)
                    } catch { publishError = error.localizedDescription }
                }
                setBusy(false)
                finish(repo)
                if let publishError, let window = parent ?? NSApp.mainWindow {
                    await Alerts.ask(String(localized: "Repository created, but publishing failed", comment: "Alert title"), publishError, on: window)
                }
            } catch {
                if created && (!added || error is CancellationError) { try? FileManager.default.removeItem(at: dest) }   // only what this sheet created
                if error is CancellationError { return }
                setBusy(false)
                showError(error.localizedDescription)
            }
        }
    }
}
