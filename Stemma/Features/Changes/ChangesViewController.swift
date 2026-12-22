import AppKit

/// GitHub Desktop-style Changes tab: file list with commit checkboxes + commit box on the left, diff on the right.
final class ChangesViewController: RepoViewController, NSTableViewDataSource, NSTableViewDelegate, NSMenuDelegate,
                                   NSTextFieldDelegate, NSTextViewDelegate {
    /// Last commit made from this tab, for Undo.
    struct Committed {
        var repo: Repo
        var commit: Commit
        var preSHA: String?        // HEAD before committing (for amend: the pre-amend commit); nil = root commit
        var message: String
    }

    private static let edge: CGFloat = 20

    // State
    var files: [FileChange] = []
    var checked = Set<String>()
    private var known = Set<String>()          // non-conflicted paths seen so far; unseen paths default to checked
    private var branch: String?
    var headSHA: String?
    var opState: GitClient.OperationState = .none
    var stash: Stash?                  // stash of the current branch (GitHub Desktop convention)
    var stashSelected = false
    var committed: Committed?
    var amendDraft: (String, String)?
    var amendLoading = false
    private var loadedRepoPath: String?
    var committing = false
    private var generation = 0
    private var diffGeneration = 0
    private var shownDiff: (key: String, text: Data)?
    var suppressSelection = false
    var menuFiles: [FileChange] = []
    /// Per file: keys of the lines the user un-ticked (in memory only). Empty/absent = every line selected.
    var partial: [String: Set<FilePatch.Key>] = [:]
    var shownPatch: (path: String, patch: FilePatch, data: Data)?
    /// Files whose un-ticked lines can no longer be found in the diff (edited since); committing is blocked until the selection is reviewed.
    var staleFiles = Set<String>()

    var conflicts: [FileChange] { files.filter(\.isConflicted) }
    private var selectable: [FileChange] { files.filter { !$0.isConflicted } }

    // Views
    private let split = NSSplitViewController()
    private let leftView = NSView()
    private let detailView = NSView()
    private let banner = ChangesTintBar(tint: .systemOrange)
    private let bannerIcon = NSImageView()
    private let bannerLabel = NSTextField(wrappingLabelWithString: "")
    private let bannerResolve = NSButton(title: String(localized: "Resolve…", comment: "Button title"), target: nil, action: nil)
    private let bannerAbort = NSButton(title: String(localized: "Abort", comment: "Button title"), target: nil, action: nil)
    private let selectAll = NSButton(checkboxWithTitle: "", target: nil, action: nil)
    let table = NSTableView()
    private let scroll = NSScrollView()
    let stashRow = ChangesStashRow()
    private let stashRowBox = NSStackView()
    let summary = NSTextField()
    let descText = ChangesPlaceholderTextView()
    let amend = NSButton(checkboxWithTitle: String(localized: "Amend last commit", comment: "Checkbox title"), target: nil, action: nil)
    let commitButton = NSButton(title: String(localized: "Commit", comment: "Button title"), target: nil, action: nil)
    private let commitHint = NSTextField(wrappingLabelWithString: "")
    private let undoBar = ChangesTintBar(tint: .systemGreen)
    private let undoLabel = NSTextField(labelWithString: "")
    private let undoButton = NSButton(title: String(localized: "Undo", comment: "Button title"), target: nil, action: nil)
    let diffView = DiffView()
    private let stashBar = NSStackView()
    private let emptyState = EmptyStateView(symbol: "checkmark.circle", title: String(localized: "No local changes", comment: "Empty state or section text"),
                                            subtitle: String(localized: "Edit files in your editor and they will show up here, ready to commit.", comment: "Empty state or section text"))
    private let suggestions = ChangesSuggestionsView()
    private let noRepo = NSView()
    private var diffTopToSafe: NSLayoutConstraint!
    private var diffTopToBar: NSLayoutConstraint!

    // MARK: - Setup

    override func loadView() {
        view = NSView()
        buildLeft()
        buildDetail()
        let l = NSSplitViewItem(contentListWithViewController: viewController(leftView))
        l.minimumThickness = 270; l.maximumThickness = 480
        l.canCollapse = false
        l.holdingPriority = .init(260)
        let r = NSSplitViewItem(viewController: viewController(detailView))
        r.minimumThickness = 300
        split.addSplitViewItem(l)
        split.addSplitViewItem(r)
        addChild(split)
        split.view.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(split.view)

        noRepo.wantsLayer = true
        noRepo.translatesAutoresizingMaskIntoConstraints = false
        EmptyStateView(symbol: "folder", title: String(localized: "No repository selected", comment: "Empty state or section text"), subtitle: String(localized: "Pick a repository in the sidebar to see its changes.", comment: "Empty state or section text")).center(in: noRepo)
        view.addSubview(noRepo)
        NSLayoutConstraint.activate([
            split.view.topAnchor.constraint(equalTo: view.topAnchor), split.view.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            split.view.leadingAnchor.constraint(equalTo: view.leadingAnchor), split.view.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            noRepo.topAnchor.constraint(equalTo: view.topAnchor), noRepo.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            noRepo.leadingAnchor.constraint(equalTo: view.leadingAnchor), noRepo.trailingAnchor.constraint(equalTo: view.trailingAnchor),
        ])
    }

    private func viewController(_ v: NSView) -> NSViewController {
        let vc = NSViewController()
        vc.view = v
        return vc
    }

    override func viewDidLayout() {
        super.viewDidLayout()
        noRepo.layer?.backgroundColor = NSColor.windowBackgroundColor.cgColor
    }

    private func buildLeft() {
        let e = Self.edge
        // Conflict / operation banner (compact: icon + text, buttons below)
        bannerResolve.target = self; bannerResolve.action = #selector(resolveConflicts)
        bannerAbort.target = self; bannerAbort.action = #selector(abortOperation)
        for b in [bannerResolve, bannerAbort] { b.controlSize = .small }
        bannerIcon.setContentHuggingPriority(.required, for: .horizontal)
        bannerIcon.setContentCompressionResistancePriority(.required, for: .horizontal)
        let text = NSStackView(views: [bannerIcon, bannerLabel])
        text.alignment = .firstBaseline
        text.spacing = 6
        let buttons = NSStackView(views: [bannerResolve, bannerAbort])
        let bannerBox = NSStackView(views: [text, buttons])
        bannerBox.orientation = .vertical
        bannerBox.alignment = .leading
        bannerBox.spacing = 4
        bannerBox.translatesAutoresizingMaskIntoConstraints = false
        banner.addSubview(bannerBox)
        banner.edgeInsets = NSEdgeInsets(top: 0, left: 0, bottom: 0, right: 0)
        NSLayoutConstraint.activate([
            bannerBox.topAnchor.constraint(equalTo: banner.topAnchor, constant: 8),
            bannerBox.bottomAnchor.constraint(equalTo: banner.bottomAnchor, constant: -8),
            bannerBox.leadingAnchor.constraint(equalTo: banner.leadingAnchor, constant: 8),
            bannerBox.trailingAnchor.constraint(equalTo: banner.trailingAnchor, constant: -8),
        ])
        let bannerWrap = NSStackView(views: [banner])
        bannerWrap.edgeInsets = NSEdgeInsets(top: 8, left: e, bottom: 0, right: e)
        bannerWrap.isHidden = true
        self.bannerWrap = bannerWrap

        // Select-all header
        selectAll.allowsMixedState = true
        selectAll.target = self; selectAll.action = #selector(toggleAll)
        let header = NSStackView(views: [selectAll])
        header.edgeInsets = NSEdgeInsets(top: 8, left: e, bottom: 4, right: e)

        // File table
        let col = NSTableColumn(identifier: .init("file"))
        col.resizingMask = .autoresizingMask
        table.addTableColumn(col)
        table.headerView = nil
        table.style = .inset
        table.rowHeight = 28
        table.usesAlternatingRowBackgroundColors = true   // white / grey stripes, like the History list
        table.allowsMultipleSelection = true
        table.dataSource = self; table.delegate = self
        let menu = NSMenu(); menu.delegate = self
        table.menu = menu
        let headerMenu = NSMenu(); headerMenu.delegate = self   // right-click on "N changed files": Discard All only
        header.menu = headerMenu; selectAll.menu = headerMenu
        scroll.documentView = table
        scroll.hasVerticalScroller = true
        scroll.drawsBackground = false
        scroll.setContentHuggingPriority(.init(1), for: .vertical)
        scroll.setContentCompressionResistancePriority(.init(1), for: .vertical)
        let minList = scroll.heightAnchor.constraint(greaterThanOrEqualToConstant: 80)
        minList.priority = .init(250)   // not required: a crowded 500pt window squeezes the list first
        minList.isActive = true

        // Stashed Changes row (aligned with the checkboxes: 12 outer + 8 inner = 20)
        stashRow.onClick = { [weak self] in self?.selectStash() }
        stashRowBox.addArrangedSubview(stashRow)
        stashRowBox.edgeInsets = NSEdgeInsets(top: 4, left: e - 8, bottom: 4, right: e - 8)
        stashRowBox.isHidden = true

        // Commit box
        summary.placeholderString = String(localized: "Summary (required)", comment: "Text field placeholder")
        summary.bezelStyle = .roundedBezel
        summary.delegate = self
        summary.setAccessibilityIdentifier("changes.summary")
        commitButton.setAccessibilityIdentifier("changes.commit")
        undoButton.setAccessibilityIdentifier("changes.undo")
        selectAll.setAccessibilityIdentifier("changes.selectAll")
        descText.placeholder = String(localized: "Description", comment: "Text field placeholder")
        descText.delegate = self
        descText.font = .systemFont(ofSize: 13)
        descText.textColor = .labelColor
        descText.drawsBackground = false
        descText.isRichText = false
        descText.allowsUndo = true
        descText.isAutomaticQuoteSubstitutionEnabled = false
        descText.isAutomaticDashSubstitutionEnabled = false
        descText.textContainerInset = NSSize(width: 2, height: 4)
        descText.autoresizingMask = [.width]
        descText.isVerticallyResizable = true
        let descScroll = NSScrollView()
        descScroll.documentView = descText
        descScroll.hasVerticalScroller = true
        descScroll.drawsBackground = false
        descScroll.borderType = .noBorder
        let descBox = ChangesFieldBox(content: descScroll)
        let descHeight = descBox.heightAnchor.constraint(equalToConstant: 72)
        descHeight.priority = .init(740)
        descHeight.isActive = true
        descBox.heightAnchor.constraint(greaterThanOrEqualToConstant: 40).isActive = true
        amend.target = self; amend.action = #selector(amendToggled)
        commitButton.bezelStyle = .glass
        commitButton.bezelColor = .controlAccentColor
        commitButton.keyEquivalent = "\r"
        commitButton.keyEquivalentModifierMask = .command
        commitButton.controlSize = .large
        // A long branch name truncates inside the button instead of widening the whole left pane.
        commitButton.lineBreakMode = .byTruncatingMiddle
        commitButton.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        commitButton.target = self; commitButton.action = #selector(commit)
        commitButton.isEnabled = false
        commitHint.font = .systemFont(ofSize: 11)
        commitHint.textColor = .secondaryLabelColor
        commitHint.isHidden = true
        undoBar.tint = .systemGreen
        let check = NSImageView(image: NSImage(systemSymbolName: "checkmark.circle.fill", accessibilityDescription: nil)!)
        check.contentTintColor = .systemGreen
        check.setContentHuggingPriority(.required, for: .horizontal)
        undoLabel.lineBreakMode = .byTruncatingTail
        undoLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        undoButton.controlSize = .small
        undoButton.target = self; undoButton.action = #selector(undo)
        [check, undoLabel, undoButton].forEach { undoBar.addArrangedSubview($0) }
        undoBar.isHidden = true

        let box = NSStackView(views: [summary, descBox, amend, commitButton, commitHint, undoBar])
        box.orientation = .vertical
        box.alignment = .leading
        box.spacing = 8
        box.edgeInsets = NSEdgeInsets(top: 8, left: e, bottom: e, right: e)
        for v in [summary, descBox, commitButton, commitHint, undoBar] {
            v.widthAnchor.constraint(equalTo: box.widthAnchor, constant: -2 * e).isActive = true
        }

        let stack = NSStackView(views: [bannerWrap, header, scroll, stashRowBox, box])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 0
        stack.translatesAutoresizingMaskIntoConstraints = false
        for v in stack.arrangedSubviews { v.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true }
        leftView.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: leftView.safeAreaLayoutGuide.topAnchor),
            stack.bottomAnchor.constraint(equalTo: leftView.bottomAnchor),
            stack.leadingAnchor.constraint(equalTo: leftView.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: leftView.trailingAnchor),
        ])
    }
    private var bannerWrap: NSStackView!

    private func buildDetail() {
        let e = Self.edge
        diffView.translatesAutoresizingMaskIntoConstraints = false
        detailView.addSubview(diffView)
        diffView.onSelectionChange = { [weak self] sel in self?.lineSelectionChanged(sel) }
        diffView.onDiscardSelected = { [weak self] sel in self?.discardSelectedLines(sel) }

        let icon = NSImageView(image: NSImage(systemSymbolName: "archivebox.fill", accessibilityDescription: nil)!)
        icon.contentTintColor = .systemTeal
        let title = NSTextField(labelWithString: String(localized: "Stashed Changes", comment: "Label text"))
        title.font = .systemFont(ofSize: 13, weight: .semibold)
        let spacer = NSView()
        spacer.setContentHuggingPriority(.init(1), for: .horizontal)
        let restore = NSButton(title: String(localized: "Restore", comment: "Button title"), target: self, action: #selector(restoreStash))
        let discard = NSButton(title: String(localized: "Discard", comment: "Button title"), target: self, action: #selector(discardStash))
        [icon, title, spacer, restore, discard].forEach { stashBar.addArrangedSubview($0) }
        stashBar.spacing = 6
        stashBar.setCustomSpacing(8, after: restore)
        stashBar.edgeInsets = NSEdgeInsets(top: 8, left: e, bottom: 8, right: e)
        stashBar.translatesAutoresizingMaskIntoConstraints = false
        stashBar.isHidden = true
        detailView.addSubview(stashBar)

        diffTopToSafe = diffView.topAnchor.constraint(equalTo: detailView.safeAreaLayoutGuide.topAnchor)   // never under the toolbar
        diffTopToBar = diffView.topAnchor.constraint(equalTo: stashBar.bottomAnchor)
        NSLayoutConstraint.activate([
            stashBar.topAnchor.constraint(equalTo: detailView.safeAreaLayoutGuide.topAnchor),
            stashBar.leadingAnchor.constraint(equalTo: detailView.leadingAnchor),
            stashBar.trailingAnchor.constraint(equalTo: detailView.trailingAnchor),
            diffTopToSafe,
            diffView.bottomAnchor.constraint(equalTo: detailView.bottomAnchor),
            diffView.leadingAnchor.constraint(equalTo: detailView.leadingAnchor),
            diffView.trailingAnchor.constraint(equalTo: detailView.trailingAnchor),
        ])
        emptyState.addArrangedSubview(suggestions)
        emptyState.setCustomSpacing(28, after: emptyState.arrangedSubviews[emptyState.arrangedSubviews.count - 2])
        emptyState.center(in: detailView)
        emptyState.isHidden = true
    }

    // MARK: - Reload

    /// Drops everything that belongs to the previously shown repo.
    private func resetState(for path: String?) {
        loadedRepoPath = path
        checked = []; known = []; files = []; partial = [:]; staleFiles = []; shownPatch = nil; stash = nil; stashSelected = false; committed = nil
        opState = .none; branch = nil; headSHA = nil; amendLoading = false
        summary.stringValue = ""; setDescription(""); amend.state = .off; amendDraft = nil
        shownDiff = nil
        suppressSelection = true; table.reloadData(); suppressSelection = false
        updateChrome()
        refreshDiff()
    }

    override func reload() {
        guard isViewLoaded else { return }
        guard let repo else {
            noRepo.isHidden = false
            if loadedRepoPath != nil { resetState(for: nil) }
            return
        }
        noRepo.isHidden = true
        if loadedRepoPath != repo.path { resetState(for: repo.path) }   // never show another repo's files with a live Commit button
        guard !committing, !ChangesStash.busy else { return }           // finished ops notify again
        generation += 1
        let gen = generation
        Task {
            async let st = try? repo.git.status()
            async let sts = try? repo.git.stashes()
            async let op = repo.git.operationState()
            let (status, stashes, state) = await (st, sts, op)
            guard gen == generation, repo.path == self.repo?.path else { return }   // stale
            guard let status else {
                files = []; table.reloadData(); updateChrome()
                diffView.show(message: String(localized: "Unable to read repository status.", comment: "Diff or detail placeholder message"))
                return
            }
            apply(status: status, stash: ChangesStash.find(stashes ?? [], branch: status.branch), state: state)
        }
    }

    private func apply(status: StatusSummary, stash newStash: Stash?, state: GitClient.OperationState) {
        branch = status.branch
        headSHA = status.headSHA
        opState = state
        stash = newStash
        let newFiles = status.files.sorted { $0.path.localizedStandardCompare($1.path) == .orderedAscending }
        // Conflicted files are never checked; once resolved they count as new and become checked.
        for f in newFiles {
            if f.isConflicted { known.remove(f.path); checked.remove(f.path); partial[f.path] = nil }
            else if known.insert(f.path).inserted { checked.insert(f.path) }
        }
        let paths = Set(newFiles.map(\.path))
        known.formIntersection(paths); checked.formIntersection(paths)
        partial = partial.filter { paths.contains($0.key) }
        staleFiles.formIntersection(paths)

        if newFiles != files {
            let selected = Set(table.selectedRowIndexes.compactMap { files.indices.contains($0) ? files[$0].path : nil })
            let origin = scroll.contentView.bounds.origin
            files = newFiles
            suppressSelection = true
            table.reloadData()
            table.selectRowIndexes(IndexSet(files.indices.filter { selected.contains(files[$0].path) }), byExtendingSelection: false)
            scroll.contentView.scroll(to: origin)
            scroll.reflectScrolledClipView(scroll.contentView)
            suppressSelection = false
        }
        if newFiles.isEmpty, let repo { suggestions.update(repo: repo, status: status, busy: state != .none) }
        if stash == nil { stashSelected = false }
        if table.selectedRow < 0, !stashSelected, let first = files.indices.first {
            suppressSelection = true; table.selectRowIndexes([first], byExtendingSelection: false); suppressSelection = false
        }
        if let c = committed, c.commit.sha != headSHA { committed = nil }

        updateChrome()
        refreshDiff()
    }

    func updateChrome() {
        // banner: conflicts (also after a stash pop, without an operation) / all resolved
        let conflicted = conflicts
        let cmd = opState.displayName
        if !conflicted.isEmpty || opState != .none {
            if !conflicted.isEmpty {
                bannerIcon.image = NSImage(systemSymbolName: "exclamationmark.triangle.fill", accessibilityDescription: nil)
                bannerIcon.contentTintColor = .systemOrange
                banner.tint = .systemOrange
                bannerLabel.stringValue = cmd.map { String(localized: "Resolve conflicts to continue the \($0)", comment: "Banner while a git operation has conflicts; operation name such as merge or rebase") } ?? String(localized: "Resolve conflicts to continue", comment: "Banner while a git operation has conflicts")
                bannerResolve.title = String(localized: "Resolve…", comment: "Button title")
            } else {
                bannerIcon.image = NSImage(systemSymbolName: "checkmark.circle.fill", accessibilityDescription: nil)
                bannerIcon.contentTintColor = .systemGreen
                banner.tint = .systemGreen
                bannerLabel.stringValue = opState == .rebase ? String(localized: "All conflicts resolved — continue the rebase", comment: "Banner after rebase conflicts are resolved")
                                                             : String(localized: "All conflicts resolved — commit to finish the \(cmd ?? String(localized: "operation", comment: "Generic name for a git operation"))", comment: "Banner after conflicts are resolved; operation name such as merge")
                bannerResolve.title = String(localized: "Continue…", comment: "Button title")
            }
            bannerAbort.isHidden = opState == .none
            bannerWrap.isHidden = false
        } else { bannerWrap.isHidden = true }
        // header
        let sel = selectable
        selectAll.title = files.isEmpty ? String(localized: "No changed files", comment: "Select-all checkbox title when there are no changes") : String(localized: "\(files.count) changed files", comment: "Select-all checkbox title; number of changed files")
        selectAll.isEnabled = !sel.isEmpty
        selectAll.state = checked.isEmpty ? .off : (checked.count == sel.count && !sel.contains { checkState($0) == .mixed } ? .on : .mixed)
        // stash row
        stashRowBox.isHidden = stash == nil
        stashRow.isSelected = stashSelected
        // commit box
        let name = branch ?? String(localized: "detached HEAD", comment: "Branch name placeholder when HEAD is detached")
        commitButton.title = amend.state == .on ? String(localized: "Amend \(name)", comment: "Commit button when amending; branch name") : String(localized: "Commit to \(name)", comment: "Commit button; branch name")
        var hint = ""
        if opState == .rebase { hint = String(localized: "Continue the rebase from the banner above to finish it.", comment: "Commit box hint during a rebase") }
        else if !conflicted.isEmpty { hint = String(localized: "Resolve \(conflicted.count) conflicted files before committing.", comment: "Commit box hint; number of conflicted files") }
        if hint.isEmpty, let f = files.first(where: { checked.contains($0.path) && staleFiles.contains($0.path) }) {
            hint = String(localized: "“\((f.path as NSString).lastPathComponent)” changed since you selected lines. Review its selection.", comment: "Commit box hint; file name")
        }
        commitHint.stringValue = hint
        commitHint.isHidden = hint.isEmpty
        commitButton.isEnabled = hint.isEmpty && !committing && !amendLoading
            && !summary.stringValue.trimmingCharacters(in: .whitespaces).isEmpty && (!checked.isEmpty || amend.state == .on || opState != .none)
        if let c = committed {
            undoBar.isHidden = false
            undoLabel.stringValue = String(localized: "Committed just now · \(c.commit.subject)", comment: "Undo bar text; commit subject")
            undoButton.isHidden = c.preSHA == nil   // root commit: nothing to undo to
        } else { undoBar.isHidden = true }
    }

    // MARK: - Diff

    func refreshDiff() {
        let selectedFiles = table.selectedRowIndexes.compactMap { files.indices.contains($0) ? files[$0] : nil }
        let showStash = stashSelected && stash != nil
        stashBar.isHidden = !showStash
        diffTopToSafe.isActive = !showStash
        diffTopToBar.isActive = showStash
        emptyState.isHidden = !(files.isEmpty && !showStash)
        diffView.isHidden = !emptyState.isHidden
        diffGeneration += 1
        let gen = diffGeneration
        guard let repo else { return }
        let client = repo.git

        func show(key: String, lines: FileChange? = nil, _ work: @escaping @Sendable () async throws -> Data) {
            Task {
                let data: Data
                var isMessage = false
                do { data = try await work() } catch { data = Data(error.localizedDescription.utf8); isMessage = true }
                let text = String(decoding: data, as: UTF8.self)   // display only; patches are built from `data`
                guard gen == diffGeneration else { return }
                let key = key + (isMessage ? "!" : "")
                guard shownDiff?.key != key || shownDiff?.text != data else { return }   // unchanged: keep scroll position
                shownDiff = (key, data)
                shownPatch = nil
                diffView.canDiscardLines = false
                if isMessage { diffView.show(message: text) }
                else if text.utf8.count > 1_500_000 { diffView.show(message: String(localized: "Diff too large to display (\(text.utf8.count / 1_000_000) MB).", comment: "Diff placeholder; size in megabytes")) }
                else {
                    var selection: DiffLineSelection?
                    if let f = lines, lineSelectable(f), let p = FilePatch.parse(data) { selection = adopt(p, data: data, for: f) }
                    diffView.show(diff: text, emptyMessage: String(localized: "No textual changes", comment: "Diff or detail placeholder message"), selection: selection)
                    #if DEBUG
                    if selection != nil, let s = UserDefaults.standard.string(forKey: "snapshotClicks") { diffView.debugSimulate(s) }
                    #endif
                    if let f = lines, selection != nil, !f.isUntracked, f.kind != .added, f.index != "A", shownPatch?.patch.hasNoNewline == false {   // discarding every line of a new file would delete it
                        diffView.canDiscardLines = true
                    }
                }
            }
        }
        if showStash, let stash {
            show(key: "stash\(stash.sha)") { Data(try await client.changesStashShow(stash).utf8) }
        } else if selectedFiles.count == 1, let f = selectedFiles.first, DiffView.isImage(f.path) {
            shownDiff = nil
            let hasHead = headSHA != nil
            Task {
                let isNew = f.isUntracked || f.index == "A" || !hasHead
                let before = isNew ? nil : await client.blob("HEAD", f.oldPath ?? f.path)
                let after = f.kind == .deleted ? nil : try? Data(contentsOf: client.directory.appendingPathComponent(f.path))
                guard gen == diffGeneration else { return }
                diffView.show(imageBefore: before, after: after)
            }
        } else if selectedFiles.count == 1, let f = selectedFiles.first {
            let hasHead = headSHA != nil
            show(key: "\(f.path)\(f.index)\(f.worktree)\(lineSelectable(f) ? "L" : "")", lines: f) {
                if f.isUntracked {
                    let size = (try? FileManager.default.attributesOfItem(atPath: client.directory.appendingPathComponent(f.path).path)[.size] as? Int) ?? 0
                    if size > 1_500_000 { return Data(String(localized: "New file is too large to preview (\(size / 1_000_000) MB).", comment: "Diff placeholder; size in megabytes").utf8) }
                }
                return try await client.changesFileDiffData(f, hasHead: hasHead)
            }
        } else {
            shownDiff = nil
            diffView.show(message: selectedFiles.isEmpty ? String(localized: "Select a file to see its changes", comment: "Diff placeholder with no selection") : String(localized: "\(selectedFiles.count) files selected", comment: "Diff placeholder; number of selected files"))
        }
    }

    // MARK: - Table

    func numberOfRows(in tableView: NSTableView) -> Int { files.count }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let id = NSUserInterfaceItemIdentifier("fileCell")
        let cell = (tableView.makeView(withIdentifier: id, owner: nil) as? ChangesFileCell) ?? {
            let c = ChangesFileCell(); c.identifier = id
            c.checkbox.target = self; c.checkbox.action = #selector(rowChecked(_:))
            return c
        }()
        cell.configure(files[row], state: checkState(files[row]))
        return cell
    }

    func tableViewSelectionDidChange(_ notification: Notification) {
        guard !suppressSelection else { return }
        if table.selectedRow >= 0 { stashSelected = false; stashRow.isSelected = false }
        refreshDiff()
    }

    @objc private func rowChecked(_ sender: NSButton) {
        let row = table.row(for: sender)
        guard files.indices.contains(row) else { return }
        // Toggling a row inside a multi-selection applies to the whole selection. A partially selected file turns fully on.
        let turnOn = checkState(files[row]) != .on
        let rows = table.selectedRowIndexes.contains(row) ? Array(table.selectedRowIndexes) : [row]
        for r in rows where files.indices.contains(r) && !files[r].isConflicted {
            if turnOn { checked.insert(files[r].path) } else { checked.remove(files[r].path) }
            partial[files[r].path] = nil; staleFiles.remove(files[r].path)
            (table.view(atColumn: 0, row: r, makeIfNecessary: false) as? ChangesFileCell)?.checkbox.state = turnOn ? .on : .off
        }
        syncDiffSelection()
        updateChrome()
    }

    @objc private func toggleAll() {
        let sel = selectable
        if checked.count == sel.count && !sel.contains(where: { checkState($0) == .mixed }) { checked = [] } else { checked = Set(sel.map(\.path)) }
        partial = [:]; staleFiles = []
        syncDiffSelection()
        let rows = table.selectedRowIndexes
        suppressSelection = true
        table.reloadData()
        table.selectRowIndexes(rows, byExtendingSelection: false)
        suppressSelection = false
        updateChrome()
    }
}

extension GitClient.OperationState {
    /// Operation name for use inside a sentence ("Resolve conflicts to continue the merge").
    var displayName: String? {
        switch self {
        case .none: nil
        case .merge: String(localized: "merge", comment: "Name of a git operation, used inside a sentence such as 'Abort the merge?'")
        case .rebase: String(localized: "rebase", comment: "Name of a git operation, used inside a sentence such as 'Abort the rebase?'")
        case .cherryPick: String(localized: "cherry-pick", comment: "Name of a git operation, used inside a sentence such as 'Abort the cherry-pick?'")
        case .revert: String(localized: "revert", comment: "Name of a git operation, used inside a sentence such as 'Abort the revert?'")
        }
    }
}
