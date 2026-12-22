import AppKit

private enum AddRepoListRow {
    case header(String)
    case repo(AddRepoGHRepo)
}

/// "Clone Repository" sheet: GitHub.com list (via gh) or a URL, destination folder, determinate progress.
final class AddRepoCloneSheet: AddRepoSheetController, NSTableViewDataSource, NSTableViewDelegate, NSSearchFieldDelegate {
    private let source = NSSegmentedControl(labels: [String(localized: "GitHub.com", comment: "Segmented control label"), "URL"], trackingMode: .selectOne, target: nil, action: nil)
    private let searchField = NSSearchField()
    private let table = NSTableView()
    private let scroll = NSScrollView()
    private var box: ChangesFieldBox!
    private let stateView = NSStackView()
    private let stateIcon = NSImageView()
    private let stateTitle = NSTextField(labelWithString: "")
    private let stateDetail = NSTextField(wrappingLabelWithString: "")
    private let stateSpinner = NSProgressIndicator()
    private let retryButton = NSButton(title: String(localized: "Retry", comment: "Button title"), target: nil, action: nil)
    private let githubPane = NSView()
    private let urlPane = NSView()
    private let urlField = NSTextField(string: "")
    private let nameField = NSTextField(string: "")
    private let progress = NSProgressIndicator()
    private let progressLabel = NSTextField(labelWithString: "")

    /// `owner/name` to preselect once the GitHub list has loaded.
    var prefill: String?
    private var allRepos: [AddRepoGHRepo] = []
    private var rows: [AddRepoListRow] = []
    private var nameEdited = false
    private var cloning = false

    fileprivate var selectedRepo: AddRepoGHRepo? {
        let r = table.selectedRow
        guard rows.indices.contains(r), case .repo(let repo) = rows[r] else { return nil }
        return repo
    }

    override func loadView() {
        let title = NSTextField(labelWithString: String(localized: "Clone Repository", comment: "Label text"))
        title.font = .boldSystemFont(ofSize: 15)

        source.selectedSegment = 0
        source.target = self; source.action = #selector(sourceChanged)
        GHKit.liquidSegmented(source)

        buildGitHubPane()
        buildURLPane()
        let panes = NSView()
        for p in [githubPane, urlPane] {
            p.translatesAutoresizingMaskIntoConstraints = false
            panes.addSubview(p)
            NSLayoutConstraint.activate([
                p.topAnchor.constraint(equalTo: panes.topAnchor), p.bottomAnchor.constraint(equalTo: panes.bottomAnchor),
                p.leadingAnchor.constraint(equalTo: panes.leadingAnchor), p.trailingAnchor.constraint(equalTo: panes.trailingAnchor),
            ])
        }
        paneHeight = panes.heightAnchor.constraint(equalToConstant: 250)
        paneHeight.isActive = true
        urlPane.isHidden = true

        nameField.delegate = self
        nameField.placeholderString = String(localized: "Folder name", comment: "Text field placeholder")
        pathHint.textColor = .secondaryLabelColor
        pathHint.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        pathHint.lineBreakMode = .byTruncatingMiddle
        let protocolRow = AddRepoProtocol.picker { [weak self] in self?.suggestName(); self?.updatePrimary() }
        let grid = Self.makeGrid([
            [Self.makeLabel(String(localized: "Protocol:", comment: "Form label: HTTPS or SSH")), protocolRow],
            [Self.makeLabel(String(localized: "Local path:", comment: "Form label")), makeParentRow()],
            [Self.makeLabel(String(localized: "Folder name:", comment: "Form label")), nameField],
            [NSGridCell.emptyContentView, pathHint],
        ])
        grid.row(at: 3).topPadding = -4
        hintRow = grid.row(at: 3)

        progress.isIndeterminate = false
        progress.minValue = 0; progress.maxValue = 1
        progressLabel.textColor = .secondaryLabelColor
        progressLabel.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        let progressStack = NSStackView(views: [progress, progressLabel])
        progressStack.orientation = .vertical; progressStack.alignment = .leading; progressStack.spacing = 4
        progress.widthAnchor.constraint(equalTo: progressStack.widthAnchor).isActive = true
        progressStack.isHidden = true
        self.progressStack = progressStack

        primaryButton.title = String(localized: "Clone", comment: "Button title")
        installContent([title, NSStackView(views: [source]), panes, grid, progressStack])
        updateHint()
        updatePrimary()
        Task { await loadRepos() }
    }

    private var progressStack: NSStackView!
    private var paneHeight: NSLayoutConstraint!
    private var hintRow: NSGridRow?

    override func viewDidAppear() {
        super.viewDidAppear()
        view.window?.makeFirstResponder(searchField)
    }

    // MARK: Panes

    private func buildGitHubPane() {
        searchField.placeholderString = String(localized: "Filter repositories", comment: "Text field placeholder")
        searchField.delegate = self
        let col = NSTableColumn(identifier: .init("repo"))
        table.addTableColumn(col)
        table.headerView = nil
        table.style = .inset
        table.rowHeight = 44
        table.dataSource = self; table.delegate = self
        table.doubleAction = #selector(primaryAction); table.target = self
        scroll.documentView = table
        scroll.hasVerticalScroller = true
        scroll.borderType = .noBorder
        scroll.drawsBackground = false
        box = ChangesFieldBox(content: scroll)

        stateIcon.symbolConfiguration = .init(pointSize: 28, weight: .light)
        stateTitle.font = .boldSystemFont(ofSize: 13)
        stateDetail.alignment = .center
        stateDetail.textColor = .secondaryLabelColor
        stateDetail.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        stateSpinner.style = .spinning; stateSpinner.controlSize = .small
        stateSpinner.isDisplayedWhenStopped = false
        retryButton.target = self; retryButton.action = #selector(retry)
        for v in [stateIcon, stateSpinner, stateTitle, stateDetail, retryButton] { stateView.addArrangedSubview(v) }
        stateView.orientation = .vertical; stateView.alignment = .centerX; stateView.spacing = 8
        stateDetail.preferredMaxLayoutWidth = 360

        for v in [searchField, box, stateView] as [NSView] {
            v.translatesAutoresizingMaskIntoConstraints = false
            githubPane.addSubview(v)
        }
        NSLayoutConstraint.activate([
            searchField.topAnchor.constraint(equalTo: githubPane.topAnchor),
            searchField.leadingAnchor.constraint(equalTo: githubPane.leadingAnchor),
            searchField.trailingAnchor.constraint(equalTo: githubPane.trailingAnchor),
            box.topAnchor.constraint(equalTo: searchField.bottomAnchor, constant: 8),
            box.bottomAnchor.constraint(equalTo: githubPane.bottomAnchor),
            box.leadingAnchor.constraint(equalTo: githubPane.leadingAnchor),
            box.trailingAnchor.constraint(equalTo: githubPane.trailingAnchor),
            stateView.centerXAnchor.constraint(equalTo: box.centerXAnchor),
            stateView.centerYAnchor.constraint(equalTo: box.centerYAnchor),
            stateView.widthAnchor.constraint(lessThanOrEqualTo: box.widthAnchor, constant: -40),
        ])
    }

    private func buildURLPane() {
        urlField.placeholderString = String(localized: "https://github.com/owner/repo.git  or  owner/repo", comment: "Text field placeholder")
        urlField.delegate = self
        let hint = NSTextField(wrappingLabelWithString: String(localized: "Enter any git URL (https or ssh), a local path, or a GitHub owner/repo shorthand.", comment: "Hint under the clone URL field"))
        hint.textColor = .secondaryLabelColor
        hint.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        for v in [urlField, hint] as [NSView] {
            v.translatesAutoresizingMaskIntoConstraints = false
            urlPane.addSubview(v)
        }
        NSLayoutConstraint.activate([
            urlField.topAnchor.constraint(equalTo: urlPane.topAnchor),
            urlField.leadingAnchor.constraint(equalTo: urlPane.leadingAnchor),
            urlField.trailingAnchor.constraint(equalTo: urlPane.trailingAnchor),
            hint.topAnchor.constraint(equalTo: urlField.bottomAnchor, constant: 8),
            hint.leadingAnchor.constraint(equalTo: urlPane.leadingAnchor),
            hint.trailingAnchor.constraint(equalTo: urlPane.trailingAnchor),
        ])
    }

    @objc private func sourceChanged() {
        let gh = source.selectedSegment == 0
        githubPane.isHidden = !gh
        urlPane.isHidden = gh
        paneHeight.constant = gh ? 250 : 64
        view.window?.makeFirstResponder(gh ? searchField : urlField)
        suggestName()
        updatePrimary()
    }

    // MARK: GitHub list

    private enum ListState { case loading, list, message(symbol: String, title: String, detail: String, retry: Bool) }

    private func setState(_ s: ListState) {
        switch s {
        case .loading:
            stateView.isHidden = false
            stateIcon.isHidden = true; stateTitle.stringValue = String(localized: "Loading repositories…", comment: "Label text"); stateDetail.isHidden = true
            retryButton.isHidden = true; stateSpinner.startAnimation(nil)
        case .list:
            stateView.isHidden = true; stateSpinner.stopAnimation(nil)
        case .message(let symbol, let title, let detail, let retry):
            stateView.isHidden = false; stateSpinner.stopAnimation(nil)
            stateIcon.isHidden = false
            stateIcon.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
            stateIcon.contentTintColor = symbol == "exclamationmark.triangle" ? .systemRed : .systemOrange
            stateTitle.stringValue = title
            stateDetail.stringValue = detail; stateDetail.isHidden = false
            retryButton.isHidden = !retry
        }
    }

    @objc private func retry() { Task { await loadRepos() } }

    private func loadRepos() async {
        setState(.loading)
        guard GH.isInstalled else {
            return setState(.message(symbol: "terminal", title: String(localized: "GitHub CLI not found", comment: "Title or description text"),
                                     detail: String(localized: "Install it with “brew install gh”, then sign in under Settings › Account. You can still clone with the URL tab.", comment: "Title or description text"), retry: true))
        }
        guard await GH.isLoggedIn() else {
            return setState(.message(symbol: "person.crop.circle.badge.exclamationmark", title: String(localized: "Not signed in to GitHub", comment: "Title or description text"),
                                     detail: String(localized: "Sign in under Settings › Account to list your repositories. You can still clone with the URL tab.", comment: "Title or description text"), retry: true))
        }
        do {
            allRepos = try await AddRepoGHRepo.loadAll(force: true)
            rebuildRows()
            if let prefill, let row = rows.firstIndex(where: { if case .repo(let r) = $0 { r.fullName == prefill } else { false } }) {
                table.selectRowIndexes([row], byExtendingSelection: false)   // opened from the repo switcher's "On GitHub" list
                table.scrollRowToVisible(row)
            }
            setState(allRepos.isEmpty ? .message(symbol: "tray", title: String(localized: "No repositories", comment: "Title or description text"), detail: String(localized: "Your GitHub account has no repositories yet.", comment: "Title or description text"), retry: true) : .list)
        } catch {
            setState(.message(symbol: "exclamationmark.triangle", title: String(localized: "Couldn’t load repositories", comment: "Title or description text"), detail: error.localizedDescription, retry: true))
        }
    }

    private func rebuildRows() {
        let q = searchField.stringValue.trimmingCharacters(in: .whitespaces).lowercased()
        let matches = allRepos.filter { q.isEmpty || $0.fullName.lowercased().contains(q) || ($0.description?.lowercased().contains(q) ?? false) }
        var order: [String] = []
        for r in matches where !order.contains(r.owner.login) { order.append(r.owner.login) }   // owners by most recent activity
        rows = order.flatMap { owner in [AddRepoListRow.header(owner)] + matches.filter { $0.owner.login == owner }.map(AddRepoListRow.repo) }
        table.reloadData()
        updatePrimary()
    }

    // MARK: Table

    func numberOfRows(in tableView: NSTableView) -> Int { rows.count }

    func tableView(_ tableView: NSTableView, shouldSelectRow row: Int) -> Bool {
        if case .repo = rows[row] { return true }
        return false
    }

    func tableView(_ tableView: NSTableView, heightOfRow row: Int) -> CGFloat {
        if case .header = rows[row] { return row == 0 ? 24 : 36 }   // extra space above every owner after the first
        return 44
    }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        switch rows[row] {
        case .header(let owner):
            let l = NSTextField(labelWithString: owner)
            l.font = .boldSystemFont(ofSize: 11)
            l.textColor = .secondaryLabelColor
            return Self.pinned(l, bottom: true)
        case .repo(let r):
            let name = NSTextField(labelWithString: r.name)
            name.font = .systemFont(ofSize: 13, weight: .medium)
            name.lineBreakMode = .byTruncatingTail
            name.setContentCompressionResistancePriority(.init(1), for: .horizontal)
            let lock = NSImageView(image: NSImage(systemSymbolName: "lock.fill", accessibilityDescription: String(localized: "Private", comment: "Accessibility description for icon")) ?? NSImage())
            lock.contentTintColor = .secondaryLabelColor
            lock.isHidden = !r.isPrivate
            lock.setContentHuggingPriority(.required, for: .horizontal)
            let top = NSStackView(views: [name, lock])
            top.spacing = 6
            var detail = (r.description ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            if let d = r.updatedAt { detail += (detail.isEmpty ? "" : " · ") + String(localized: "Updated \(HistoryFormat.ago(d))", comment: "Repository list detail; relative date such as 3 days ago") }
            let sub = NSTextField(labelWithString: detail)
            sub.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
            sub.textColor = .secondaryLabelColor
            sub.lineBreakMode = .byTruncatingTail
            sub.setContentCompressionResistancePriority(.init(1), for: .horizontal)
            let cell = NSStackView(views: [top, sub])
            cell.orientation = .vertical; cell.alignment = .leading; cell.spacing = 1
            return Self.pinned(cell, bottom: false)
        }
    }

    /// Wraps a row's content: leading-aligned, vertically centred (repos) or sitting on the row's bottom (owner headers).
    private static func pinned(_ v: NSView, bottom: Bool) -> NSView {
        let box = NSTableCellView()
        v.translatesAutoresizingMaskIntoConstraints = false
        box.addSubview(v)
        NSLayoutConstraint.activate([
            v.leadingAnchor.constraint(equalTo: box.leadingAnchor),
            v.trailingAnchor.constraint(equalTo: box.trailingAnchor),
            bottom ? v.bottomAnchor.constraint(equalTo: box.bottomAnchor, constant: -4) : v.centerYAnchor.constraint(equalTo: box.centerYAnchor),
        ])
        return box
    }

    func tableViewSelectionDidChange(_ notification: Notification) {
        suggestName()
        updatePrimary()
    }

    // MARK: Fields

    override func controlTextDidChange(_ obj: Notification) {
        switch obj.object as? NSTextField {
        case searchField: rebuildRows()
        case nameField: nameEdited = true
        case urlField: suggestName()
        default: break
        }
        updateHint()
        updatePrimary()
    }

    private var currentURL: String? {
        source.selectedSegment == 0 ? selectedRepo.map { AddRepoSupport.githubURL(slug: $0.fullName, ssh: AddRepoProtocol.ssh) }
                                    : AddRepoSupport.cloneURL(from: urlField.stringValue, ssh: AddRepoProtocol.ssh)
    }

    private func suggestName() {
        guard !nameEdited || nameField.stringValue.isEmpty else { return updateHint() }
        nameField.stringValue = currentURL.map(AddRepoSupport.folderName(forCloneURL:)) ?? ""
        nameEdited = false
        updateHint()
    }

    private func updateHint() {
        let n = nameField.stringValue
        pathHint.stringValue = n.isEmpty ? "" : String(localized: "Will be cloned to \(parentURL.appendingPathComponent(n).path)", comment: "Path hint; folder path")
        hintRow?.isHidden = n.isEmpty
    }

    private func updatePrimary() { primaryButton.isEnabled = !cloning && currentURL != nil && !nameField.stringValue.isEmpty }

    // MARK: Clone

    private func setInputsEnabled(_ on: Bool) {
        let controls: [NSControl] = [source, searchField, urlField, nameField, parentField, chooseButton, table]
        controls.forEach { $0.isEnabled = on }
    }

    override func primaryAction() {
        guard !cloning, let url = currentURL else { return }
        let name = nameField.stringValue.trimmingCharacters(in: .whitespaces)
        guard AddRepoSupport.validName(name) else { return showError(String(localized: "Enter a valid folder name.", comment: "Validation error message")) }
        guard FileManager.default.fileExists(atPath: parentURL.path) else { return showError(String(localized: "The local path does not exist.", comment: "Validation error message")) }
        let dest = parentURL.appendingPathComponent(name)
        guard !FileManager.default.fileExists(atPath: dest.path) else { return showError(String(localized: "A folder named “\(name)” already exists there.", comment: "Validation error; folder name")) }
        showError(nil)
        let isPrivate = source.selectedSegment == 0 ? selectedRepo?.isPrivate : nil
        cloning = true
        setInputsEnabled(false)
        progressStack.isHidden = false
        progress.doubleValue = 0
        progressLabel.stringValue = String(localized: "Starting…", comment: "Label text")
        setBusy(true)
        task = Task {
            do {
                _ = try await GitClient.global(AddRepoSupport.cloneArguments(url: url, dest: dest.path)) { line in
                    guard let p = AddRepoSupport.parseProgress(line) else { return }
                    Task { @MainActor in
                        if let f = p.fraction { self.progress.doubleValue = f }
                        self.progressLabel.stringValue = p.summary(withTransfer: true)
                    }
                }
                try Task.checkCancellation()
                progressLabel.stringValue = String(localized: "Adding repository…", comment: "Label text")
                var repo = try await RepoStore.shared.add(path: dest.path)
                if Task.isCancelled { RepoStore.shared.remove(repo); throw CancellationError() }
                task = nil   // committed to the result; Cancel now only closes the sheet
                if let isPrivate { repo.isPrivate = isPrivate; RepoStore.shared.update(repo) }
                finish(repo)
            } catch {
                // Remove only what git created: a clone folder (has .git) or an empty folder, never a pre-existing one with files.
                let fm = FileManager.default
                let existed = ((error as? GitError)?.message ?? error.localizedDescription).contains("already exists")   // lost a race: not ours to delete
                if !existed, fm.fileExists(atPath: dest.appendingPathComponent(".git").path) || ((try? fm.contentsOfDirectory(atPath: dest.path))?.isEmpty ?? false) {
                    try? fm.removeItem(at: dest)
                }
                if error is CancellationError { return }
                cloning = false
                setInputsEnabled(true)
                progressStack.isHidden = true
                setBusy(false)
                showError(error.fullText)
            }
        }
    }
}
