import AppKit

extension Notification.Name {
    /// Posted by `SyncCoordinator` when a push/pull/fetch starts, progresses or ends.
    static let syncStateDidChange = Notification.Name("Stemma.syncStateDidChange")
    /// Posted by `BranchActions.busy` (object = repo path; userInfo "title" while running, none when done).
    static let branchBusyDidChange = Notification.Name("Stemma.branchBusyDidChange")
}

/// Module-private git helpers for the Branches module.
nonisolated extension GitClient {
    func commitCount(_ range: String) async -> Int {
        Int((try? await run("rev-list", "--count", range))?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "") ?? 0
    }

    func isValidRefName(_ name: String, tag: Bool = false) async -> Bool {
        guard !name.isEmpty, !name.hasPrefix("-") else { return false }
        let r = try? await runRaw(tag ? ["check-ref-format", "refs/tags/\(name)"] : ["check-ref-format", "--branch", name])
        return r?.status == 0
    }

    /// Files that would conflict when merging `ref` into HEAD (git >= 2.38). Nil = could not be determined.
    func mergeConflicts(with ref: String) async -> [String]? {
        guard let r = try? await runRaw(["merge-tree", "--write-tree", "--name-only", "--no-messages", "HEAD", ref]) else { return nil }
        switch r.status {
        case 0: return []
        case 1:
            var seen = Set<String>()
            return r.out.split(separator: "\n").dropFirst().map(String.init).filter { seen.insert($0).inserted }
        default: return nil
        }
    }

    enum ForcePushCheck: Sendable { case safe(String), remoteHasNewCommits, notDiverged }

    /// `git cherry HEAD @{u}`: "-" = upstream commit has a patch-equivalent local commit (rebased away), "+" = only on remote.
    /// A "+" still counts as safe when the branch's reflog shows it once contained the upstream tip (rewritten locally, not pushed by someone else).
    func forcePushCheck() async -> ForcePushCheck {
        guard let r = try? await runRaw(["cherry", "HEAD", "@{u}"]), r.status == 0,
              let sha = (try? await run("rev-parse", "@{u}"))?.trimmingCharacters(in: .whitespacesAndNewlines) else { return .notDiverged }
        let lines = r.out.split(separator: "\n")
        if lines.isEmpty { return .notDiverged }
        guard lines.contains(where: { $0.hasPrefix("+") }) else { return .safe(sha) }
        // A rebase can drop or rewrite commits (already in the new base, conflict resolutions), which `git cherry` can't match.
        // Same rule as git's --force-if-includes: if this branch once contained the upstream tip, nothing on the remote is unseen.
        guard let branch = await currentBranch(),
              let log = try? await runRaw(["rev-list", "-g", "--max-count=200", "refs/heads/\(branch)"]), log.status == 0 else { return .remoteHasNewCommits }
        let seen = Set(log.out.split(separator: "\n").map(String.init))
        guard !seen.isEmpty, let r = try? await runRaw(["rev-list", "-1", sha, "--not"] + seen), r.status == 0 else { return .remoteHasNewCommits }
        return r.out.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? .safe(sha) : .remoteHasNewCommits
    }

    func fetchHeadDate() async -> Date? {
        guard let dir = try? await gitDir() else { return nil }
        return (try? FileManager.default.attributesOfItem(atPath: dir.appendingPathComponent("FETCH_HEAD").path))?[.modificationDate] as? Date
    }

    func nameRev(_ rev: String) async -> String {
        let n = (try? await run("name-rev", "--name-only", "--no-undefined", "--exclude=refs/tags/*", rev))?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if n.isEmpty { return String(rev.prefix(7)) }
        return n.hasPrefix("remotes/") ? String(n.dropFirst(8)) : n
    }
}

@MainActor enum BranchUI {
    static var mainWindow: NSWindow? { Alerts.mainWindow }

    static func presentSheet(_ vc: NSViewController, resizable: Bool = false, on window: NSWindow?, attempts: Int = 6) {
        guard let window = window ?? mainWindow else { return }
        guard window.attachedSheet == nil else {
            if attempts > 0 {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { presentSheet(vc, resizable: resizable, on: window, attempts: attempts - 1) }
            }
            return
        }
        let sheet = NSWindow(contentViewController: vc)
        sheet.styleMask = resizable ? [.titled, .resizable] : [.titled]
        window.beginSheet(sheet)
    }

    static func short(_ s: String, _ n: Int = 22) -> String { s.count > n ? String(s.prefix(n - 1)) + "…" : s }

    /// Icon + text row with a fixed 6pt gap (NSButton's own image/title spacing is inconsistent).
    static func iconLabel(_ symbol: String, _ text: String, size: CGFloat = 13) -> NSStackView {
        let iv = NSImageView(image: NSImage(systemSymbolName: symbol, accessibilityDescription: nil) ?? NSImage())
        iv.symbolConfiguration = .init(pointSize: size, weight: .regular)
        let l = NSTextField(labelWithString: text)
        l.font = .systemFont(ofSize: size)
        let s = NSStackView(views: [iv, l])
        s.spacing = 6
        return s
    }
}

extension NSViewController {
    func endSheet() {
        if let w = view.window, let parent = w.sheetParent { parent.endSheet(w) }
    }
}

/// Toolbar item content. The toolbar supplies the single Liquid Glass capsule, so this draws NO bezel:
/// an NSStackView of icon + labels with a fixed 6pt gap, clickable like a button.
@MainActor class ToolbarContentView: NSView {
    let icon = NSImageView()
    let titleLabel = NSTextField(labelWithString: "")
    let subtitleLabel = NSTextField(labelWithString: "")
    let spinner = NSProgressIndicator()
    /// Icon, spinner and labels. Subclasses may append a trailing control (see `SyncToolbarButton`).
    let row = NSStackView()
    var onClick: (() -> Void)?
    var isEnabled = true { didSet { alphaValue = isEnabled ? 1 : 0.45 } }
    private var pressed = false

    init(maxWidth: CGFloat, twoLine: Bool) {
        super.init(frame: .zero)
        icon.symbolConfiguration = .init(pointSize: 13, weight: .regular)
        icon.setContentHuggingPriority(.required, for: .horizontal)
        spinner.style = .spinning
        spinner.controlSize = .small
        spinner.isDisplayedWhenStopped = false
        spinner.isHidden = true
        titleLabel.font = .systemFont(ofSize: twoLine ? 12 : 13, weight: twoLine ? .semibold : .regular)
        titleLabel.lineBreakMode = .byTruncatingTail
        subtitleLabel.font = .systemFont(ofSize: 10)
        subtitleLabel.textColor = .secondaryLabelColor
        subtitleLabel.lineBreakMode = .byTruncatingTail
        subtitleLabel.isHidden = !twoLine
        // Long text truncates before anything else gives way (otherwise the row overflows its 10pt insets and the icon touches the capsule edge).
        for l in [titleLabel, subtitleLabel] { l.setContentCompressionResistancePriority(.defaultLow, for: .horizontal) }
        let text = NSStackView(views: twoLine ? [titleLabel, subtitleLabel] : [titleLabel])
        text.orientation = .vertical
        text.alignment = .leading
        text.spacing = 0
        row.setViews([icon, spinner, text], in: .leading)
        row.spacing = 6
        row.edgeInsets = NSEdgeInsets(top: 0, left: 10, bottom: 0, right: 10)
        row.translatesAutoresizingMaskIntoConstraints = false
        if #unavailable(macOS 26.0) {   // before macOS 26 the toolbar draws no capsule: show the rounded fill of a standard toolbar field
            let bezel = NSBox(frame: bounds)
            bezel.boxType = .custom
            bezel.titlePosition = .noTitle
            bezel.borderWidth = 0
            bezel.cornerRadius = 6
            bezel.fillColor = .quaternarySystemFill
            bezel.autoresizingMask = [.width, .height]
            addSubview(bezel)
        }
        addSubview(row)
        NSLayoutConstraint.activate([
            row.leadingAnchor.constraint(equalTo: leadingAnchor), row.trailingAnchor.constraint(equalTo: trailingAnchor),
            row.topAnchor.constraint(equalTo: topAnchor), row.bottomAnchor.constraint(equalTo: bottomAnchor),
            heightAnchor.constraint(equalToConstant: 30),
            widthAnchor.constraint(lessThanOrEqualToConstant: maxWidth),
        ])
        setAccessibilityElement(true)   // a plain NSView is ignored by VoiceOver/XCUITest unless marked
        setAccessibilityRole(.button)
    }
    required init?(coder: NSCoder) { fatalError() }

    func set(symbol: String, title: String, subtitle: String? = nil, busy: Bool = false, tint: NSColor = .labelColor) {
        icon.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
        icon.contentTintColor = tint
        icon.isHidden = busy
        busy ? spinner.startAnimation(nil) : spinner.stopAnimation(nil)
        spinner.isHidden = !busy
        titleLabel.stringValue = title
        if let subtitle { subtitleLabel.stringValue = subtitle }
        setAccessibilityLabel(title)
    }

    /// The whole control is one button: claim clicks on the icon/labels too (otherwise those subviews swallow them).
    override func hitTest(_ point: NSPoint) -> NSView? { frame.contains(point) ? self : nil }
    override func mouseDown(with event: NSEvent) { pressed = isEnabled }
    override func mouseUp(with event: NSEvent) {
        defer { pressed = false }
        if pressed, bounds.contains(convert(event.locationInWindow, from: nil)) { onClick?() }
    }
    override func accessibilityPerformPress() -> Bool { onClick?(); return true }
}

/// Reusable form sheet: leading-aligned heading, one 2-column NSGridView (labels | controls), a live validation
/// callout (icon + text, optional file list), and a bottom-right Cancel / primary button row. 20pt margins.
@MainActor final class BranchSheet: NSViewController, NSTextFieldDelegate {
    enum Level { case ok, info, warn, error }
    struct Status {
        var text: String
        var level: Level = .info
        var files: [String] = []
    }

    let heading: String
    let primaryTitle: String
    let width: CGFloat
    let grid = NSGridView()
    let primary = NSButton()
    private let statusIcon = NSImageView()
    private let statusText = NSTextField(wrappingLabelWithString: "")
    private let filesScroll = NSScrollView()
    private let filesStack = NSStackView()
    private var filesHeight: NSLayoutConstraint?
    private let callout = NSStackView()
    private var labelWidth: CGFloat = 0
    var focus: NSView?
    /// Runs on every edit; return nil for "valid, nothing to say".
    var validate: (() async -> Status?)?
    var onPrimary: (() -> Void)?
    private var generation = 0

    init(heading: String, primary: String, width: CGFloat = 460) {
        self.heading = heading
        primaryTitle = primary
        self.width = width
        super.init(nibName: nil, bundle: nil)
    }
    required init?(coder: NSCoder) { fatalError() }

    /// Adds a form row: right-aligned label in column 0, control filling column 1 (empty label = control only).
    func addRow(_ label: String, _ control: NSView) {
        if grid.numberOfColumns == 0 {
            grid.addColumn(with: [])
            grid.addColumn(with: [])
        }
        let l: NSView = label.isEmpty ? NSGridCell.emptyContentView : {
            let t = NSTextField(labelWithString: label)
            t.textColor = .secondaryLabelColor
            labelWidth = max(labelWidth, t.intrinsicContentSize.width)
            return t
        }()
        control.setContentHuggingPriority(.init(1), for: .horizontal)
        grid.addRow(with: [l, control])
    }

    override func loadView() {
        let title = NSTextField(labelWithString: heading)
        title.font = .systemFont(ofSize: 15, weight: .bold)
        title.alignment = .left

        grid.rowSpacing = 10
        grid.columnSpacing = 8
        grid.rowAlignment = .firstBaseline
        if grid.numberOfColumns == 2 {
            grid.column(at: 0).xPlacement = .trailing
            grid.column(at: 1).xPlacement = .fill
            grid.column(at: 0).width = ceil(labelWidth)
        }

        statusIcon.setContentHuggingPriority(.required, for: .horizontal)
        statusIcon.imageScaling = .scaleNone
        statusIcon.widthAnchor.constraint(equalToConstant: 16).isActive = true
        statusIcon.heightAnchor.constraint(equalToConstant: 16).isActive = true   // one text line high: symbol centres on line 1
        statusIcon.symbolConfiguration = .init(pointSize: 13, weight: .regular)
        statusText.font = .systemFont(ofSize: 12)
        statusText.preferredMaxLayoutWidth = width - 40 - 20
        let top = NSStackView(views: [statusIcon, statusText])
        top.alignment = .top
        top.spacing = 6
        filesStack.orientation = .vertical
        filesStack.alignment = .leading
        filesStack.spacing = 2
        filesStack.edgeInsets = NSEdgeInsets(top: 4, left: 6, bottom: 4, right: 6)
        filesStack.translatesAutoresizingMaskIntoConstraints = false
        filesScroll.contentView = TopAlignedClipView()   // a plain clip view pins a short list to the bottom and opens a long one at its end
        filesScroll.documentView = filesStack
        filesScroll.hasVerticalScroller = true
        filesScroll.borderType = .bezelBorder
        filesScroll.drawsBackground = false
        filesScroll.isHidden = true
        filesHeight = filesScroll.heightAnchor.constraint(equalToConstant: 60)
        filesHeight?.isActive = true
        callout.orientation = .vertical
        callout.alignment = .leading
        callout.spacing = 8
        callout.addArrangedSubview(top)
        callout.addArrangedSubview(filesScroll)
        callout.isHidden = true

        let cancel = NSButton(title: String(localized: "Cancel", comment: "Button or title text"), target: self, action: #selector(cancel(_:)))
        cancel.keyEquivalent = "\u{1b}"
        primary.title = primaryTitle
        primary.target = self
        primary.action = #selector(primaryClicked(_:))
        primary.keyEquivalent = "\r"
        primary.isEnabled = validate == nil
        let spacer = NSView()
        spacer.setContentHuggingPriority(.init(1), for: .horizontal)
        let buttons = NSStackView(views: [spacer, cancel, primary])
        buttons.spacing = 10

        let stack = NSStackView(views: [title, grid, callout, buttons])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 14
        stack.setCustomSpacing(20, after: title)
        stack.setCustomSpacing(20, after: callout)
        stack.distribution = .fill   // a resizable sheet gives extra height to the grid (e.g. Create PR's description box)
        grid.setContentHuggingPriority(.init(1), for: .vertical)
        stack.translatesAutoresizingMaskIntoConstraints = false
        let root = NSView()
        root.addSubview(stack)
        NSLayoutConstraint.activate([
            root.widthAnchor.constraint(equalToConstant: width),
            stack.topAnchor.constraint(equalTo: root.topAnchor, constant: 20), stack.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -20),
            stack.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 20), stack.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -20),
            grid.leadingAnchor.constraint(equalTo: stack.leadingAnchor), grid.trailingAnchor.constraint(equalTo: stack.trailingAnchor),
            callout.leadingAnchor.constraint(equalTo: stack.leadingAnchor), callout.trailingAnchor.constraint(equalTo: stack.trailingAnchor),
            buttons.leadingAnchor.constraint(equalTo: stack.leadingAnchor), buttons.trailingAnchor.constraint(equalTo: stack.trailingAnchor),
            filesScroll.widthAnchor.constraint(equalTo: callout.widthAnchor),
            filesStack.widthAnchor.constraint(equalTo: filesScroll.contentView.widthAnchor),
        ])
        view = root
        revalidate()
    }

    override func viewDidAppear() {
        super.viewDidAppear()
        if let focus { view.window?.makeFirstResponder(focus) }
    }

    func revalidate() {
        guard let validate else { return }
        generation += 1
        let g = generation
        Task {
            let s = await validate()
            guard g == generation else { return }
            show(s)
            primary.isEnabled = s?.level != .error
        }
    }

    private func show(_ s: Status?) {
        guard let s, !s.text.isEmpty else { callout.isHidden = true; return }
        callout.isHidden = false
        let (symbol, color): (String, NSColor) = switch s.level {
        case .ok: ("checkmark.circle.fill", .systemGreen)
        case .info: ("info.circle.fill", .systemBlue)
        case .warn: ("exclamationmark.triangle.fill", .systemOrange)
        case .error: ("exclamationmark.circle.fill", .systemRed)
        }
        statusIcon.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
        statusIcon.contentTintColor = color
        statusText.stringValue = s.text
        statusText.textColor = s.level == .error || s.level == .info ? .secondaryLabelColor : .labelColor
        filesStack.arrangedSubviews.forEach { $0.removeFromSuperview() }
        for f in s.files {
            let l = NSTextField(labelWithString: f)
            l.font = .systemFont(ofSize: 11)
            l.textColor = .secondaryLabelColor
            l.lineBreakMode = .byTruncatingMiddle
            filesStack.addArrangedSubview(l)
        }
        filesScroll.isHidden = s.files.isEmpty
        filesStack.layoutSubtreeIfNeeded()
        filesHeight?.constant = min(filesStack.fittingSize.height, 5 * 16 + 12)   // exactly the rows (no slack above the first one), at most ~5
    }

    func controlTextDidChange(_ obj: Notification) { revalidate() }
    @objc func changed(_ sender: Any?) { revalidate() }
    @objc private func cancel(_ sender: Any?) { endSheet() }
    @objc private func primaryClicked(_ sender: Any?) { endSheet(); onPrimary?() }
}

private final class TopAlignedClipView: NSClipView {
    override var isFlipped: Bool { true }
}
