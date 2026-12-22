import AppKit

/// Built-in 3-way merge editor for one conflicted text file: Current | Base | Incoming of the selected conflict on top,
/// the editable result below. Each conflict is taken from one side, from both, or edited by hand; saving stages the file.
@MainActor final class MergeEditorViewController: NSViewController, NSTextViewDelegate {
    private let repo: Repo
    private let path: String
    private let currentName: String, incomingName: String
    private let conflicts: [(current: String, base: String, incoming: String)]
    private let initial: NSAttributedString
    private let onSaved: () -> Void
    private var selected = 0

    private let positionLabel = NSTextField(labelWithString: "")
    private let previous = NSButton(), next = NSButton()
    private let useCurrent = NSButton(), useIncoming = NSButton(), useBoth = NSButton()
    private let sides = (current: MergeEditorViewController.pane(tint: MergeBand.current.color), base: MergeEditorViewController.pane(tint: nil),
                         incoming: MergeEditorViewController.pane(tint: MergeBand.incoming.color))
    private let result = MergeEditorViewController.pane(tint: nil, result: true)
    private let statusIcon = NSImageView()
    private let statusLabel = NSTextField(labelWithString: "")
    private let save = NSButton()

    private static let font = NSFont.monospacedSystemFont(ofSize: 12, weight: .regular)
    private static let conflictKey = NSAttributedString.Key("Stemma.mergeConflict")   // Int: index into `conflicts`

    /// Opens the editor as a sheet on `window`; false when the file can't be merged here (one side deleted it, binary, not UTF-8).
    static func present(repo: Repo, path: String, oursIsCurrent: Bool, current: String, incoming: String, on window: NSWindow?, onSaved: @escaping () -> Void) async -> Bool {
        guard let text = try? await repo.git.branchMergeText(path: path, oursIsCurrent: oursIsCurrent) else { return false }
        let vc = MergeEditorViewController(repo: repo, path: path, segments: MergeDoc.parse(text), current: current, incoming: incoming, onSaved: onSaved)
        BranchUI.presentSheet(vc, resizable: true, on: window)
        return true
    }

    private init(repo: Repo, path: String, segments: [MergeDoc.Segment], current: String, incoming: String, onSaved: @escaping () -> Void) {
        self.repo = repo; self.path = path; currentName = current; incomingName = incoming; self.onSaved = onSaved
        var list: [(current: String, base: String, incoming: String)] = []
        let text = NSMutableAttributedString()
        for s in segments {
            switch s {
            case .text(let t): text.append(NSAttributedString(string: t, attributes: Self.attributes()))
            case .conflict(let c, let b, let i):
                text.append(Self.unresolvedBlock(list.count, current: c, incoming: i))
                list.append((c, b, i))
            }
        }
        conflicts = list
        initial = text
        super.init(nibName: nil, bundle: nil)
    }
    required init?(coder: NSCoder) { fatalError() }

    /// Attributes of result text: plain file text (`conflict` nil), or a line of conflict `conflict` drawn with `band`.
    private static func attributes(_ conflict: Int? = nil, _ band: MergeBand? = nil) -> [NSAttributedString.Key: Any] {
        let p = NSMutableParagraphStyle()
        p.firstLineHeadIndent = MergeBand.gutter; p.headIndent = MergeBand.gutter   // wrapped lines stay clear of the line numbers
        p.minimumLineHeight = 18; p.maximumLineHeight = 18
        var a: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: band == .marker ? NSColor.secondaryLabelColor : NSColor.labelColor,
                                                .paragraphStyle: p, .baselineOffset: 2]
        if let conflict { a[conflictKey] = conflict }
        if let band { a[.mergeBand] = band.rawValue }
        return a
    }

    /// An unresolved conflict in the result: the usual marker block (same text as `MergeDoc.markerBlock`), each part with its own band.
    private static func unresolvedBlock(_ i: Int, current: String, incoming: String) -> NSAttributedString {
        func line(_ s: String) -> String { s.isEmpty || s.utf8.last == 10 ? s : s + "\n" }
        let out = NSMutableAttributedString()
        for (text, band) in [(MergeDoc.currentMarker + "\n", MergeBand.marker), (line(current), .current), (MergeDoc.separator + "\n", .marker),
                             (line(incoming), .incoming), (MergeDoc.incomingMarker + "\n", .marker)] {
            out.append(NSAttributedString(string: text, attributes: attributes(i, band)))
        }
        return out
    }

    /// A bordered, scrolling code pane. Side panes are read-only and tinted like their band in the result; the result pane
    /// is editable and draws line numbers + full-width bands (`MergeLayoutManager`).
    private static func pane(tint: NSColor?, result: Bool = false) -> (box: NSView, text: NSTextView) {
        let storage = NSTextStorage(), layout: NSLayoutManager = result ? MergeLayoutManager() : NSLayoutManager()
        let container = NSTextContainer(size: NSSize(width: 0, height: CGFloat.greatestFiniteMagnitude))
        container.widthTracksTextView = true
        container.lineFragmentPadding = result ? 0 : 6   // the result's bands and numbers start at the pane's edge
        storage.addLayoutManager(layout)
        layout.addTextContainer(container)
        let tv = NSTextView(frame: .zero, textContainer: container)
        tv.isEditable = result
        tv.isRichText = false
        tv.allowsUndo = result
        tv.font = font
        tv.textColor = .labelColor
        tv.drawsBackground = tint != nil
        if let tint { tv.backgroundColor = tint }
        tv.textContainerInset = NSSize(width: 0, height: 6)
        tv.isAutomaticQuoteSubstitutionEnabled = false
        tv.isAutomaticDashSubstitutionEnabled = false
        tv.isAutomaticTextReplacementEnabled = false
        tv.isAutomaticSpellingCorrectionEnabled = false
        tv.isVerticallyResizable = true
        tv.isHorizontallyResizable = false
        tv.autoresizingMask = [.width]
        tv.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: .greatestFiniteMagnitude)
        let scroll = NSScrollView()
        scroll.documentView = tv
        scroll.hasVerticalScroller = true
        scroll.drawsBackground = false
        scroll.borderType = .noBorder
        return (ChangesFieldBox(content: scroll), tv)
    }

    override func loadView() {
        let title = NSTextField(labelWithString: String(localized: "Resolve “\((path as NSString).lastPathComponent)”", comment: "Merge editor title; file name"))
        title.font = .systemFont(ofSize: 15, weight: .bold)
        title.lineBreakMode = .byTruncatingMiddle
        let subtitle = NSTextField(labelWithString: path)
        subtitle.textColor = .secondaryLabelColor
        subtitle.lineBreakMode = .byTruncatingMiddle

        func configure(_ b: NSButton, _ title: String, symbol: String? = nil, _ action: Selector) {
            if let symbol {   // icon-only: the title goes to the tooltip and VoiceOver
                b.image = NSImage(systemSymbolName: symbol, accessibilityDescription: title)
                b.title = ""
                b.toolTip = title
                b.setAccessibilityLabel(title)
            } else { b.title = title }
            b.bezelStyle = .glass
            b.target = self
            b.action = action
        }
        configure(previous, String(localized: "Previous Conflict", comment: "Merge editor button"), symbol: "chevron.up", #selector(goPrevious))
        configure(next, String(localized: "Next Conflict", comment: "Merge editor button"), symbol: "chevron.down", #selector(goNext))
        configure(useCurrent, String(localized: "Use Current", comment: "User-visible text in branch, sync or conflict UI"), #selector(takeCurrent))
        configure(useIncoming, String(localized: "Use Incoming", comment: "User-visible text in branch, sync or conflict UI"), #selector(takeIncoming))
        configure(useBoth, String(localized: "Use Both", comment: "Merge editor button: keep the current lines followed by the incoming lines"), #selector(takeBoth))
        positionLabel.textColor = .secondaryLabelColor
        let navSpacer = NSView()
        navSpacer.setContentHuggingPriority(.init(1), for: .horizontal)
        let nav = NSStackView(views: [previous, next, positionLabel, navSpacer, useCurrent, useIncoming, useBoth])
        nav.spacing = 8

        func column(_ symbol: String, _ tint: NSColor, _ caption: String, _ pane: (box: NSView, text: NSTextView)) -> NSStackView {
            let label = BranchUI.iconLabel(symbol, caption, size: 12)
            (label.views.first as? NSImageView)?.contentTintColor = tint
            (label.views.last as? NSTextField)?.lineBreakMode = .byTruncatingMiddle
            label.views.last?.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            let s = NSStackView(views: [label, pane.box])
            s.orientation = .vertical
            s.alignment = .leading
            s.spacing = 6
            pane.box.widthAnchor.constraint(equalTo: s.widthAnchor).isActive = true
            return s
        }
        let top = NSStackView(views: [
            column("arrow.triangle.branch", .controlAccentColor, String(localized: "Current: \(currentName)", comment: "Merge editor pane caption; branch name"), sides.current),
            column("clock.arrow.circlepath", .secondaryLabelColor, String(localized: "Base", comment: "Merge editor pane caption: the common ancestor version"), sides.base),
            column("arrow.triangle.merge", .systemPurple, String(localized: "Incoming: \(incomingName)", comment: "Merge editor pane caption; branch or commit name"), sides.incoming),
        ])
        top.distribution = .fillEqually
        top.alignment = .top
        top.spacing = 8
        let bottom = column("doc.text", .secondaryLabelColor, String(localized: "Result", comment: "Merge editor pane caption: the merged file being edited"), result)

        statusIcon.symbolConfiguration = .init(pointSize: 13, weight: .regular)
        let cancel = NSButton(title: String(localized: "Cancel", comment: "Button or title text"), target: self, action: #selector(cancel))
        cancel.keyEquivalent = "\u{1b}"
        save.title = String(localized: "Save and Mark Resolved", comment: "Merge editor primary button")
        save.target = self
        save.action = #selector(saveResult)
        save.keyEquivalent = "\r"
        save.keyEquivalentModifierMask = .command   // plain Return types a newline in the result
        let footSpacer = NSView()
        footSpacer.setContentHuggingPriority(.init(1), for: .horizontal)
        let status = NSStackView(views: [statusIcon, statusLabel])
        status.spacing = 6
        let footer = NSStackView(views: [status, footSpacer, cancel, save])
        footer.spacing = 10

        let stack = NSStackView(views: [title, subtitle, nav, top, bottom, footer])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 12
        stack.setCustomSpacing(4, after: title)
        stack.setCustomSpacing(16, after: subtitle)
        stack.setCustomSpacing(20, after: bottom)
        stack.translatesAutoresizingMaskIntoConstraints = false
        let root = NSView()
        root.addSubview(stack)
        let width = root.widthAnchor.constraint(equalToConstant: 780), height = root.heightAnchor.constraint(equalToConstant: 460)
        width.priority = .init(999); height.priority = .init(999)
        NSLayoutConstraint.activate([
            width, height,
            root.widthAnchor.constraint(greaterThanOrEqualToConstant: 640), root.heightAnchor.constraint(greaterThanOrEqualToConstant: 400),
            stack.topAnchor.constraint(equalTo: root.topAnchor, constant: 20), stack.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -20),
            stack.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 20), stack.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -20),
            sides.current.box.heightAnchor.constraint(equalTo: sides.base.box.heightAnchor), sides.incoming.box.heightAnchor.constraint(equalTo: sides.base.box.heightAnchor),
            sides.base.box.heightAnchor.constraint(equalTo: result.box.heightAnchor, multiplier: 0.6),
        ])
        for v in [nav, top, bottom, footer] as [NSView] { v.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true }
        title.widthAnchor.constraint(lessThanOrEqualTo: stack.widthAnchor).isActive = true
        subtitle.widthAnchor.constraint(lessThanOrEqualTo: stack.widthAnchor).isActive = true

        result.text.textStorage?.setAttributedString(initial)
        result.text.typingAttributes = Self.attributes()
        result.text.delegate = self
        result.text.setAccessibilityIdentifier("merge.result")
        useCurrent.setAccessibilityIdentifier("merge.useCurrent")
        useIncoming.setAccessibilityIdentifier("merge.useIncoming")
        useBoth.setAccessibilityIdentifier("merge.useBoth")
        save.setAccessibilityIdentifier("merge.save")
        view = root
        select(0)
    }

    // MARK: Conflicts

    /// Where conflict `i` currently sits in the result (nil once its text has been deleted completely).
    private func range(of i: Int) -> NSRange? {
        guard let storage = result.text.textStorage else { return nil }
        var found: NSRange?
        storage.enumerateAttribute(Self.conflictKey, in: NSRange(location: 0, length: storage.length)) { v, r, _ in
            if v as? Int == i { found = found.map { NSUnionRange($0, r) } ?? r }
        }
        return found
    }

    private func isUnresolved(_ i: Int) -> Bool {
        guard let r = range(of: i) else { return false }
        return MergeDoc.unresolved(in: (result.text.string as NSString).substring(with: r)) > 0
    }

    private func select(_ i: Int) {
        guard conflicts.indices.contains(i) else { return refresh() }
        selected = i
        let c = conflicts[i]
        for (pane, text) in [(sides.current, c.current), (sides.base, c.base), (sides.incoming, c.incoming)] {
            pane.text.string = text
            pane.text.font = Self.font
            pane.text.textColor = .labelColor
        }
        if let r = range(of: i) {
            result.text.scrollRangeToVisible(r)
            result.text.showFindIndicator(for: r)
        }
        refresh()
    }

    private func refresh() {
        let left = MergeDoc.unresolved(in: result.text.string)
        positionLabel.stringValue = conflicts.isEmpty ? "" : String(localized: "Conflict \(selected + 1) of \(conflicts.count)", comment: "Merge editor position; current and total number of conflicts")
        previous.isEnabled = selected > 0
        next.isEnabled = selected < conflicts.count - 1
        let here = conflicts.indices.contains(selected) && range(of: selected) != nil
        for b in [useCurrent, useIncoming, useBoth] { b.isEnabled = here }
        statusIcon.image = NSImage(systemSymbolName: left == 0 ? "checkmark.circle.fill" : "exclamationmark.triangle.fill", accessibilityDescription: nil)
        statusIcon.contentTintColor = left == 0 ? .systemGreen : .systemOrange
        statusLabel.stringValue = left == 0 ? String(localized: "All conflicts resolved", comment: "Label text") : String(localized: "\(left) conflicts left", comment: "Merge editor status; number of unresolved conflicts")
        save.isEnabled = left == 0
    }

    /// Replaces conflict `selected` in the result with `text` (undoable), then moves on to the next unresolved conflict.
    private func take(_ text: String) {
        let tv = result.text
        guard let r = range(of: selected), tv.shouldChangeText(in: r, replacementString: text) else { return }
        tv.textStorage?.replaceCharacters(in: r, with: NSAttributedString(string: text, attributes: Self.attributes(selected, .resolved)))
        tv.didChangeText()
        let order = Array(conflicts.indices[(selected + 1)...]) + Array(conflicts.indices[..<selected])
        if let n = order.first(where: isUnresolved) { select(n) } else { select(selected) }
    }

    @objc private func takeCurrent() { take(conflicts[selected].current) }
    @objc private func takeIncoming() { take(conflicts[selected].incoming) }
    @objc private func takeBoth() {
        let c = conflicts[selected]
        take(c.current.isEmpty || c.current.utf8.last == 10 ? c.current + c.incoming : c.current + "\n" + c.incoming)
    }
    @objc private func goPrevious() { select(selected - 1) }
    @objc private func goNext() { select(selected + 1) }

    func textDidChange(_ notification: Notification) { refresh() }

    // MARK: Finish

    @objc private func cancel() { endSheet() }

    @objc private func saveResult() {
        let text = result.text.string
        save.isEnabled = false
        Task {
            do {
                // Not atomic: an atomic write replaces the file and would drop its permissions (e.g. the executable bit).
                try Data(text.utf8).write(to: repo.url.appendingPathComponent(path))
                try await repo.git.run("add", "--", path)
                endSheet()
                repo.notifyChanged()
                onSaved()
            } catch {
                save.isEnabled = true
                await Alerts.fail(String(localized: "Couldn't resolve \(path)", comment: "Alert text"), error, on: view.window)
            }
        }
    }
}

/// How a line of the result is painted. Colours follow the pane captions: current blue, incoming purple.
nonisolated enum MergeBand: Int {
    case marker, current, incoming, resolved

    /// Left margin of the result text, where `MergeLayoutManager` draws the line numbers.
    static let gutter: CGFloat = 44

    var color: NSColor {
        switch self {
        case .marker: .quaternarySystemFill
        case .current: .systemBlue.withAlphaComponent(0.13)
        case .incoming: .systemPurple.withAlphaComponent(0.13)
        case .resolved: .systemGreen.withAlphaComponent(0.13)
        }
    }
}

nonisolated extension NSAttributedString.Key {
    static let mergeBand = NSAttributedString.Key("Stemma.mergeBand")   // MergeBand raw value
}

/// Result pane: full-width line bands (like DiffView) and a line-number gutter in the text's left indent.
nonisolated private final class MergeLayoutManager: NSLayoutManager {
    override func drawBackground(forGlyphRange glyphsToShow: NSRange, at origin: NSPoint) {
        super.drawBackground(forGlyphRange: glyphsToShow, at: origin)
        guard let storage = textStorage, glyphsToShow.length > 0 else { return }
        let tv = firstTextView
        let width = MainActor.assumeIsolated { tv?.bounds.width ?? 0 }   // AppKit draws on the main thread
        let text = storage.string as NSString
        let first = characterIndexForGlyph(at: glyphsToShow.location)
        // ponytail: counts the newlines above the visible part on every draw (O(file size)); cache line starts if huge files get slow.
        var number = text.substring(to: first).utf8.reduce(1) { $1 == 10 ? $0 + 1 : $0 }
        let attrs: [NSAttributedString.Key: Any] = [.font: NSFont.monospacedDigitSystemFont(ofSize: 10, weight: .regular), .foregroundColor: NSColor.tertiaryLabelColor]
        enumerateLineFragments(forGlyphRange: glyphsToShow) { rect, _, _, glyphRange, _ in
            let charIndex = self.characterIndexForGlyph(at: glyphRange.location)
            guard charIndex < storage.length else { return }
            let band = NSRect(x: 0, y: rect.minY + origin.y, width: max(width, rect.maxX), height: rect.height)
            if let raw = storage.attribute(.mergeBand, at: charIndex, effectiveRange: nil) as? Int, let kind = MergeBand(rawValue: raw) {
                kind.color.setFill()
                band.fill(using: .sourceOver)
            }
            guard charIndex == 0 || text.character(at: charIndex - 1) == 10 else { return }   // wrapped continuation: no number
            let label = "\(number)" as NSString, size = label.size(withAttributes: attrs)
            label.draw(at: NSPoint(x: MergeBand.gutter - 10 - size.width, y: band.midY - size.height / 2), withAttributes: attrs)
            number += 1
        }
    }
}
