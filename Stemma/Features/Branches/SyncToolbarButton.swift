import AppKit

/// GitHub-Desktop-style sync control: "Fetch origin" / "Pull origin ↓3" / "Push origin ↑2" / "Publish branch" /
/// "Force push ↓7 ↑4" (diverged after a rebase), with a "Last fetched …" subtitle. Also owns the auto-fetch timer.
/// The toolbar draws the glass capsule; this view is borderless.
final class SyncToolbarButton: ToolbarContentView {
    enum Kind { case none, noRemote, publish, pull, push, forcePush, fetch }
    private var kind = Kind.none
    private var generation = 0
    private var timer: Timer?
    private var lastAttempt: [String: Date] = [:]
    private var lastFetched: Date?

    /// Trailing "Fetch" half, shown while the main action is publish/push/pull: fetch also fast-forwards the other local branches.
    private let fetchButton = NSButton()
    private let divider = NSBox()

    private weak var controller: MainWindowController?
    private var repo: Repo? { controller?.repo }

    convenience init(controller: MainWindowController) {
        self.init(maxWidth: 230, twoLine: true)
        // Fixed width: "Fetching… / Working…" vs "Last fetched 2 minutes ago" must not shift the toolbar items after it.
        widthAnchor.constraint(equalToConstant: 200).isActive = true
        self.controller = controller
        setAccessibilityIdentifier("toolbar.sync")
        onClick = { [weak self] in self?.clicked() }
        divider.boxType = .separator
        divider.heightAnchor.constraint(equalToConstant: 16).isActive = true
        fetchButton.isBordered = false   // the toolbar draws the glass; no nested bezel
        fetchButton.image = NSImage(systemSymbolName: "arrow.triangle.2.circlepath", accessibilityDescription: nil)
        fetchButton.symbolConfiguration = .init(pointSize: 13, weight: .regular)
        fetchButton.contentTintColor = .secondaryLabelColor
        fetchButton.target = controller
        fetchButton.action = #selector(MainWindowController.fetch(_:))
        fetchButton.setContentHuggingPriority(.required, for: .horizontal)
        fetchButton.widthAnchor.constraint(equalToConstant: 22).isActive = true
        let spacer = NSView()   // pushes the fetch half to the trailing edge
        spacer.setContentHuggingPriority(.init(1), for: .horizontal)
        row.distribution = .fill
        row.addArrangedSubview(spacer)
        row.addArrangedSubview(divider)
        row.addArrangedSubview(fetchButton)
        showFetch(false, remote: "origin")
        let nc = NotificationCenter.default
        nc.addObserver(self, selector: #selector(repoChanged(_:)), name: .repoDidChange, object: nil)
        nc.addObserver(self, selector: #selector(refresh), name: .syncStateDidChange, object: nil)
        timer = Timer.scheduledTimer(withTimeInterval: 30, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        refresh()
        tick()
    }

    @objc private func repoChanged(_ n: Notification) {
        if (n.object as? String) == repo?.path { refresh() }
    }

    private var mainController: MainWindowController? { controller }

    private func showFetch(_ show: Bool, remote: String) {
        divider.isHidden = !show
        fetchButton.isHidden = !show
        let title = String(localized: "Fetch \(remote)", comment: "User-visible text in branch, sync or conflict UI")
        fetchButton.toolTip = title
        setAccessibilityCustomActions(show ? [NSAccessibilityCustomAction(name: title) { [weak self] in self?.mainController?.fetch(nil); return true }] : nil)
    }

    /// The fetch half takes its own clicks; the rest of the control stays one button.
    override func hitTest(_ point: NSPoint) -> NSView? {
        if !fetchButton.isHidden, isEnabled, fetchButton.frame.contains(row.convert(convert(point, from: superview), from: self)) { return fetchButton }
        return super.hitTest(point)
    }

    private func clicked() {
        guard let c = mainController else { return }
        switch kind {
        case .publish, .push: c.push(nil)
        case .forcePush: c.forcePushWithLease(nil)
        case .pull: c.pull(nil)
        case .fetch: c.fetch(nil)
        case .none, .noRemote: break
        }
    }

    @objc private func refresh() {
        let coord = SyncCoordinator.shared
        if let repo, let busy = coord.busyTitle(repo) {
            isEnabled = false
            showFetch(false, remote: "origin")
            set(symbol: "arrow.triangle.2.circlepath", title: busy, subtitle: coord.detail(repo).isEmpty ? String(localized: "Working…", comment: "User-visible text in branch, sync or conflict UI") : coord.detail(repo), busy: true, tint: .secondaryLabelColor)
            return
        }
        toolTip = nil
        guard let repo else {
            kind = .none; isEnabled = false; showFetch(false, remote: "origin")
            set(symbol: "arrow.triangle.2.circlepath", title: String(localized: "Fetch origin", comment: "User-visible text in branch, sync or conflict UI"), subtitle: String(localized: "No repository", comment: "User-visible text in branch, sync or conflict UI"), tint: .secondaryLabelColor)
            return
        }
        generation += 1
        let g = generation
        Task {
            let git = repo.git
            let remotes = (try? await git.remotes()) ?? []
            let st = try? await git.status()
            let fetched = await git.fetchHeadDate()
            var check = GitClient.ForcePushCheck.notDiverged
            if let st, st.upstream != nil, st.ahead > 0, st.behind > 0 { check = await git.forcePushCheck() }
            // Upstream configured but its ref no longer exists (branch deleted on the remote, then pruned): publish again, like GitHub Desktop.
            var upstreamGone = false
            if st?.upstream != nil { upstreamGone = (try? await git.runRaw(["rev-parse", "--verify", "--quiet", "@{u}"]))?.status != 0 }
            guard g == generation, !SyncCoordinator.shared.isBusy(repo) else { return }
            lastFetched = fetched
            let remote = st?.upstream?.split(separator: "/").first.map(String.init) ?? remotes.first(where: { $0.name == "origin" })?.name ?? remotes.first?.name ?? "origin"
            let sub = Self.subtitle(fetched)
            guard !remotes.isEmpty else {
                kind = .noRemote; isEnabled = false; showFetch(false, remote: remote)
                set(symbol: "icloud.slash", title: String(localized: "No remote", comment: "User-visible text in branch, sync or conflict UI"), subtitle: String(localized: "Add a remote to sync", comment: "User-visible text in branch, sync or conflict UI"), tint: .secondaryLabelColor)
                return
            }
            isEnabled = true
            guard let st, st.branch != nil, st.headSHA != nil else {
                kind = .fetch; set(symbol: "arrow.triangle.2.circlepath", title: String(localized: "Fetch \(remote)", comment: "User-visible text in branch, sync or conflict UI"), subtitle: sub, tint: .secondaryLabelColor); showFetch(false, remote: remote); return
            }
            if st.upstream == nil || upstreamGone {
                kind = .publish; set(symbol: "icloud.and.arrow.up", title: String(localized: "Publish branch", comment: "User-visible text in branch, sync or conflict UI"), subtitle: String(localized: "Push to \(remote)", comment: "User-visible text in branch, sync or conflict UI"), tint: .systemGreen)
            } else if st.ahead > 0, st.behind > 0, case .safe = check {
                kind = .forcePush; set(symbol: "exclamationmark.arrow.triangle.2.circlepath", title: String(localized: "Force push ↓\u{2009}\(st.behind) ↑\u{2009}\(st.ahead)", comment: "Sync button title; behind count, ahead count (no remote name: both counts must fit)"), subtitle: String(localized: "Branch was rebased", comment: "User-visible text in branch, sync or conflict UI"), tint: .systemRed)
            } else if st.behind > 0 {
                kind = .pull; let newOnRemote: Bool = { if case .remoteHasNewCommits = check { return true } else { return false } }()
                set(symbol: "arrow.down.circle.fill", title: st.ahead > 0 ? String(localized: "Pull \(remote) ↓\u{2009}\(st.behind) ↑\u{2009}\(st.ahead)", comment: "Sync button title; remote name, behind count, ahead count") : String(localized: "Pull \(remote) ↓\u{2009}\(st.behind)", comment: "Sync button title; remote name, behind count"),
                    subtitle: newOnRemote ? String(localized: "Remote has new commits", comment: "User-visible text in branch, sync or conflict UI") : sub, tint: .systemBlue)
                toolTip = newOnRemote ? String(localized: "Remote has new commits — pull first", comment: "Tooltip") : nil
            } else if st.ahead > 0 {
                kind = .push; set(symbol: "arrow.up.circle.fill", title: String(localized: "Push \(remote) ↑\u{2009}\(st.ahead)", comment: "User-visible text in branch, sync or conflict UI"), subtitle: sub, tint: .systemOrange)
            } else {
                kind = .fetch; set(symbol: "arrow.triangle.2.circlepath", title: String(localized: "Fetch \(remote)", comment: "User-visible text in branch, sync or conflict UI"), subtitle: sub, tint: .secondaryLabelColor)
            }
            showFetch(kind != .fetch, remote: remote)
        }
    }

    private static func subtitle(_ d: Date?) -> String {
        guard let d else { return String(localized: "Never fetched", comment: "User-visible text in branch, sync or conflict UI") }
        if -d.timeIntervalSinceNow < 60 { return String(localized: "Last fetched just now", comment: "User-visible text in branch, sync or conflict UI") }
        let f = RelativeDateTimeFormatter()
        f.unitsStyle = .full
        return String(localized: "Last fetched \(f.localizedString(for: d, relativeTo: Date()))", comment: "Sync button subtitle; relative time such as 5 minutes ago")
    }

    // MARK: Auto-fetch

    /// Every 30s: refresh the "last fetched" text and fetch quietly when the interval has elapsed
    /// (also called when a repo is selected). The setting is re-read each tick.
    private func tick() {
        if window?.occlusionState.contains(.visible) != false { refresh() }   // hidden window tabs refresh when they come to the front
        let minutes = AppSettings.autoFetchMinutes
        guard minutes > 0, let repo, !SyncCoordinator.shared.isBusy(repo) else { return }
        Task {
            let git = repo.git
            guard !((try? await git.remotes()) ?? []).isEmpty else { return }
            let last = max(await git.fetchHeadDate() ?? .distantPast, lastAttempt[repo.path] ?? .distantPast)
            guard Date().timeIntervalSince(last) >= Double(minutes * 60) else { return }
            lastAttempt[repo.path] = Date()
            do { try await SyncCoordinator.shared.perform(String(localized: "Fetching…", comment: "User-visible text in branch, sync or conflict UI"), repo: repo) { g, p in try await g.fetchAndFastForward(onProgress: p) } }
            catch { NSLog("Stemma auto-fetch failed for %@: %@", repo.path, error.localizedDescription) }
        }
    }
}
