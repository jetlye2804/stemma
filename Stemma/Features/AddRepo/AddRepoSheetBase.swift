import AppKit

/// Shared chrome for the Clone / New repository sheets: 20pt insets, status line, Cancel + primary buttons, parent folder row.
class AddRepoSheetController: NSViewController, NSTextFieldDelegate {
    static let lastParentKey = "AddRepo.lastParentFolder"
    static var lastParent: String {
        get {
            if let p = UserDefaults.standard.string(forKey: lastParentKey), FileManager.default.fileExists(atPath: p) { return p }
            let dev = NSHomeDirectory() + "/Developer"
            return FileManager.default.fileExists(atPath: dev) ? dev : NSHomeDirectory()
        }
        set { UserDefaults.standard.set(newValue, forKey: lastParentKey) }
    }

    let cancelButton = NSButton(title: String(localized: "Cancel", comment: "Button title"), target: nil, action: nil)
    let primaryButton = NSButton(title: String(localized: "OK", comment: "Button title"), target: nil, action: nil)
    let statusLabel = NSTextField(wrappingLabelWithString: "")
    private let statusIcon = NSImageView(image: NSImage(systemSymbolName: "xmark.octagon.fill", accessibilityDescription: String(localized: "Error", comment: "Accessibility description for icon")) ?? NSImage())
    private let statusCallout = NSStackView()
    let chooseButton = NSButton(title: String(localized: "Choose…", comment: "Button title"), target: nil, action: nil)
    /// The running create / clone work; Cancel cancels it (Core terminates the child process).
    var task: Task<Void, Never>?
    let spinner = NSProgressIndicator()
    let parentField = NSTextField(string: AddRepoSheetController.lastParent)
    let pathHint = NSTextField(labelWithString: "")
    /// Called once on success so the window controller can select the repo.
    var onFinish: ((Repo) -> Void)?

    var parentURL: URL { URL(fileURLWithPath: (parentField.stringValue as NSString).expandingTildeInPath) }

    /// Subclasses call this from `loadView()` with their content rows; it builds the root view.
    func installContent(_ rows: [NSView], width: CGFloat = 560) {
        statusLabel.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        statusIcon.contentTintColor = .systemRed
        statusIcon.setContentHuggingPriority(.required, for: .horizontal)
        statusCallout.addArrangedSubview(statusIcon)
        statusCallout.addArrangedSubview(statusLabel)
        statusCallout.spacing = 6
        statusCallout.alignment = .firstBaseline
        statusCallout.isHidden = true
        spinner.style = .spinning
        spinner.controlSize = .small
        spinner.isDisplayedWhenStopped = false

        cancelButton.target = self; cancelButton.action = #selector(cancelAction)
        cancelButton.keyEquivalent = "\u{1b}"
        primaryButton.target = self; primaryButton.action = #selector(primaryAction)
        primaryButton.keyEquivalent = "\r"
        let spacer = NSView()
        spacer.setContentHuggingPriority(.init(1), for: .horizontal)
        let buttons = NSStackView(views: [spinner, spacer, cancelButton, primaryButton])
        buttons.spacing = 8

        let stack = NSStackView(views: rows + [statusCallout, buttons])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 12
        if let last = rows.last { stack.setCustomSpacing(20, after: last) }   // 20pt above the button row
        stack.setCustomSpacing(20, after: statusCallout)
        stack.edgeInsets = NSEdgeInsets(top: 20, left: 20, bottom: 20, right: 20)
        stack.translatesAutoresizingMaskIntoConstraints = false
        let root = NSView()
        root.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: root.topAnchor), stack.bottomAnchor.constraint(equalTo: root.bottomAnchor),
            stack.leadingAnchor.constraint(equalTo: root.leadingAnchor), stack.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            root.widthAnchor.constraint(equalToConstant: width),
        ])
        for v in rows + [statusCallout, buttons] {   // fill the content width
            v.widthAnchor.constraint(equalTo: stack.widthAnchor, constant: -40).isActive = true
        }
        view = root
    }

    /// "[parent path field] [Choose…]"
    func makeParentRow() -> NSStackView {
        parentField.delegate = self
        parentField.lineBreakMode = .byTruncatingHead
        parentField.placeholderString = String(localized: "Parent folder", comment: "Text field placeholder")
        let choose = chooseButton
        choose.target = self; choose.action = #selector(chooseParent)
        parentField.setContentHuggingPriority(.init(1), for: .horizontal)
        choose.setContentHuggingPriority(.required, for: .horizontal)
        let row = NSStackView(views: [parentField, choose])
        row.spacing = 8
        return row
    }

    @objc private func chooseParent() {
        let p = NSOpenPanel()
        p.canChooseDirectories = true; p.canChooseFiles = false; p.canCreateDirectories = true
        p.prompt = String(localized: "Choose", comment: "Open panel confirm button")
        p.directoryURL = parentURL
        p.beginSheetModal(for: view.window!) { [weak self] r in
            guard r == .OK, let url = p.url, let self else { return }
            self.parentField.stringValue = url.path
            self.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification))
        }
    }

    func controlTextDidChange(_ obj: Notification) {}

    @objc func primaryAction() {}
    @objc func cancelAction() {
        task?.cancel()
        dismiss(nil)
    }

    func showError(_ message: String?) {
        statusLabel.stringValue = message ?? ""
        statusCallout.isHidden = message == nil
    }

    func setBusy(_ busy: Bool) {
        busy ? spinner.startAnimation(nil) : spinner.stopAnimation(nil)
        primaryButton.isEnabled = !busy
    }

    /// Success: remember the folder, close the sheet and select the repo.
    func finish(_ repo: Repo) {
        AddRepoSheetController.lastParent = parentURL.path
        dismiss(nil)
        onFinish?(repo)
    }

    static func makeLabel(_ s: String) -> NSTextField {
        let l = NSTextField(labelWithString: s)
        l.alignment = .right
        return l
    }

    /// Form grid: label column exactly as wide as the longest label, fields fill the rest.
    static func makeGrid(_ rows: [[NSView]]) -> NSGridView {
        let grid = NSGridView(views: rows)
        grid.rowSpacing = 8
        grid.columnSpacing = 8
        grid.rowAlignment = .firstBaseline
        grid.column(at: 0).xPlacement = .trailing
        grid.column(at: 0).width = rows.compactMap { ($0.first as? NSTextField)?.intrinsicContentSize.width }.max() ?? 0
        grid.column(at: 1).xPlacement = .fill
        return grid
    }
}

/// HTTPS / SSH choice for new GitHub remotes (Clone, New Repository › Publish). Remembered; the first default follows
/// `gh config get git_protocol`.
@MainActor enum AddRepoProtocol {
    private static let key = "AddRepo.useSSH"
    static var ssh: Bool {
        get { UserDefaults.standard.bool(forKey: key) }
        set { UserDefaults.standard.set(newValue, forKey: key) }
    }

    /// "HTTPS | SSH" capsule + a hint shown for SSH. `onChange` runs after the preference is saved.
    static func picker(onChange: @escaping () -> Void) -> NSView {
        let seg = NSSegmentedControl(labels: ["HTTPS", "SSH"], trackingMode: .selectOne, target: nil, action: nil)
        GHKit.liquidSegmented(seg)
        seg.selectedSegment = ssh ? 1 : 0
        let hint = NSTextField(labelWithString: String(localized: "Uses the SSH key added to your GitHub account.", comment: "Hint next to the SSH protocol choice"))
        hint.textColor = .secondaryLabelColor
        hint.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        hint.lineBreakMode = .byTruncatingTail
        hint.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        hint.isHidden = !ssh
        let handler = ProtocolHandler { i in ssh = i == 1; hint.isHidden = i != 1; onChange() }
        seg.target = handler
        seg.action = #selector(ProtocolHandler.changed(_:))
        objc_setAssociatedObject(seg, &handlerKey, handler, .OBJC_ASSOCIATION_RETAIN)
        Task {   // first run: follow gh's own setting
            guard UserDefaults.standard.object(forKey: key) == nil, GH.isInstalled,
                  let p = try? await GH.run(["config", "get", "git_protocol"]) else { return }
            ssh = p.trimmingCharacters(in: .whitespacesAndNewlines) == "ssh"
            seg.selectedSegment = ssh ? 1 : 0; hint.isHidden = !ssh; onChange()
        }
        let row = NSStackView(views: [seg, hint])
        row.spacing = 8
        row.alignment = .centerY
        return row
    }

    private static var handlerKey = 0
    private final class ProtocolHandler: NSObject {
        let run: (Int) -> Void
        init(_ run: @escaping (Int) -> Void) { self.run = run }
        @objc func changed(_ s: NSSegmentedControl) { run(s.selectedSegment) }
    }
}
