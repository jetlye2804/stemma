import AppKit

/// One account the GitHub CLI is signed in to (`gh auth status --json hosts`).
nonisolated struct GitHubAccount: Decodable, Sendable, Equatable {
    let login: String
    let active: Bool          // gh's default account: used by every repo without a chosen account
    let state: String         // "success", or "error" when the stored token no longer works
    var isValid: Bool { state == "success" }
}

/// The signed-in accounts, kept for synchronous use (sidebar footer, menus). Refreshed at launch, by the Account pane and when the footer menu opens.
enum GitHubAccounts {
    private(set) static var all: [GitHubAccount] = []

    /// Active account first. Empty when signed out, or with a gh too old for `--json` (then there is just the active account).
    @discardableResult
    static func refresh() async -> [GitHubAccount] {
        struct Status: Decodable { let hosts: [String: [GitHubAccount]] }
        let out = try? await GH.run(["auth", "status", "--hostname", "github.com", "--json", "hosts"])
        let status: Status? = out.flatMap { try? GitHubAPI.decode($0) }
        let loaded = (status?.hosts["github.com"] ?? []).sorted { $0.active && !$1.active }
        if loaded != all {
            all = loaded
            NotificationCenter.default.post(name: .githubAccountsDidLoad, object: nil)
        }
        return all
    }

    /// Repos set to use `login` go back to the default account (after signing that account out).
    static func forget(_ login: String) {
        for (slug, l) in GH.repoAccounts where l == login { GH.setAccount(nil, forSlug: slug) }
    }

    /// Choices for a repo: the default account or one specific account (only when there is a choice), then "Manage Accounts…".
    static func menu(for slug: String) -> NSMenu {
        let chosen = GH.account(forSlug: slug)
        let menu = NSMenu()
        func add(_ title: String, _ login: String?) {
            let item = SidebarMenuAction.item(title, symbol: "person.crop.circle", enabled: true) {
                GH.setAccount(login, forSlug: slug)
                NotificationCenter.default.post(name: .githubAccountDidChange, object: nil)
            }
            item.image = nil
            item.state = chosen == login ? .on : .off
            menu.addItem(item)
        }
        if all.count > 1 || chosen != nil {
            let active = all.first(where: \.active)?.login
            add(active.map { String(localized: "Default (@\($0))", comment: "Menu item: use the default GitHub account; its login") }
                ?? String(localized: "Default", comment: "Menu item: use the default GitHub account"), nil)
            menu.addItem(.separator())
            for a in all { add("@\(a.login)", a.login) }
            if let chosen, !all.contains(where: { $0.login == chosen }) { add("@\(chosen)", chosen) }   // signed out meanwhile: still shown as the choice
            menu.addItem(.separator())
        }
        menu.addItem(SidebarMenuAction.item(String(localized: "Manage Accounts…", comment: "Menu item: opens the Account settings pane"), symbol: "gearshape", enabled: true) {
            SettingsWindowController.shared.show(paneIndex: 2)
        })
        return menu
    }
}

extension Notification.Name {
    /// Posted on main when the list of signed-in accounts was (re)loaded and differs. object = nil.
    static let githubAccountsDidLoad = Notification.Name("Stemma.githubAccountsDidLoad")
}

/// Sidebar footer: the GitHub account this window's repository uses (avatar + @login). Click to choose another.
/// Hidden for non-GitHub repos and when signed out.
final class GitHubAccountFooter: NSStackView {
    private let repo: () -> Repo?
    private let avatar = GHAvatarView(size: 20)
    private let warning = NSImageView(image: NSImage(systemSymbolName: "exclamationmark.triangle.fill", accessibilityDescription: nil) ?? NSImage())
    private let name = NSTextField(labelWithString: "")

    init(repo: @escaping () -> Repo?) {
        self.repo = repo
        super.init(frame: .zero)
        name.font = .systemFont(ofSize: 11)
        name.textColor = .secondaryLabelColor
        name.lineBreakMode = .byTruncatingTail
        name.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        name.setContentHuggingPriority(.init(1), for: .horizontal)   // text takes the slack: the chevron sits at the trailing edge
        warning.contentTintColor = .systemOrange
        let chevron = NSImageView(image: NSImage(systemSymbolName: "chevron.up.chevron.down", accessibilityDescription: nil) ?? NSImage())
        chevron.symbolConfiguration = .init(pointSize: 9, weight: .semibold)
        chevron.contentTintColor = .tertiaryLabelColor
        chevron.setContentHuggingPriority(.required, for: .horizontal)
        setViews([avatar, warning, name, chevron], in: .leading)
        orientation = .horizontal
        alignment = .centerY
        distribution = .fill
        spacing = 6
        edgeInsets = NSEdgeInsets(top: 8, left: 16, bottom: 10, right: 14)   // same leading/trailing as the sidebar header
        addGestureRecognizer(NSClickGestureRecognizer(target: self, action: #selector(showMenu)))
        setAccessibilityRole(.popUpButton)
        setAccessibilityLabel(String(localized: "GitHub Account", comment: "Accessibility label of the sidebar footer showing the repository's GitHub account"))
        setAccessibilityIdentifier("sidebar.account")
        let nc = NotificationCenter.default
        for n in [Notification.Name.githubAccountDidChange, .githubAccountsDidLoad, .repoListDidChange] {
            nc.addObserver(self, selector: #selector(update), name: n, object: nil)
        }
        update()
    }

    required init?(coder: NSCoder) { fatalError() }

    @objc func update() {
        let all = GitHubAccounts.all
        guard let slug = repo()?.githubSlug, let login = GH.account(forSlug: slug) ?? all.first(where: \.active)?.login else { isHidden = true; return }
        isHidden = false
        let usable = all.first { $0.login == login }?.isValid == true
        avatar.isHidden = !usable
        warning.isHidden = usable
        if usable { avatar.configure(login: login, url: nil) }
        name.stringValue = "@\(login)"
        toolTip = usable
            ? String(localized: "GitHub account used for this repository", comment: "Tooltip of the sidebar footer")
            : String(localized: "This GitHub account is no longer signed in. Click to choose another.", comment: "Tooltip of the sidebar footer when the chosen account is unavailable")
    }

    @objc private func showMenu() {
        guard let slug = repo()?.githubSlug else { return }
        GitHubAccounts.menu(for: slug).popUp(positioning: nil, at: NSPoint(x: 12, y: bounds.maxY + 4), in: self)
        Task { await GitHubAccounts.refresh() }   // accounts added or removed outside the app show up
    }
}
