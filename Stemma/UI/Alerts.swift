import AppKit

/// The one place alerts are built and shown, so confirmations look and behave the same everywhere:
/// first button on the right; for destructive actions Cancel (the last button) is the default and Esc cancels.
@MainActor enum Alerts {
    static var mainWindow: NSWindow? { NSApp.windows.first { $0.windowController is MainWindowController } }

    static func make(_ message: String, _ info: String = "", buttons: [String] = [String(localized: "OK", comment: "Button or title text")],
                     destructive: Bool = false, accessory: NSView? = nil, style: NSAlert.Style = .warning) -> NSAlert {
        let a = NSAlert()
        a.alertStyle = style
        a.messageText = message
        a.informativeText = info
        buttons.forEach { a.addButton(withTitle: $0) }
        if destructive, a.buttons.count > 1 {   // Cancel (last) is the default; Esc also cancels
            a.buttons.first?.hasDestructiveAction = true
            a.buttons.first?.keyEquivalent = ""
            a.buttons.last?.keyEquivalent = "\r"
        }
        a.accessoryView = accessory
        return a
    }

    /// Alert as a sheet on `window` (the main window when nil; app-modal when there is none).
    /// Returns the index of the clicked button (0 = first).
    @discardableResult
    static func ask(_ message: String, _ info: String = "", buttons: [String] = [String(localized: "OK", comment: "Button or title text")], destructive: Bool = false,
                    accessory: NSView? = nil, style: NSAlert.Style = .warning, on window: NSWindow?) async -> Int {
        let a = make(message, info, buttons: buttons, destructive: destructive, accessory: accessory, style: style)
        let first = NSApplication.ModalResponse.alertFirstButtonReturn.rawValue
        guard var target = window ?? mainWindow else { return a.runModal().rawValue - first }
        for _ in 0..<6 where target.attachedSheet != nil { try? await Task.sleep(for: .milliseconds(100)) }   // let a closing sheet go away
        while let s = target.attachedSheet { target = s }
        let r = await a.beginSheetModal(for: target)
        return r.rawValue - first
    }

    /// App-modal alert for places without a window to attach to (popovers, launch). Returns the clicked button's index.
    @discardableResult
    static func modal(_ message: String, _ info: String = "", buttons: [String] = [String(localized: "OK", comment: "Button or title text")],
                      destructive: Bool = false, style: NSAlert.Style = .warning) -> Int {
        make(message, info, buttons: buttons, destructive: destructive, style: style).runModal().rawValue - NSApplication.ModalResponse.alertFirstButtonReturn.rawValue
    }

    /// "`action` / Cancel" question; true when `action` was chosen.
    static func confirm(_ message: String, _ info: String = "", action: String, destructive: Bool = true, on window: NSWindow?) async -> Bool {
        await ask(message, info, buttons: [action, String(localized: "Cancel", comment: "Button title")], destructive: destructive, on: window) == 0
    }

    static func fail(_ title: String, _ error: Error, on window: NSWindow?) async {
        let info = [error.localizedDescription, (error as NSError).localizedRecoverySuggestion].compactMap { $0 }.joined(separator: "\n\n")
        let a = make(title, info, style: .critical)
        addGitOutput(of: error, to: a)
        guard var target = window ?? mainWindow else { a.runModal(); return }
        for _ in 0..<6 where target.attachedSheet != nil { try? await Task.sleep(for: .milliseconds(100)) }   // let a closing sheet go away
        while let s = target.attachedSheet { target = s }
        await a.beginSheetModal(for: target)
    }

    /// Shows an error without waiting for it: a sheet on `window`, app-modal when nil.
    /// The same error from several views at once (e.g. the repo folder is gone) shows one alert per window, not a stack.
    static func show(_ error: Error, on window: NSWindow?, then done: @escaping () -> Void = {}) {
        let a = NSAlert(error: error)
        addGitOutput(of: error, to: a)
        guard let window else { a.runModal(); done(); return }
        let key = "\(ObjectIdentifier(window).hashValue)|\(a.messageText)"
        guard showing.insert(key).inserted else { return }   // the alert already showing runs its own `done`
        a.beginSheetModal(for: window) { _ in showing.remove(key); done() }
    }
    private static var showing: Set<String> = []

    /// Adds git's original message as a collapsed "Git Output" disclosure, when the alert shows friendly text instead.
    private static func addGitOutput(of error: Error, to alert: NSAlert) {
        guard let output = (error as? GitError)?.gitOutput else { return }
        let scroll = NSTextView.scrollableTextView()
        let text = scroll.documentView as! NSTextView
        text.string = output
        text.font = .monospacedSystemFont(ofSize: NSFont.smallSystemFontSize, weight: .regular)
        text.isEditable = false
        scroll.borderType = .lineBorder
        scroll.heightAnchor.constraint(equalToConstant: 100).isActive = true
        scroll.isHidden = true
        let stack = NSStackView()
        let toggle = { [weak alert, weak stack] in
            scroll.isHidden.toggle()
            guard let stack else { return }
            stack.setFrameSize(NSSize(width: 280, height: stack.fittingSize.height))   // fixed width: fittingSize alone shrinks to the header
            alert?.layout()
        }
        let triangle = ClosureButton(title: "", run: toggle)
        triangle.bezelStyle = .disclosure
        triangle.setButtonType(.pushOnPushOff)
        let label = NSTextField(labelWithString: String(localized: "Git Output", comment: "Disclosure title in an error alert; shows git's original error message"))
        label.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        label.addGestureRecognizer(NSClickGestureRecognizer(target: triangle, action: #selector(NSButton.performClick(_:))))
        let header = NSStackView(views: [triangle, label]); header.spacing = 6
        stack.setViews([header, scroll], in: .leading)
        stack.orientation = .vertical; stack.alignment = .leading; stack.spacing = 8
        scroll.widthAnchor.constraint(equalToConstant: 280).isActive = true
        stack.setFrameSize(NSSize(width: 280, height: stack.fittingSize.height))
        alert.accessoryView = stack
    }

    /// Shows a message without waiting for it: a sheet on `window`, app-modal when nil.
    static func show(_ message: String, _ info: String = "", on window: NSWindow?) {
        let a = make(message, info)
        if let window { a.beginSheetModal(for: window) } else { a.runModal() }
    }

    /// Asks for one text value per placeholder in `fields`; nil when cancelled.
    static func prompt(_ title: String, _ info: String, fields: [String], action: String, on window: NSWindow?) async -> [String]? {
        let tfs = fields.map { p -> NSTextField in
            let t = NSTextField(string: ""); t.placeholderString = p
            t.widthAnchor.constraint(equalToConstant: 280).isActive = true
            return t
        }
        let stack = NSStackView(views: tfs); stack.orientation = .vertical; stack.spacing = 8
        stack.setFrameSize(stack.fittingSize)
        let a = make(title, info, buttons: [action, String(localized: "Cancel", comment: "Button title")], accessory: stack, style: .informational)
        a.window.initialFirstResponder = tfs.first
        let r = if let window { await a.beginSheetModal(for: window) } else { a.runModal() }
        return r == .alertFirstButtonReturn ? tfs.map(\.stringValue) : nil
    }
}

extension Error {
    /// The description, the recovery text, then git's own words (for inline error text, not alerts).
    var fullText: String { [localizedDescription, (self as NSError).localizedRecoverySuggestion, (self as? GitError)?.gitOutput].compactMap { $0 }.joined(separator: "\n\n") }
}

extension NSPasteboard {
    /// Replaces the general pasteboard's contents with `text`.
    static func copy(_ text: String) {
        general.clearContents()
        general.setString(text, forType: .string)
    }
}
