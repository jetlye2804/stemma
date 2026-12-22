import AppKit

/// GitHub issues of the window's repo: filterable list | detail (body, comments, "Open on GitHub").
/// Data comes from the REST API with ETag revalidation and a disk cache (see GHDiskCache).
final class IssuesViewController: GHTabController {
    private struct Detail { var issue: GitHubIssue; var bodyHTML: String?; var comments: [GHEntry] }

    private var all: [GitHubIssue] = []
    private var shown: [GitHubIssue] = []
    private var detail: Detail?
    private var openURL: URL?

    override var filterTitles: [String] {
        [String(localized: "Open", comment: "Issue/PR state filter"), String(localized: "Closed", comment: "Issue/PR state filter"), String(localized: "All", comment: "Issue/PR state filter")]
    }
    override func emptyTitle(filter: Int) -> String {
        switch filter {
        case 0: String(localized: "No open issues", comment: "Empty state title")
        case 1: String(localized: "No closed issues", comment: "Empty state title")
        default: String(localized: "No issues", comment: "Empty state title")
        }
    }
    override var emptySymbol: String { "circle.circle" }
    override var shownCount: Int { shown.count }
    override func number(shown row: Int) -> Int { shown[row].number }
    override func rowHeight(shown row: Int) -> CGFloat { shown[row].labels.isEmpty ? 54 : 78 }
    override func clearItems() { all = []; shown = []; detail = nil }

    // MARK: List data
    private static func state(_ filter: Int) -> String { ["open", "closed", "all"][filter] }

    private static func parseList(_ body: String) -> (items: [GitHubIssue], rawCount: Int) {
        guard let rows: [GHRest.Issue] = try? GHRest.decode(body) else { return ([], 0) }
        return (rows.filter { $0.pullRequest == nil }.map(\.model), rows.count)   // the issues endpoint also lists PRs
    }

    override func cachedList(slug: String, filter: Int, limit: Int) -> (() -> Int)? {
        guard let e = GHDiskCache.load(slug, "issues-\(Self.state(filter))") else { return nil }
        let items = Array(Self.parseList(e.body).items.prefix(limit))
        return { self.all = items; return items.count }
    }

    override func fetch(slug: String, filter: Int, limit: Int, force: Bool) async throws -> (() -> Int)? {
        let state = Self.state(filter)
        let base = "repos/\(slug)/issues?state=\(state)&sort=updated&direction=desc&per_page=100"
        let first = try await GHDiskCache.revalidate(slug, key: "issues-\(state)", path: base, maxAge: 60, force: force)
        var (items, raw) = Self.parseList(first.body)
        var extra = 0
        var page = 2
        while items.count < limit, raw == page * 100 - 100, page <= 5 {   // only when the first page was full and filtered PRs left too few
            let r = try await GitHubAPI.rawGET(base + "&page=\(page)")
            let (more, n) = Self.parseList(r.body)
            items += more; raw += n; extra += 1; page += 1
            if n < 100 { break }
        }
        let result = Array(items.prefix(limit))
        if !first.changed, extra == 0, all.count == result.count { return nil }
        return { self.all = result; return result.count }
    }

    override func applyFilter(_ q: String) {
        shown = q.isEmpty ? all : all.filter {
            $0.title.localizedCaseInsensitiveContains(q) || String($0.number).contains(q.trimmingCharacters(in: CharacterSet(charactersIn: "#")))
                || ($0.author?.login.localizedCaseInsensitiveContains(q) ?? false)
        }
    }

    // MARK: Rows
    override func rowView(shown row: Int) -> NSView {
        let issue = shown[row]
        let id = NSUserInterfaceItemIdentifier("issueRow")
        let cell = table.makeView(withIdentifier: id, owner: nil) as? GHRowCell ?? { let c = GHRowCell(); c.identifier = id; return c }()
        var trailing: [NSView] = []
        if let n = issue.commentCount, n > 0 {
            let icon = NSImageView(image: NSImage(systemSymbolName: "bubble.left", accessibilityDescription: String(localized: "Comments", comment: "Accessibility description")) ?? NSImage())
            icon.contentTintColor = .secondaryLabelColor
            icon.symbolConfiguration = .init(pointSize: 11, weight: .regular)
            let count = GHKit.label("\(n)", size: 11, color: .secondaryLabelColor)
            count.font = .monospacedDigitSystemFont(ofSize: 11, weight: .regular)
            count.setContentCompressionResistancePriority(.required, for: .horizontal)
            let pair = NSStackView(views: [icon, count]); pair.spacing = 6; pair.alignment = .centerY
            trailing = [pair]
        }
        let login = issue.author?.login ?? "ghost"
        let avatar = GHAvatarView(size: 20); avatar.configure(login: login, url: issue.author?.avatarURL)
        let info = GHKit.label(String(localized: "\(login) · \(GHKit.relative(issue.updatedAt))", comment: "Issue row subtitle; author and relative update time"),
                               size: 11, color: .secondaryLabelColor)
        cell.configure(symbol: issue.symbol, number: issue.number, title: issue.title, titleBadges: [], trailing: trailing,
                       lines: [issue.labels.prefix(4).map { GHKit.labelPill($0) }, [avatar, info]])
        return cell
    }

    // MARK: Detail
    private static func parse(issue: String, comments: String?) -> Detail? {
        guard let i: GHRest.Issue = try? GHRest.decode(issue) else { return nil }
        let cs: [GHRest.Comment] = comments.flatMap { try? GHRest.decode($0) } ?? []
        return Detail(issue: i.model, bodyHTML: i.bodyHtml, comments: cs.map(\.entry))
    }

    override func showSelection(number: Int, slug: String) {
        let issueKey = "issue-\(number)", commentsKey = "issue-\(number)-comments"
        let cached = GHDiskCache.load(slug, issueKey).flatMap { Self.parse(issue: $0.body, comments: GHDiskCache.load(slug, commentsKey)?.body) }
        if let cached { render(cached) }
        startDetail(showLoading: cached == nil) { [weak self] in
            do {
                async let a = GHDiskCache.revalidate(slug, key: issueKey, path: "repos/\(slug)/issues/\(number)", accept: GHRest.htmlAccept, maxAge: 0, force: false)
                async let b = GHDiskCache.revalidate(slug, key: commentsKey, path: "repos/\(slug)/issues/\(number)/comments?per_page=100", accept: GHRest.htmlAccept, maxAge: 0, force: false)
                let (ia, ib) = try await (a, b)
                guard let self, !Task.isCancelled else { return }
                self.hideNotice()
                if cached != nil, !ia.changed, !ib.changed { return }
                if let d = Self.parse(issue: ia.body, comments: ib.body) { self.render(d) }
            } catch is CancellationError {
            } catch {
                guard let self, !Task.isCancelled else { return }
                if cached == nil { self.setDetail([GHKit.wrapping(error.localizedDescription, size: 12)]) } else { self.showNotice(for: error) }
            }
        }
    }

    override func rerenderDetail() { if let detail { render(detail) } }

    private func render(_ d: Detail) {
        detail = d
        let issue = d.issue
        openURL = issue.url
        var views: [NSView] = [], fill: [NSView] = [], atMost: [NSView] = []

        let title = GHKit.wrapping(issue.title, size: 18, weight: .semibold); views.append(title); fill.append(title)
        let sym = issue.symbol
        let statePill = GHKit.pill(issue.isOpen ? String(localized: "Open", comment: "Issue state pill") : String(localized: "Closed", comment: "Issue state pill"), fill: sym.color)
        let numberLabel = GHKit.label("#\(issue.number)", size: 12, color: .secondaryLabelColor)
        numberLabel.font = .monospacedDigitSystemFont(ofSize: 12, weight: .regular)
        numberLabel.setContentCompressionResistancePriority(.required, for: .horizontal)
        let head = NSStackView(views: [GHKit.symbolView(sym, size: 16), statePill, numberLabel])
        head.spacing = 6; head.alignment = .centerY
        views.append(head)

        let login = issue.author?.login ?? "ghost"
        let avatar = GHAvatarView(size: 24); avatar.configure(login: login, url: issue.author?.avatarURL)
        let author = NSStackView(views: [avatar, GHKit.label(login)]); author.spacing = 6; author.alignment = .centerY
        var rows: [(String, NSView)] = [
            (String(localized: "Author", comment: "Detail field label"), author),
            (String(localized: "Created", comment: "Detail field label"), GHKit.label(GHKit.absolute(issue.createdAt))),
            (String(localized: "Updated", comment: "Detail field label"), GHKit.label(GHKit.relative(issue.updatedAt))),
        ]
        if !issue.assignees.isEmpty { rows.append((String(localized: "Assignees", comment: "Detail field label"), GHKit.label(issue.assignees.map(\.login).joined(separator: ", ")))) }
        if !issue.labels.isEmpty {
            let flow = GHFlowView(issue.labels.map { GHKit.labelPill($0) })
            flow.widthAnchor.constraint(greaterThanOrEqualToConstant: 120).isActive = true
            rows.append((String(localized: "Labels", comment: "Detail field label"), flow))
        }
        let grid = GHKit.grid(rows); views.append(grid); atMost.append(grid)

        let open = NSButton(title: String(localized: "Open on GitHub", comment: "Button"), target: self, action: #selector(openOnGitHub))
        open.bezelStyle = .glass
        let gap = NSView(); gap.setContentHuggingPriority(.init(1), for: .horizontal)
        let actions = NSStackView(views: [open, gap, makeMarkdownSwitch()]); actions.spacing = 8; actions.alignment = .centerY
        views.append(actions); fill.append(actions)

        let body = (issue.body ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let descEntry = GHEntry(login: login, avatarURL: issue.author?.avatarURL, date: issue.createdAt, badge: nil, raw: body, html: d.bodyHTML)
        let md = markdownViews([
            GHSection(title: String(localized: "Description", comment: "Section header"), entries: body.isEmpty ? [] : [descEntry], plain: true,
                      emptyNote: String(localized: "No description provided.", comment: "Placeholder")),
            GHSection(title: String(localized: "Comments (\(d.comments.count))", comment: "Section header with comment count"), entries: d.comments,
                      emptyNote: String(localized: "No comments yet.", comment: "Placeholder")),
        ])
        setDetail(views + md.views, fill: fill + md.fill, atMost: atMost)
    }

    @objc private func openOnGitHub() { if let openURL { NSWorkspace.shared.open(openURL) } }
}
