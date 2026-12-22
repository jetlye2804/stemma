import AppKit

/// GitHub account pane (embedded in Settings, usable standalone). Auth is the GitHub CLI's own; no tokens are stored here.
/// Sign-in runs `gh auth login --web`, shows the one-time device code, then `gh auth setup-git`.
final class AccountViewController: NSViewController {
    enum State {
        case loading, notInstalled, signedOut, signingIn(code: String?)
        /// Every account gh is signed in to, the default (active) one first.
        case signedIn([GitHubAccount])

        var key: String {
            switch self {
            case .loading: "loading"
            case .notInstalled: "notInstalled"
            case .signedOut: "signedOut"
            case .signingIn: "signingIn"
            case .signedIn(let a): "in:" + a.map { "\($0.login)/\($0.active)/\($0.state)" }.joined(separator: ",")
            }
        }
    }

    private(set) var state: State = .loading
    private let content = NSStackView()
    /// The signed-in state: one row per account, pinned to the top (the pane is as tall as the list).
    private let list = NSStackView()
    private var listLayout: [NSLayoutConstraint] = []
    private var centeredLayout: [NSLayoutConstraint] = []
    /// Name and public email per login, loaded after the rows are shown.
    private var profiles: [String: GitHubUser] = [:]
    private var login: GHLoginSession?
    /// The active account when "Add Account" started; it stays the default (gh makes a newly added account active).
    private var addingTo: String?
    private var refreshGeneration = 0
    private var quitObserver: NSObjectProtocol?

    isolated deinit {
        login?.cancel()
        if let quitObserver { NotificationCenter.default.removeObserver(quitObserver) }
    }

    override func loadView() {
        view = NSView()
        content.orientation = .vertical
        content.alignment = .centerX
        content.spacing = 12
        content.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(content)
        NSLayoutConstraint.activate([
            content.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            content.centerYAnchor.constraint(equalTo: view.centerYAnchor),
            content.leadingAnchor.constraint(greaterThanOrEqualTo: view.leadingAnchor, constant: 20),
            content.widthAnchor.constraint(lessThanOrEqualToConstant: 380),
        ])
        list.orientation = .vertical
        list.alignment = .leading
        list.spacing = 12
        list.distribution = .fill
        list.setHuggingPriority(.required, for: .vertical)   // the pane is exactly as tall as the rows
        list.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(list)
        NSLayoutConstraint.activate([
            list.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 16),
            list.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -16),
        ])
        listLayout = [list.topAnchor.constraint(equalTo: view.topAnchor, constant: 16), list.bottomAnchor.constraint(equalTo: view.bottomAnchor, constant: -16)]
        centeredLayout = [view.heightAnchor.constraint(greaterThanOrEqualToConstant: 340)]   // room for the centered states
        // Do not leave gh polling GitHub for the code's lifetime (~15 min) after quit.
        quitObserver = NotificationCenter.default.addObserver(forName: NSApplication.willTerminateNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.login?.cancel() }
        }
        render()
    }

    override func viewWillAppear() {
        super.viewWillAppear()
        refresh()
    }

    /// Re-checks gh install + login state; posts `.githubAccountDidChange` if it changed (e.g. external `gh auth login`).
    @objc func refresh() {
        guard login == nil else { return }
        refreshGeneration += 1
        let generation = refreshGeneration
        Task {
            let next = await Self.detectState()
            // A newer refresh or a sign-in started meanwhile: do not clobber its UI.
            guard generation == refreshGeneration, login == nil else { return }
            var wasLoading = false
            if case .loading = state { wasLoading = true }
            set(next, notify: !wasLoading && state.key != next.key)
        }
    }

    private static func detectState() async -> State {
        guard GH.isInstalled else { return .notInstalled }
        let accounts = await GitHubAccounts.refresh()
        if !accounts.isEmpty { return .signedIn(accounts) }
        // Signed out, or a gh too old to list accounts: then there is just the active one.
        guard await GH.isLoggedIn(), let user = try? await GitHubAPI.currentUser() else { return .signedOut }
        return .signedIn([GitHubAccount(login: user.login, active: true, state: "success")])
    }

    private var accounts: [GitHubAccount] {
        if case .signedIn(let a) = state { a } else { [] }
    }

    func set(_ new: State, notify: Bool = false) {
        state = new
        render()
        if notify { NotificationCenter.default.post(name: .githubAccountDidChange, object: nil) }
    }

    // MARK: Sign in / out

    @objc private func signIn() {
        guard let exe = GH.executable else { return set(.notInstalled) }
        refreshGeneration += 1   // invalidate any in-flight refresh
        addingTo = accounts.first(where: \.active)?.login
        set(.signingIn(code: nil))
        let session = GHLoginSession(executable: exe)
        login = session
        session.start(onCode: { [weak self] code in
            guard let self, login === session else { return }
            set(.signingIn(code: code))
            NSWorkspace.shared.open(URL(string: "https://github.com/login/device")!)
        }, onExit: { [weak self] status, err in
            guard let self, login === session else { return }
            login = nil
            if session.cancelled { return refresh() }
            Task {
                var failure: String?
                if status != 0 {
                    failure = Self.meaningful(err) ?? String(localized: "Sign-in failed.", comment: "Error shown when GitHub sign-in fails")
                } else {
                    // Required: git HTTPS push fails otherwise (the app sets GIT_TERMINAL_PROMPT=0).
                    do { try await GH.run(["auth", "setup-git"]) } catch { failure = String(localized: "Signed in, but “gh auth setup-git” failed: \(error.localizedDescription)", comment: "Error after GitHub sign-in when configuring git credentials fails; underlying error") }
                    // Adding an account must not change which one the existing repositories use.
                    if let previous = self.addingTo { _ = try? await GH.run(["auth", "switch", "--hostname", "github.com", "--user", previous]) }
                }
                if let failure { self.present(message: failure) }
                self.refresh()
                NotificationCenter.default.post(name: .githubAccountDidChange, object: nil)
            }
        })
    }

    /// stderr without the device-code instructions.
    private static func meaningful(_ err: String) -> String? {
        let lines = err.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty && !$0.contains("one-time code") && !$0.hasPrefix("Open this URL") && !$0.hasPrefix("Press Enter") }
        return lines.isEmpty ? nil : lines.joined(separator: "\n")
    }

    @objc private func cancelSignIn() { login?.cancel() }

    /// Signs out the account named by the button's identifier, or the active one.
    @objc private func signOut(_ sender: NSButton) {
        let target = sender.identifier?.rawValue
        let last = accounts.count <= 1
        let r = Alerts.modal(
            target.map { String(localized: "Sign out of @\($0)?", comment: "Alert title; GitHub login") } ?? String(localized: "Sign out of GitHub?", comment: "Alert title"),
            last ? String(localized: "You will not be able to push over HTTPS or use Issues and Pull Requests until you sign in again.", comment: "Alert detail")
                 : String(localized: "Repositories set to use this account will use the default account instead.", comment: "Alert detail when signing out one of several GitHub accounts"),
            buttons: [String(localized: "Sign Out", comment: "Button title"), String(localized: "Cancel", comment: "Button title")], destructive: true)
        guard r == 0 else { return }
        // With several accounts gh needs --user (prompts are disabled).
        let args = ["auth", "logout", "--hostname", "github.com"] + (target.map { ["--user", $0] } ?? [])
        Task {
            do {
                try await GH.run(args)
                if let target { GitHubAccounts.forget(target) }
                accountsChanged()   // gh makes another account the default when one is left
            } catch { present(message: error.localizedDescription) }
        }
    }

    /// Makes another signed-in account the default one (gh's active account).
    @objc private func makeDefault(_ sender: NSButton) {
        guard let target = sender.identifier?.rawValue else { return }
        Task {
            do {
                try await GH.run(["auth", "switch", "--hostname", "github.com", "--user", target])
                accountsChanged()
            } catch { present(message: error.localizedDescription) }
        }
    }

    private func accountsChanged() {
        refresh()
        NotificationCenter.default.post(name: .githubAccountDidChange, object: nil)
    }

    private func present(message: String) {
        Alerts.modal(String(localized: "GitHub", comment: "Alert title"), message)
    }

    @objc private func copyCommand(_ sender: NSButton) {
        NSPasteboard.copy(sender.identifier?.rawValue ?? "")
        sender.flashCopied()
    }

    @objc private func openInstallPage() { NSWorkspace.shared.open(URL(string: "https://cli.github.com")!) }
    @objc private func openDevicePage() { NSWorkspace.shared.open(URL(string: "https://github.com/login/device")!) }

    // MARK: Rendering

    private func render() {
        guard isViewLoaded else { return }
        content.arrangedSubviews.forEach { $0.removeFromSuperview() }
        list.arrangedSubviews.forEach { $0.removeFromSuperview() }
        var listed = false
        if case .signedIn = state { listed = true }
        content.isHidden = listed
        list.isHidden = !listed
        NSLayoutConstraint.deactivate(listed ? centeredLayout : listLayout)
        NSLayoutConstraint.activate(listed ? listLayout : centeredLayout)
        switch state {
        case .loading:
            let spinner = NSProgressIndicator()
            spinner.style = .spinning
            spinner.controlSize = .regular
            spinner.startAnimation(nil)
            content.addArrangedSubview(spinner)

        case .notInstalled:
            add(symbol: "exclamationmark.triangle.fill", tint: .systemOrange, title: String(localized: "GitHub CLI not found", comment: "Empty state or section text"),
                subtitle: String(localized: "Stemma signs in to GitHub through the GitHub CLI (gh). Install it with Homebrew, then retry.", comment: "Empty state or section text"))
            let cmd = NSTextField(labelWithString: "brew install gh")
            cmd.font = .monospacedSystemFont(ofSize: 13, weight: .regular)
            cmd.isSelectable = true
            let row = NSStackView(views: [cmd, copyButton("brew install gh")])
            row.spacing = 8
            content.addArrangedSubview(row)
            let link = NSButton(title: "cli.github.com", target: self, action: #selector(openInstallPage))
            link.bezelStyle = .inline
            link.isBordered = false
            link.contentTintColor = .linkColor
            content.addArrangedSubview(link)
            content.addArrangedSubview(button(String(localized: "Retry", comment: "Button title"), #selector(refresh), prominent: true))

        case .signedOut:
            add(symbol: "person.crop.circle", tint: .controlAccentColor, title: String(localized: "Not signed in to GitHub", comment: "Empty state or section text"),
                subtitle: String(localized: "Sign in to use Issues and Pull Requests and to push over HTTPS.", comment: "Empty state or section text"))
            content.addArrangedSubview(button(String(localized: "Sign in with GitHub", comment: "Button title"), #selector(signIn), prominent: true))

        case .signingIn(let code):
            if let code {
                add(symbol: "key.fill", tint: .controlAccentColor, title: String(localized: "Enter this code on GitHub", comment: "Empty state or section text"),
                    subtitle: addingTo == nil
                        ? String(localized: "Your browser should open github.com/login/device. Paste or type the code to authorize Stemma.", comment: "Empty state or section text")
                        : String(localized: "Your browser should open github.com/login/device. Make sure it is signed in to the GitHub account you want to add, then paste or type the code.", comment: "Sign-in instructions when adding another GitHub account"))
                let codeLabel = NSTextField(labelWithString: code)
                codeLabel.font = .monospacedSystemFont(ofSize: 32, weight: .semibold)
                codeLabel.isSelectable = true
                content.addArrangedSubview(codeLabel)
                let row = NSStackView(views: [copyButton(code), button(String(localized: "Open GitHub", comment: "Button title"), #selector(openDevicePage))])
                row.spacing = 8
                content.addArrangedSubview(row)
            } else {
                add(symbol: "person.crop.circle", tint: .controlAccentColor, title: String(localized: "Contacting GitHub", comment: "Empty state or section text"), subtitle: nil)
            }
            let spinner = NSProgressIndicator()
            spinner.style = .spinning
            spinner.controlSize = .small
            spinner.startAnimation(nil)
            let waiting = NSTextField(labelWithString: code == nil ? String(localized: "Requesting a code…", comment: "Sign-in status") : String(localized: "Waiting for authorization…", comment: "Sign-in status"))
            waiting.textColor = .secondaryLabelColor
            let status = NSStackView(views: [spinner, waiting])
            status.spacing = 8
            content.addArrangedSubview(status)
            content.addArrangedSubview(button(String(localized: "Cancel", comment: "Button title"), #selector(cancelSignIn)))

        case .signedIn(let accounts):
            for (i, account) in accounts.enumerated() {
                if i > 0 { addFullWidth(separator()) }
                addFullWidth(row(account))
            }
            addFullWidth(separator())
            let add = button(String(localized: "Add Account…", comment: "Button title: sign in to another GitHub account"), #selector(signIn))
            let note = NSTextField(wrappingLabelWithString: accounts.count > 1
                ? String(localized: "Repositories use the default account. To use another account for one repository, click the account at the bottom of its sidebar.", comment: "Account pane note explaining per-repository accounts")
                : "")
            note.font = .preferredFont(forTextStyle: .footnote)
            note.textColor = .secondaryLabelColor
            note.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            note.setContentHuggingPriority(.init(1), for: .horizontal)   // the note takes the slack: the button sits at the trailing edge
            let footer = NSStackView(views: [note, add])
            footer.spacing = 12
            footer.distribution = .fill
            footer.alignment = .centerY
            addFullWidth(footer)
            loadProfiles(accounts)
        }
    }

    private func addFullWidth(_ v: NSView) {
        list.addArrangedSubview(v)
        v.widthAnchor.constraint(equalTo: list.widthAnchor).isActive = true
    }

    private func separator() -> NSView {
        let line = NSBox()
        line.boxType = .separator
        return line
    }

    /// Avatar, name over "@login · email", then "Default" or a Make Default button, and Sign Out.
    private func row(_ account: GitHubAccount) -> NSView {
        let avatar = GHAvatarView(size: 32)
        avatar.configure(login: account.login, url: profiles[account.login]?.avatarURL)
        let profile = profiles[account.login]
        let fullName = profile?.name.flatMap { $0.isEmpty ? nil : $0 }
        let title = NSTextField(labelWithString: fullName ?? "@\(account.login)")
        title.lineBreakMode = .byTruncatingTail
        let handle = fullName == nil ? nil : "@\(account.login)"
        let detail = NSTextField(labelWithString: account.isValid
            ? [handle, profile?.email].compactMap { $0 }.joined(separator: " · ")
            : String(localized: "Sign-in expired. Sign out and add this account again.", comment: "Account row detail when the stored sign-in no longer works"))
        detail.font = .systemFont(ofSize: 11)
        detail.textColor = .secondaryLabelColor
        detail.lineBreakMode = .byTruncatingTail
        detail.isSelectable = account.isValid
        detail.isHidden = detail.stringValue.isEmpty
        let text = NSStackView(views: [title, detail])
        text.orientation = .vertical
        text.alignment = .leading
        text.spacing = 2
        text.setHuggingPriority(.init(1), for: .horizontal)   // text takes the slack: the controls sit at the trailing edge
        for l in [title, detail] { l.setContentCompressionResistancePriority(.defaultLow, for: .horizontal) }

        var views: [NSView] = [avatar, text]
        if !account.isValid {
            let warning = NSImageView(image: NSImage(systemSymbolName: "exclamationmark.triangle.fill", accessibilityDescription: String(localized: "Sign-in expired", comment: "Accessibility description")) ?? NSImage())
            warning.contentTintColor = .systemOrange
            views.append(warning)
        } else if account.active {
            let seal = NSImageView(image: NSImage(systemSymbolName: "checkmark.seal.fill", accessibilityDescription: nil) ?? NSImage())
            seal.contentTintColor = .systemGreen
            let label = NSTextField(labelWithString: String(localized: "Default", comment: "Marks the default GitHub account in the account list"))
            label.textColor = .secondaryLabelColor
            let badge = NSStackView(views: [seal, label])
            badge.spacing = 6
            badge.setHuggingPriority(.required, for: .horizontal)
            views.append(badge)
        } else {
            views.append(button(String(localized: "Make Default", comment: "Button title: make this GitHub account the default one"), #selector(makeDefault(_:)), login: account.login))
        }
        views.append(button(String(localized: "Sign Out", comment: "Button title"), #selector(signOut(_:)), login: account.login))
        let row = NSStackView(views: views)
        row.spacing = 8
        row.distribution = .fill   // the text column stretches, so every row's controls end at the same trailing edge
        row.setCustomSpacing(10, after: avatar)
        row.setCustomSpacing(12, after: text)
        row.alignment = .centerY
        return row
    }

    /// Fills in name and public email (each account's own profile, read with its own sign-in), then redraws the rows.
    private func loadProfiles(_ accounts: [GitHubAccount]) {
        for account in accounts where account.isValid && profiles[account.login] == nil {
            Task {
                guard let out = try? await GH.run(["api", "user"], account: account.login),
                      let user: GitHubUser = try? GitHubAPI.decode(out), profiles[account.login] == nil else { return }
                profiles[account.login] = user
                if case .signedIn = state { render() }
            }
        }
    }

    private func add(symbol: String, tint: NSColor, title: String, subtitle: String?) {
        let icon = NSImageView(image: NSImage(systemSymbolName: symbol, accessibilityDescription: nil) ?? NSImage())
        icon.symbolConfiguration = .init(pointSize: 40, weight: .light)
        icon.contentTintColor = tint
        let t = NSTextField(labelWithString: title)
        t.font = .preferredFont(forTextStyle: .title3)
        t.lineBreakMode = .byTruncatingTail
        content.addArrangedSubview(icon)
        content.addArrangedSubview(t)
        if let subtitle {
            let s = NSTextField(wrappingLabelWithString: subtitle)
            s.alignment = .center
            s.textColor = .secondaryLabelColor
            s.preferredMaxLayoutWidth = 340
            content.addArrangedSubview(s)
        }
    }

    private func button(_ title: String, _ action: Selector, prominent: Bool = false, login: String? = nil) -> NSButton {
        let b = NSButton(title: title, target: self, action: action)
        b.bezelStyle = .glass
        if prominent { b.bezelColor = .controlAccentColor }
        if let login { b.identifier = NSUserInterfaceItemIdentifier(login) }   // which account the row's button acts on
        b.setContentHuggingPriority(.required, for: .horizontal)
        return b
    }

    private func copyButton(_ text: String) -> NSButton {
        // Image-only (no default image+title gap); tooltip carries the label.
        let b = NSButton(image: NSImage(systemSymbolName: "doc.on.doc", accessibilityDescription: String(localized: "Copy", comment: "Accessibility description")) ?? NSImage(),
                         target: self, action: #selector(copyCommand(_:)))
        b.toolTip = String(localized: "Copy", comment: "Tooltip")
        b.bezelStyle = .glass
        b.identifier = NSUserInterfaceItemIdentifier(text)
        return b
    }
}

/// One `gh auth login --web` run. Parses the one-time code from stderr; `cancel()` terminates gh.
/// Honors GH_CONFIG_DIR from the app's environment (used for isolated testing).
nonisolated final class GHLoginSession: @unchecked Sendable {
    private let process = Process()
    private let lock = NSLock()
    private var _cancelled = false
    var cancelled: Bool { lock.withLock { _cancelled } }

    init(executable: String) {
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = ["auth", "login", "--hostname", "github.com", "--git-protocol", "https", "--web", "--skip-ssh-key"]
        var env = Shell.environment   // GH_PROMPT_DISABLED=1: gh does not wait for Enter, and we open the browser ourselves
        env["GH_BROWSER"] = "true"
        process.environment = env
    }

    /// Callbacks run on the main actor: `onCode` once, `onExit` with the exit status and stderr text.
    @MainActor func start(onCode: @escaping @MainActor (String) -> Void, onExit: @escaping @MainActor (Int32, String) -> Void) {
        let err = Pipe()
        process.standardError = err
        process.standardOutput = FileHandle.nullDevice
        process.standardInput = FileHandle.nullDevice
        let collected = Collected()
        let exit = DispatchGroup()
        exit.enter()
        DispatchQueue.global().async {
            var all = Data(), sent = false
            while case let chunk = err.fileHandleForReading.availableData, !chunk.isEmpty {
                all.append(chunk)
                let text = String(decoding: all, as: UTF8.self)   // whole buffer: a split line or UTF-8 sequence still parses
                collected.set(text)
                if !sent, let code = Self.parseCode(text) { sent = true; Task { @MainActor in onCode(code) } }
            }
            exit.leave()
        }
        process.terminationHandler = { p in
            exit.wait()   // drain stderr first
            let status = p.terminationStatus, text = collected.text.trimmingCharacters(in: .whitespacesAndNewlines)
            Task { @MainActor in onExit(status, text) }
        }
        do { try process.run() } catch {
            try? err.fileHandleForWriting.close()   // lets the reader thread see EOF and exit
            Task { @MainActor in onExit(-1, error.localizedDescription) }
        }
    }

    func cancel() {
        lock.withLock { _cancelled = true }
        if process.isRunning { process.terminate() }
    }

    /// "! First copy your one-time code: ABCD-1234"
    static func parseCode(_ text: String) -> String? {
        guard let r = text.range(of: "one-time code: ") else { return nil }
        let code = String(text[r.upperBound...].prefix(9))
        return code.count == 9 && code.dropFirst(4).first == "-" ? code : nil
    }

    private final class Collected: @unchecked Sendable {
        private let lock = NSLock()
        private var s = ""
        func set(_ t: String) { lock.withLock { s = t } }
        var text: String { lock.withLock { s } }
    }
}
