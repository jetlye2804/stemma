import AppKit

/// GitHub Desktop style "what next?" cards under the "No local changes" empty state:
/// publish / push / create or view the pull request for the current branch, then open in editor, Finder, GitHub.
final class ChangesSuggestionsView: NSStackView {
    private struct OpenPR: Decodable { let number: Int; let url: String }
    /// slug → default branch, "slug branch" → open PR (nil = none); short-lived so focus/FS reloads don't spam gh.
    private static var defaultBranch: [String: String] = [:]
    private static var prCache: [String: (date: Date, pr: OpenPR?)] = [:]
    private var generation = 0
    private var lastKey = "", lastBuilt = Date.distantPast

    convenience init() {
        self.init(views: [])
        orientation = .vertical
        alignment = .leading
        spacing = 8
    }

    /// Rebuilds the cards for `repo` at `status`; the PR card appears once GitHub answers.
    func update(repo: Repo, status: StatusSummary, busy: Bool) {
        let key = "\(repo.path)|\(status.branch ?? "")|\(status.upstream ?? "")|\(status.ahead)|\(busy)"
        guard key != lastKey || Date().timeIntervalSince(lastBuilt) > 60 else { return }   // focus/FS reloads: nothing changed
        lastKey = key; lastBuilt = Date()
        generation += 1
        let gen = generation
        var cards: [NSView] = []
        let branch = status.branch
        if let branch, !busy {
            if status.upstream == nil {
                cards.append(card(symbol: "icloud.and.arrow.up", tint: .systemGreen,
                                  title: String(localized: "Publish your branch", comment: "Changes suggestion title"),
                                  detail: String(localized: "“\(branch)” is only on this Mac. Publish it to share it and open a pull request.", comment: "Changes suggestion detail; branch name"),
                                  buttons: [(String(localized: "Publish Branch", comment: "Changes suggestion button"), true, { [weak self] in self?.publish(repo) })]))
            } else if status.ahead > 0 {
                cards.append(card(symbol: "arrow.up", tint: .systemOrange,
                                  title: String(localized: "Push \(status.ahead) commits to origin", comment: "Changes suggestion title; commit count"),
                                  detail: String(localized: "Your branch has commits that aren't on the remote yet.", comment: "Changes suggestion detail"),
                                  buttons: [(String(localized: "Push", comment: "Changes suggestion button"), true, { NSApp.sendAction(#selector(MainWindowController.push(_:)), to: nil, from: nil) })]))
            }
        }
        if let editor = InstalledApps.editor(for: repo) {
            cards.append(card(icon: NSWorkspace.shared.icon(forFile: editor.url.path), title: String(localized: "Open the repository in your editor", comment: "Changes suggestion title"),
                              detail: nil, buttons: [(String(localized: "Open in \(editor.name)", comment: "Changes suggestion button; editor app name"), false, {
                                  NSApp.sendAction(#selector(MainWindowController.openInEditor(_:)), to: nil, from: nil) })]))
        }
        let finder = if #available(macOS 26.0, *) { "finder" } else { "folder" }   // the "finder" symbol is new in macOS 26
        cards.append(card(symbol: finder, tint: .systemBlue, title: String(localized: "View the files in Finder", comment: "Changes suggestion title"),
                          detail: nil, buttons: [(String(localized: "Show in Finder", comment: "Changes suggestion button"), false, {
                              NSApp.sendAction(#selector(MainWindowController.showInFinder(_:)), to: nil, from: nil) })]))
        if repo.githubSlug != nil {
            cards.append(card(symbol: "safari", tint: .systemBlue, title: String(localized: "Open the repository page on GitHub", comment: "Changes suggestion title"),
                              detail: nil, buttons: [(String(localized: "View on GitHub", comment: "Changes suggestion button"), false, {
                                  NSApp.sendAction(#selector(MainWindowController.viewOnGitHub(_:)), to: nil, from: nil) })]))
        }
        setViews(cards, in: .top)

        // Pull request card: pushed branch that isn't the default branch.
        guard let branch, !busy, let slug = repo.githubSlug, status.upstream != nil, status.ahead == 0 else { return }
        Task {
            guard GH.isInstalled, await GH.isLoggedIn() else { return }
            let base = await Self.defaultBranch(slug)
            guard gen == generation, branch != base else { return }
            let pr = await Self.openPR(slug: slug, branch: branch)
            guard gen == generation else { return }
            let c: NSView
            if let pr, let url = URL(string: pr.url) {
                c = card(symbol: "arrow.triangle.pull", tint: .systemGreen,
                         title: String(localized: "Pull request #\(pr.number) is open", comment: "Changes suggestion title; PR number"),
                         detail: String(localized: "Review its checks and comments on GitHub.", comment: "Changes suggestion detail"),
                         buttons: [(String(localized: "View Pull Request", comment: "Changes suggestion button"), true, { NSWorkspace.shared.open(url) })])
            } else {
                c = card(symbol: "arrow.triangle.pull", tint: .systemGreen,
                         title: String(localized: "Create a pull request from “\(branch)”", comment: "Changes suggestion title; branch name"),
                         detail: String(localized: "Preview the commits and files first, or go straight to creating it.", comment: "Changes suggestion detail"),
                         buttons: [(String(localized: "Preview", comment: "Changes suggestion button"), false, {
                                       NSApp.sendAction(#selector(MainWindowController.previewPullRequest(_:)), to: nil, from: nil) }),
                                   (String(localized: "Create Pull Request", comment: "Changes suggestion button"), true, {
                                       NSApp.sendAction(#selector(MainWindowController.createPullRequest(_:)), to: nil, from: nil) })])
            }
            insertView(c, at: 0, in: .top)
        }
    }

    private func publish(_ repo: Repo) {
        let window = self.window
        Task { if await PRFlow.publish(repo, on: window) { repo.notifyChanged() } }
    }

    private static func defaultBranch(_ slug: String) async -> String? {
        if let b = defaultBranch[slug] { return b }
        let b = (try? await GitHubAPI.repoInfo(slug))?.defaultBranch
        if let b { defaultBranch[slug] = b }
        return b
    }

    private static func openPR(slug: String, branch: String) async -> OpenPR? {
        let key = slug + " " + branch
        if let c = prCache[key], Date().timeIntervalSince(c.date) < 60 { return c.pr }
        let out = try? await GH.run(["pr", "list", "-R", slug, "--head", branch, "--state", "open", "--limit", "1", "--json", "number,url"])
        let pr = out.flatMap { try? JSONDecoder().decode([OpenPR].self, from: Data($0.utf8)).first }
        prCache[key] = (Date(), pr)
        return pr
    }

    // MARK: Card

    private typealias Action = (title: String, primary: Bool, run: () -> Void)

    private func card(symbol: String, tint: NSColor, title: String, detail: String?, buttons: [Action]) -> NSView {
        let icon = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 18, weight: .regular).applying(.init(paletteColors: [tint])))
        return card(icon: icon, title: title, detail: detail, buttons: buttons)
    }

    /// Rounded box: icon · title (+ detail) · buttons on the right; 460pt wide, 12pt padding.
    private func card(icon: NSImage?, title: String, detail: String?, buttons: [Action]) -> NSView {
        let box = NSBox()
        box.boxType = .custom
        box.cornerRadius = 10
        box.borderColor = .separatorColor
        box.fillColor = .controlBackgroundColor
        box.contentViewMargins = NSSize(width: 12, height: 10)

        let image = NSImageView(image: icon ?? NSImage())
        image.imageScaling = .scaleProportionallyDown
        let titleLabel = NSTextField(wrappingLabelWithString: title)
        titleLabel.font = .systemFont(ofSize: 13, weight: .semibold)
        let text = NSStackView(views: [titleLabel])
        text.orientation = .vertical
        text.alignment = .leading
        text.spacing = 2
        if let detail {
            let d = NSTextField(wrappingLabelWithString: detail)
            d.textColor = .secondaryLabelColor
            d.font = .systemFont(ofSize: 12)
            text.addArrangedSubview(d)
        }
        text.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        text.setHuggingPriority(.init(1), for: .horizontal)   // the text takes all spare width, so the buttons sit flush right
        let buttonViews = buttons.map { action -> NSButton in
            let b = ClosureButton(title: action.title, run: action.run)
            b.useGlassBezel()
            b.controlSize = .regular
            if action.primary { b.bezelColor = .controlAccentColor; b.keyEquivalent = "" }
            b.setContentCompressionResistancePriority(.required, for: .horizontal)
            b.setContentHuggingPriority(.required, for: .horizontal)
            return b
        }
        let row = NSStackView(views: [image, text] + buttonViews)
        row.alignment = .centerY
        row.distribution = .fill   // not gravity areas: those may leave the spare width after the last button
        row.spacing = 10
        row.setCustomSpacing(12, after: text)
        row.translatesAutoresizingMaskIntoConstraints = false
        box.contentView?.addSubview(row)
        if let content = box.contentView {
            NSLayoutConstraint.activate([
                row.leadingAnchor.constraint(equalTo: content.leadingAnchor), row.trailingAnchor.constraint(equalTo: content.trailingAnchor),
                row.topAnchor.constraint(equalTo: content.topAnchor), row.bottomAnchor.constraint(equalTo: content.bottomAnchor),
                image.widthAnchor.constraint(equalToConstant: 24), image.heightAnchor.constraint(equalToConstant: 24),
            ])
        }
        box.translatesAutoresizingMaskIntoConstraints = false
        box.widthAnchor.constraint(equalToConstant: 460).isActive = true
        return box
    }
}

/// NSButton running a closure (cards are rebuilt often; no target objects to keep alive).
final class ClosureButton: NSButton {
    private var run: () -> Void = {}
    convenience init(title: String, run: @escaping () -> Void) {
        self.init(title: title, target: nil, action: nil)
        self.run = run
        target = self
        action = #selector(fire)
    }
    @objc private func fire() { run() }
}
