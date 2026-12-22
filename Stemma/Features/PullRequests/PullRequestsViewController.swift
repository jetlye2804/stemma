import AppKit

/// GitHub pull requests of the window's repo: filterable list | detail (overview + diff), "Open on GitHub", "Check Out Branch".
final class PullRequestsViewController: GHTabController {
    private var all: [GitHubPullRequest] = []
    private var shown: [GitHubPullRequest] = []
    private var details: [Int: GitHubPullRequest] = [:]
    private var current: GitHubPullRequest?
    private var currentSlug = ""
    private var diffLoaded: Int?
    private var diffTask: Task<Void, Never>?
    private var detail: Detail?

    override var filterTitles: [String] {
        [String(localized: "Open", comment: "Issue/PR state filter"), String(localized: "Closed", comment: "Issue/PR state filter"),
         String(localized: "Merged", comment: "Issue/PR state filter"), String(localized: "All", comment: "Issue/PR state filter")]
    }
    override func extraStripViews() -> [NSView] {
        let b = NSButton(title: String(localized: "New Pull Request", comment: "Pull Requests tab button; opens the pull request preview"),
                         target: nil, action: #selector(MainWindowController.previewPullRequest(_:)))   // nil target: this window's controller
        b.bezelStyle = .glass
        b.toolTip = String(localized: "Compare your branch and create a pull request", comment: "Tooltip")
        return [b]
    }

    override func emptyTitle(filter: Int) -> String {
        switch filter {
        case 0: String(localized: "No open pull requests", comment: "Empty state title")
        case 1: String(localized: "No closed pull requests", comment: "Empty state title")
        case 2: String(localized: "No merged pull requests", comment: "Empty state title")
        default: String(localized: "No pull requests", comment: "Empty state title")
        }
    }
    override var emptySymbol: String { "arrow.triangle.pull" }
    override var usesModeControl: Bool { true }
    override var shownCount: Int { shown.count }
    override func number(shown row: Int) -> Int { shown[row].number }
    override func rowHeight(shown row: Int) -> CGFloat { 74 }
    override func clearItems() { all = []; shown = []; details = [:]; current = nil; detail = nil; diffLoaded = nil; diffTask?.cancel() }

    // `gh pr list` (GraphQL, for review decisions) has no ETag: time-based stale-while-revalidate on the disk cache.
    private static func listKey(_ filter: Int, _ limit: Int) -> (key: String, state: GitHubAPI.PRState) {
        let state: GitHubAPI.PRState = [.open, .closed, .merged, .all][filter]
        return ("prlist-\(state.rawValue)-\(limit)", state)
    }

    override func cachedList(slug: String, filter: Int, limit: Int) -> (() -> Int)? {
        guard let e = GHDiskCache.load(slug, Self.listKey(filter, limit).key),
              let prs: [GitHubPullRequest] = try? GitHubAPI.decode(e.body) else { return nil }
        return { self.all = prs; return prs.count }
    }

    override func fetch(slug: String, filter: Int, limit: Int, force: Bool) async throws -> (() -> Int)? {
        let (key, state) = Self.listKey(filter, limit)
        let args = ["pr", "list", "-R", slug, "--state", state.rawValue, "--limit", "\(limit)", "--json", GitHubAPI.prListFields]
        let r = try await GHDiskCache.revalidate(slug, key: key, maxAge: 60, force: force) { try await GH.run(args) }
        guard r.changed || all.isEmpty else { return nil }
        let prs: [GitHubPullRequest] = try GitHubAPI.decode(r.body)
        return { self.all = prs; return prs.count }
    }

    override func applyFilter(_ q: String) {
        shown = q.isEmpty ? all : all.filter {
            $0.title.localizedCaseInsensitiveContains(q) || String($0.number).contains(q.trimmingCharacters(in: CharacterSet(charactersIn: "#")))
                || ($0.author?.login.localizedCaseInsensitiveContains(q) ?? false) || $0.headRefName.localizedCaseInsensitiveContains(q)
        }
    }

    // MARK: Review decision / checks vocab
    private func decisionPill(_ d: String?) -> GHBox? {
        switch d {
        case "APPROVED": GHKit.pill(String(localized: "Approved", comment: "PR review decision"), fill: .systemGreen)
        case "CHANGES_REQUESTED": GHKit.pill(String(localized: "Changes requested", comment: "PR review decision"), fill: .systemRed)
        case "REVIEW_REQUIRED": GHKit.pill(String(localized: "Review required", comment: "PR review decision"), fill: .systemOrange)
        default: nil
        }
    }

    private func stateText(_ pr: GitHubPullRequest) -> String {
        switch pr.state {
        case "MERGED": String(localized: "Merged", comment: "PR state pill")
        case "CLOSED": String(localized: "Closed", comment: "PR state pill")
        default: pr.isDraft ? String(localized: "Draft", comment: "PR state pill") : String(localized: "Open", comment: "PR state pill")
        }
    }

    private func branches(_ pr: GitHubPullRequest) -> NSTextField {
        let l = GHKit.label("\(pr.headRefName) → \(pr.baseRefName)", size: 11, color: .secondaryLabelColor, mono: true)
        l.lineBreakMode = .byTruncatingMiddle
        return l
    }

    // MARK: Rows
    override func rowView(shown row: Int) -> NSView {
        let pr = shown[row]
        let id = NSUserInterfaceItemIdentifier("prRow")
        let cell = table.makeView(withIdentifier: id, owner: nil) as? GHRowCell ?? { let c = GHRowCell(); c.identifier = id; return c }()
        let full = details[pr.number] ?? pr
        var trailing: [NSView] = []
        if let o = full.checks?.overall { trailing.append(GHKit.symbolView(o.symbol, size: 13)) }
        if let n = full.commentCount {
            let icon = NSImageView(image: NSImage(systemSymbolName: "bubble.left", accessibilityDescription: String(localized: "Comments", comment: "Accessibility description")) ?? NSImage())
            icon.contentTintColor = .secondaryLabelColor
            icon.symbolConfiguration = .init(pointSize: 11, weight: .regular)
            let count = GHKit.label("\(n)", size: 11, color: .secondaryLabelColor)
            count.font = .monospacedDigitSystemFont(ofSize: 11, weight: .regular)
            count.setContentCompressionResistancePriority(.required, for: .horizontal)
            let pair = NSStackView(views: [icon, count]); pair.spacing = 6; pair.alignment = .centerY
            trailing.append(pair)
        }
        let badges: [NSView] = pr.isDraft && pr.state == "OPEN" ? [GHKit.pill(String(localized: "Draft", comment: "PR draft badge"), fill: .secondaryLabelColor)] : []
        var info3: [NSView] = []
        if pr.state == "OPEN", let d = decisionPill(pr.reviewDecision) { info3.append(d) }
        let login = pr.author?.login ?? "ghost"
        let avatar = GHAvatarView(size: 20); avatar.configure(login: login, url: pr.author?.avatarURL)
        let info = GHKit.label(String(localized: "\(login) · \(GHKit.relative(pr.updatedAt))", comment: "PR row subtitle; author and relative update time"),
                               size: 11, color: .secondaryLabelColor)
        cell.configure(symbol: pr.symbol, number: pr.number, title: pr.title, titleBadges: badges, trailing: trailing, lines: [[branches(pr)], [avatar, info] + info3])
        return cell
    }

    // MARK: Detail
    private struct Detail {
        var pr: GitHubPullRequest
        var body: String
        var bodyHTML: String?
        var avatarURL: URL?
        var comments: [GHEntry]
        var reviews: [GHEntry]
    }

    private static func reviewText(_ state: String) -> String {
        switch state {
        case "APPROVED": String(localized: "Approved", comment: "PR review state")
        case "CHANGES_REQUESTED": String(localized: "Changes requested", comment: "PR review state")
        case "DISMISSED": String(localized: "Dismissed", comment: "PR review state")
        default: String(localized: "Commented", comment: "PR review state")
        }
    }

    /// gh's GraphQL data (checks, files, mergeable...) plus GitHub's REST text/HTML; REST parts fall back to gh's raw text.
    private static func build(pr json: String, issue: String?, comments: String?, reviews: String?) -> Detail? {
        guard let pr: GitHubPullRequest = try? GitHubAPI.decode(json) else { return nil }
        let ri: GHRest.Issue? = issue.flatMap { try? GHRest.decode($0) }
        let rc: [GHRest.Comment]? = comments.flatMap { try? GHRest.decode($0) }
        let rr: [GHRest.Review]? = reviews.flatMap { try? GHRest.decode($0) }
        let commentEntries = rc?.map(\.entry) ?? (pr.comments ?? []).map {
            GHEntry(login: $0.author?.login ?? "ghost", avatarURL: nil, date: $0.createdAt, badge: nil, raw: $0.body, html: nil)
        }
        func keep(_ state: String, _ body: String) -> Bool { state != "PENDING" && (state != "COMMENTED" || !body.isEmpty) }
        let reviewEntries = rr?.filter { keep($0.state, $0.body ?? "") }.map {
            GHEntry(login: $0.user?.login ?? "ghost", avatarURL: $0.user?.avatarUrl, date: $0.submittedAt, badge: reviewText($0.state), raw: $0.body ?? "", html: $0.bodyHtml)
        } ?? (pr.reviews ?? []).filter { keep($0.state, $0.body) }.map {
            GHEntry(login: $0.author?.login ?? "ghost", avatarURL: nil, date: $0.submittedAt, badge: reviewText($0.state), raw: $0.body, html: nil)
        }
        return Detail(pr: pr, body: ri?.body ?? pr.body ?? "", bodyHTML: ri?.bodyHtml, avatarURL: ri?.user?.avatarUrl, comments: commentEntries, reviews: reviewEntries)
    }

    @concurrent
    private static func attempt(_ slug: String, _ key: String, _ path: String) async -> Result<(body: String, changed: Bool), Error> {
        do { return .success(try await GHDiskCache.revalidate(slug, key: key, path: path, accept: GHRest.htmlAccept, maxAge: 0, force: false)) }
        catch { return .failure(error) }
    }

    override func showSelection(number: Int, slug: String) {
        currentSlug = slug; diffLoaded = nil; diffTask?.cancel()
        current = all.first { $0.number == number }
        let prKey = "pr-\(number)", issueKey = "issue-\(number)", commentsKey = "issue-\(number)-comments", reviewsKey = "pr-\(number)-reviews"
        func cachedBodies() -> (issue: String?, comments: String?, reviews: String?) {
            (GHDiskCache.load(slug, issueKey)?.body, GHDiskCache.load(slug, commentsKey)?.body, GHDiskCache.load(slug, reviewsKey)?.body)
        }
        let cached = GHDiskCache.load(slug, prKey).flatMap { e -> Detail? in
            let c = cachedBodies(); return Self.build(pr: e.body, issue: c.issue, comments: c.comments, reviews: c.reviews)
        }
        if let cached { current = cached.pr; render(cached) }
        let prArgs = ["pr", "view", "\(number)", "-R", slug, "--json",
                      GitHubAPI.prListFields + ",statusCheckRollup,comments,body,reviews,files,commits,additions,deletions,mergeable,mergeStateStatus"]
        startDetail(showLoading: cached == nil) { [weak self] in
            do {
                async let p = GHDiskCache.revalidate(slug, key: prKey, maxAge: 30, force: false) { try await GH.run(prArgs) }
                async let i = Self.attempt(slug, issueKey, "repos/\(slug)/issues/\(number)")
                async let c = Self.attempt(slug, commentsKey, "repos/\(slug)/issues/\(number)/comments?per_page=100")
                async let r = Self.attempt(slug, reviewsKey, "repos/\(slug)/pulls/\(number)/reviews?per_page=100")
                let pr = try await p
                let rest = await [i, c, r]
                guard let self, !Task.isCancelled else { return }
                var failure: Error?
                var changed = pr.changed
                var bodies: [String?] = []
                for (n, res) in rest.enumerated() {
                    switch res {
                    case .success(let v): bodies.append(v.body); changed = changed || v.changed
                    case .failure(let e): failure = failure ?? e; bodies.append([issueKey, commentsKey, reviewsKey].map { GHDiskCache.load(slug, $0)?.body }[n])
                    }
                }
                if let failure { self.showNotice(for: failure) } else { self.hideNotice() }
                if cached != nil, !changed { return }
                if let d = Self.build(pr: pr.body, issue: bodies[0], comments: bodies[1], reviews: bodies[2]) {
                    self.details[number] = d.pr; self.current = d.pr
                    self.reloadRow(number: number)
                    self.render(d)
                }
            } catch is CancellationError {
            } catch {
                guard let self, !Task.isCancelled else { return }
                if cached == nil { self.setDetail([GHKit.wrapping(error.localizedDescription, size: 12)]) } else { self.showNotice(for: error) }
            }
        }
    }

    override func rerenderDetail() { if let detail { render(detail) } }

    override func modeChanged(diff: Bool) {
        guard diff, let pr = current, diffLoaded != pr.number else { return }
        diffView.show(message: String(localized: "Loading diff…", comment: "Diff placeholder while loading"))
        let slug = currentSlug, n = pr.number
        diffTask?.cancel()
        diffTask = Task { [weak self] in
            do {
                let text = try await GitHubAPI.pullRequestDiff(slug, number: n)
                guard let self, !Task.isCancelled else { return }
                self.diffLoaded = n
                self.diffView.show(diff: text)
            } catch is CancellationError {
            } catch {
                guard let self, !Task.isCancelled else { return }
                // GitHub refuses diffs of PRs with more than 300 files (HTTP 406 "too_large").
                let tooLarge = error.localizedDescription.contains("too_large") || error.localizedDescription.contains("HTTP 406")
                self.diffView.show(message: tooLarge
                    ? String(localized: "This pull request changes too many files for GitHub to send as one diff (the limit is 300 files). Use “Open on GitHub” in Overview to review it there.", comment: "PR diff placeholder when the diff is too large")
                    : String(localized: "Couldn’t load the diff: \(error.localizedDescription)", comment: "PR diff placeholder; error message"))
            }
        }
    }

    private func render(_ d: Detail) {
        detail = d
        let pr = d.pr
        var views: [NSView] = [], fill: [NSView] = [], atMost: [NSView] = []
        func add(_ v: NSView, fullWidth: Bool = false) { views.append(v); if fullWidth { fill.append(v) } }

        add(GHKit.wrapping(pr.title, size: 18, weight: .semibold), fullWidth: true)
        let sym = pr.symbol
        let numberLabel = GHKit.label("#\(pr.number)", size: 12, color: .secondaryLabelColor)
        numberLabel.font = .monospacedDigitSystemFont(ofSize: 12, weight: .regular)
        numberLabel.setContentCompressionResistancePriority(.required, for: .horizontal)
        var headViews: [NSView] = [GHKit.symbolView(sym, size: 16), GHKit.pill(stateText(pr), fill: sym.color), numberLabel]
        if pr.state == "OPEN", let d = decisionPill(pr.reviewDecision) { headViews.append(d) }
        let head = NSStackView(views: headViews); head.spacing = 6; head.alignment = .centerY
        add(head)

        let login = pr.author?.login ?? "ghost"
        let avatar = GHAvatarView(size: 24); avatar.configure(login: login, url: d.avatarURL ?? pr.author?.avatarURL)
        let authorView = NSStackView(views: [avatar, GHKit.label(login)]); authorView.spacing = 6; authorView.alignment = .centerY
        let br = branches(pr); br.font = .monospacedSystemFont(ofSize: 12, weight: .regular); br.textColor = .labelColor
        var rows: [(String, NSView)] = [
            (String(localized: "Branches", comment: "Detail field label"), br),
            (String(localized: "Author", comment: "Detail field label"), authorView),
            (String(localized: "Created", comment: "Detail field label"), GHKit.label(GHKit.absolute(pr.createdAt))),
            (String(localized: "Updated", comment: "Detail field label"), GHKit.label(GHKit.relative(pr.updatedAt))),
        ]
        if let a = pr.additions, let d = pr.deletions {
            let plus = GHKit.label("+\(a)", color: .systemGreen, mono: true), minus = GHKit.label("−\(d)", color: .systemRed, mono: true)
            let s = NSStackView(views: [plus, minus]); s.spacing = 8
            rows.append((String(localized: "Changes", comment: "Detail field label"), s))
        }
        if let m = pr.mergeable, m != "UNKNOWN" {
            let conflict = m == "CONFLICTING"
            let text = conflict ? String(localized: "Has conflicts", comment: "PR mergeable state") : String(localized: "No conflicts", comment: "PR mergeable state")
            let sv = GHKit.symbolView(.init(name: conflict ? "exclamationmark.triangle.fill" : "checkmark.circle.fill", color: conflict ? .systemRed : .systemGreen), size: 12)
            let s = NSStackView(views: [sv, GHKit.label(text)]); s.spacing = 6; s.alignment = .centerY
            rows.append((String(localized: "Mergeable", comment: "Detail field label"), s))
        }
        if !pr.labels.isEmpty {
            let flow = GHFlowView(pr.labels.map { GHKit.labelPill($0) })
            flow.widthAnchor.constraint(greaterThanOrEqualToConstant: 120).isActive = true
            rows.append((String(localized: "Labels", comment: "Detail field label"), flow))
        }
        let grid = GHKit.grid(rows); views.append(grid); atMost.append(grid)

        let open = NSButton(title: String(localized: "Open on GitHub", comment: "Button"), target: self, action: #selector(openOnGitHub))
        let checkout = NSButton(title: String(localized: "Check Out Branch…", comment: "Button; checks out the PR branch locally"), target: self, action: #selector(checkOut))
        for b in [open, checkout] { b.bezelStyle = .glass }
        checkout.isEnabled = pr.state == "OPEN"
        let gap = NSView(); gap.setContentHuggingPriority(.init(1), for: .horizontal)
        let actions = NSStackView(views: [open, checkout, gap, makeMarkdownSwitch()]); actions.spacing = 8; actions.alignment = .centerY
        add(actions, fullWidth: true)

        let body = d.body.trimmingCharacters(in: .whitespacesAndNewlines)
        var sections = [GHSection(title: String(localized: "Description", comment: "Section header"), entries: body.isEmpty ? [] :
                            [GHEntry(login: login, avatarURL: d.avatarURL, date: pr.createdAt, badge: nil, raw: body, html: d.bodyHTML)], plain: true,
                        emptyNote: String(localized: "No description provided.", comment: "Placeholder"))]
        if !d.reviews.isEmpty {
            sections.append(GHSection(title: String(localized: "Reviews (\(d.reviews.count))", comment: "Section header with number of reviews"), entries: d.reviews, emptyNote: ""))
        }
        sections.append(GHSection(title: String(localized: "Comments (\(d.comments.count))", comment: "Section header with comment count"), entries: d.comments,
                                  emptyNote: String(localized: "No comments yet.", comment: "Placeholder")))
        let md = markdownViews(sections)
        views += md.views; fill += md.fill

        if let rollup = pr.statusCheckRollup, !rollup.isEmpty {
            add(GHKit.sectionHeader(String(localized: "Checks (\(rollup.count))", comment: "Section header with number of CI checks")))
            let rowsV: [NSView] = rollup.map { c in
                let o = Self.overall(of: c)
                let r = NSStackView(views: [GHKit.symbolView(o.symbol, size: 13), GHKit.label(c.title)]); r.spacing = 6; r.alignment = .centerY
                return r
            }
            add(GHKit.card(rowsV, spacing: 6), fullWidth: true)
        }

        if let files = pr.files, !files.isEmpty {
            add(GHKit.sectionHeader(String(localized: "Files changed (\(files.count))", comment: "Section header with number of changed files")))
            let fv: [NSView] = files.map { f in
                let path = GHKit.label(f.path, size: 11, mono: true); path.lineBreakMode = .byTruncatingMiddle
                let gap = NSView(); gap.setContentHuggingPriority(.init(1), for: .horizontal)
                let r = NSStackView(views: [path, gap, GHKit.label("+\(f.additions)", size: 11, color: .systemGreen, mono: true), GHKit.label("−\(f.deletions)", size: 11, color: .systemRed, mono: true)])
                r.spacing = 8; r.alignment = .centerY
                return r
            }
            let card = GHKit.card(fv, spacing: 4)
            for r in fv { r.widthAnchor.constraint(equalTo: (card.subviews[0]).widthAnchor).isActive = true }
            add(card, fullWidth: true)
        }
        setDetail(views, fill: fill, atMost: atMost)
    }

    private static func overall(of c: GitHubCheck) -> GitHubChecksSummary.Overall {
        switch (c.conclusion ?? c.state ?? c.status ?? "").uppercased() {
        case "SUCCESS", "NEUTRAL", "SKIPPED": .success
        case "FAILURE", "ERROR", "TIMED_OUT", "CANCELLED", "STARTUP_FAILURE", "ACTION_REQUIRED": .failure
        default: .pending
        }
    }

    // MARK: Actions
    @objc private func openOnGitHub() { if let u = current?.url { NSWorkspace.shared.open(u) } }

    @objc private func checkOut() {
        guard let repo, let pr = current, let window = view.window else { return }
        Task {
            guard await Alerts.confirm(String(localized: "Check out pull request #\(pr.number)?", comment: "Alert title; PR number"),
                                       String(localized: "This runs “gh pr checkout” and switches this repository to the branch “\(pr.headRefName)”. Uncommitted changes that conflict will make it fail.", comment: "Alert explanation; branch name"),
                                       action: String(localized: "Check Out", comment: "Button"), destructive: false, on: window) else { return }
            do {
                try await GH.run(["pr", "checkout", String(pr.number)], cwd: repo.url, account: repo.githubSlug.flatMap(GH.account(forSlug:)))
                repo.notifyChanged()
            } catch { present(error: error) }
        }
    }
}
