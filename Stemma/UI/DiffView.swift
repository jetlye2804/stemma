import AppKit

/// Which changed lines (`+`/`-`, numbered in diff order) of a single-file diff are included in the next commit.
nonisolated struct DiffLineSelection: Equatable, Sendable {
    var changeCount: Int
    var unselected: Set<Int> = []
    /// Groups of changes that can only be ticked together (see `FilePatch.ties`).
    var ties: [[Int]] = []
}

/// Unified diff viewer (Changes, History, PR preview). Feed it `git diff` / `git show` output.
/// Read-only by default; `show(diff:selection:)` turns on the commit-selection ticks in the gutter (Changes tab only).
final class DiffView: NSScrollView {
    static let largeDiffLines = 50_000
    fileprivate static let showAnywayLink = "stemma-diff:show-anyway"
    fileprivate var pendingLargeDiff: (() -> Void)?
    private let textView: DiffTextView
    private let layout = DiffLayoutManager()
    // Syntax highlighting: plain text renders first, the colour spans are applied in place afterwards.
    private var jobs: [DiffFileJob] = []
    private var highlightTask: Task<Void, Never>?
    private var generation = 0
    private let codeFont = NSFont.monospacedSystemFont(ofSize: 12, weight: .regular)

    // Interactive line selection (opt-in).
    private struct SelRow { var isHunk: Bool; var change: Int; var end: Int }   // hunk: change ..< end; line: change
    private var selRows: [SelRow] = []
    private var rowIndex: [Int: Int] = [:]          // character location of a row -> index in selRows
    private var drag: (start: Int, select: Bool, base: Set<Int>)?
    private static let stripWidth: CGFloat = 24
    /// nil = read-only rendering.
    private(set) var lineSelection: DiffLineSelection? { didSet { refreshTicks() } }
    var onSelectionChange: ((DiffLineSelection) -> Void)?
    /// Set a handler and `canDiscardLines` to offer "Discard Selected Lines…" in the context menu.
    var onDiscardSelected: ((DiffLineSelection) -> Void)?
    var canDiscardLines = false

    /// Replaces the selection (e.g. after the file checkbox changed); no `onSelectionChange` callback.
    func setLineSelection(_ s: DiffLineSelection) { if lineSelection != nil { lineSelection = s } }

    override init(frame: NSRect) {
        let storage = NSTextStorage()
        let container = NSTextContainer(size: NSSize(width: CGFloat.greatestFiniteMagnitude, height: .greatestFiniteMagnitude))
        container.widthTracksTextView = true   // soft-wrap long lines (GitHub Desktop style) instead of clipping
        storage.addLayoutManager(layout)
        layout.addTextContainer(container)
        textView = DiffTextView(frame: .zero, textContainer: container)
        super.init(frame: frame)
        textView.owner = self
        textView.setAccessibilityIdentifier("diff.text")
        textView.isEditable = false
        textView.isSelectable = true
        textView.isRichText = false
        textView.drawsBackground = true
        textView.backgroundColor = .textBackgroundColor
        textView.textContainerInset = NSSize(width: 8, height: 12)
        container.lineFragmentPadding = 8
        textView.isHorizontallyResizable = false
        textView.isVerticallyResizable = true
        textView.autoresizingMask = [.width]
        textView.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: .greatestFiniteMagnitude)
        layout.allowsNonContiguousLayout = true
        documentView = textView
        // With wrapping the text view must start at the visible width (autoresizing keeps it in sync afterwards);
        // a zero-width text view would lay text out into nothing.
        textView.frame = NSRect(origin: .zero, size: contentSize)
        textView.minSize = NSSize(width: 0, height: contentSize.height)
        hasVerticalScroller = true
        hasHorizontalScroller = false
        autohidesScrollers = true
        borderType = .noBorder
        contentView.postsBoundsChangedNotifications = true
        NotificationCenter.default.addObserver(self, selector: #selector(scrolled), name: NSView.boundsDidChangeNotification, object: contentView)
    }

    @objc private func scrolled() { if lineSelection != nil { textView.window?.invalidateCursorRects(for: textView) } }

    required init?(coder: NSCoder) { fatalError() }

    /// Shows unified diff text. Empty string shows `emptyMessage`.
    /// Layout (GitHub style): `old# │ new# │ ± code`, with git's 4-line file header collapsed into one bold path line.
    /// The gutter is part of the text but tagged `.diffGutter`, so copying / dragging a selection leaves it out.
    func show(diff: String, emptyMessage: String = String(localized: "No changes", comment: "Diff placeholder when there is nothing to show"),
              selection: DiffLineSelection? = nil, force: Bool = false) {
        guard !diff.isEmpty else { return show(message: emptyMessage) }
        // Huge diffs (e.g. a whole PR with thousands of files) take seconds to lay out and highlight on the main thread:
        // ask first, GitHub Desktop style. ponytail: line-count threshold, not a measured time budget.
        let lineCount = diff.utf8.reduce(1) { $1 == 10 ? $0 + 1 : $0 }
        if !force && lineCount > Self.largeDiffLines {
            pendingLargeDiff = { [weak self] in self?.show(diff: diff, emptyMessage: emptyMessage, selection: selection, force: true) }
            let body = NSFont.systemFont(ofSize: 13)
            let s = NSMutableAttributedString(string: String(localized: "This diff is too large to show right away (\(lineCount.formatted()) lines).", comment: "Diff placeholder for a very large diff; line count") + "\n",
                                              attributes: [.font: body, .foregroundColor: NSColor.secondaryLabelColor])
            s.append(NSAttributedString(string: String(localized: "Show Anyway", comment: "Link: render a very large diff"),
                                        attributes: [.font: body, .link: Self.showAnywayLink]))
            setInteractive(false)
            return setContent(s)
        }
        pendingLargeDiff = nil
        setInteractive(selection != nil)
        var rows: [SelRow] = [], rowLocs: [Int] = [], nextChange = 0, curHunk = -1   // curHunk: index in rows of the latest hunk header (was an O(n²) lastIndex scan)
        let code = codeFont
        let title = NSFont.systemFont(ofSize: 12, weight: .semibold)
        // Fixed line boxes + baseline offset keep text vertically centred in its band
        // (lineHeightMultiple puts all the extra space on one side of the glyphs).
        // Wrapped continuation lines start at the code column so the gutter stays clean.
        var codeIndent: CGFloat = 0
        func style(height: CGFloat, spacingBefore: CGFloat = 0, indent: Bool = true) -> NSParagraphStyle {
            let p = NSMutableParagraphStyle()
            p.minimumLineHeight = height
            p.maximumLineHeight = height
            p.paragraphSpacingBefore = spacingBefore
            if indent { p.headIndent = codeIndent }
            return p
        }
        func centreOffset(_ f: NSFont, in height: CGFloat) -> CGFloat { (height - (f.ascender - f.descender)) / 2 }
        let codeHeight: CGFloat = 22, headerHeight: CGFloat = 30
        let codeOffset = centreOffset(code, in: codeHeight), hunkOffset = centreOffset(code, in: codeHeight + 4)
        let lines = diff.components(separatedBy: "\n")

        // number column width = digits of the largest line number in any hunk (min 3)
        var maxLine = 0
        for l in lines where l.hasPrefix("@@") {
            let nums = l.split(separator: " ").dropFirst().prefix(2).compactMap { part -> Int? in
                let f = part.dropFirst().split(separator: ","); return (Int(f.first ?? "") ?? 0) + (f.count > 1 ? Int(f[1]) ?? 0 : 1)
            }
            maxLine = max(maxLine, nums.max() ?? 0)
        }
        let n = max(3, String(maxLine).count)
        layout.numberChars = n
        layout.charWidth = ("0" as NSString).size(withAttributes: [.font: code]).width
        layout.originX = textView.textContainerInset.width + (textView.textContainer?.lineFragmentPadding ?? 0)
        func pad(_ v: Int?) -> String { let t = v.map(String.init) ?? ""; return String(repeating: " ", count: n - t.count) + t }
        codeIndent = CGFloat(2 * n + 7) * layout.charWidth   // "old  new  ±  " prefix width
        let codeStyle = style(height: codeHeight), hunkStyle = style(height: codeHeight + 4, spacingBefore: 4)

        let out = NSMutableAttributedString()
        var fileTitle: String?, fileNote = ""
        var oldNo = 0, newNo = 0
        var jobs: [DiffFileJob] = [], job: DiffFileJob?, hunk: [DiffCodeLine] = []
        func flushJob() {
            if !hunk.isEmpty { job?.hunks.append(hunk) }
            if let j = job, !j.hunks.isEmpty { jobs.append(j) }
            job = nil; hunk = []
        }
        func flushTitle() {
            guard let t = fileTitle else { return }
            out.append(NSAttributedString(string: t + (fileNote.isEmpty ? "" : "  ·  " + fileNote) + "\n", attributes: [
                .font: title, .foregroundColor: NSColor.labelColor, .diffLineKind: DiffLineKind.fileHeader.rawValue,
                .paragraphStyle: style(height: headerHeight, spacingBefore: out.length == 0 ? 0 : 20, indent: false),
                .baselineOffset: centreOffset(title, in: headerHeight),
            ]))
            fileTitle = nil; fileNote = ""
        }
        for (i, line) in lines.enumerated() {
            if i == lines.count - 1 && line.isEmpty { break }   // trailing newline
            if line.hasPrefix("diff --git ") {
                flushTitle()
                flushJob()
                fileTitle = line.components(separatedBy: " b/").last ?? line
                job = DiffFileJob(path: fileTitle ?? "")
                continue
            }
            if fileTitle != nil {   // still inside the header block
                if line.hasPrefix("new file") { fileNote = String(localized: "new file", comment: "Diff file header note"); continue }
                if line.hasPrefix("deleted file") { fileNote = String(localized: "deleted", comment: "Diff file header note"); continue }
                if line.hasPrefix("rename from ") { fileNote = String(localized: "renamed from \(String(line.dropFirst(12)))", comment: "Diff file header note; previous file path"); continue }
                if line.hasPrefix("Binary files") { fileNote = String(localized: "binary", comment: "Diff file header note"); continue }
                if line.hasPrefix("index ") || line.hasPrefix("--- ") || line.hasPrefix("+++ ")
                    || line.hasPrefix("similarity") || line.hasPrefix("rename to") || line.hasPrefix("old mode")
                    || line.hasPrefix("new mode") { continue }
                flushTitle()
            }
            let kind: DiffLineKind
            var gutter: String, marker = " ", body = line
            let rowLoc = out.length
            if line.hasPrefix("@@") {
                kind = .hunk
                rows.append(SelRow(isHunk: true, change: nextChange, end: nextChange)); rowLocs.append(rowLoc); curHunk = rows.count - 1
                if !hunk.isEmpty { job?.hunks.append(hunk); hunk = [] }
                if let start = Self.hunkStart(line) { oldNo = start.old; newNo = start.new }
                gutter = pad(nil) + "  " + pad(nil) + "  "
            } else if line.hasPrefix("\\") {   // "\ No newline at end of file"
                kind = .context
                gutter = pad(nil) + "  " + pad(nil) + "  "
            } else {
                switch line.first {
                case "+": kind = .added; gutter = pad(nil) + "  " + pad(newNo) + "  "; newNo += 1
                case "-": kind = .removed; gutter = pad(oldNo) + "  " + pad(nil) + "  "; oldNo += 1
                default: kind = .context; gutter = pad(oldNo) + "  " + pad(newNo) + "  "; oldNo += 1; newNo += 1
                }
                marker = line.first.map { $0 == "+" || $0 == "-" ? String($0) : " " } ?? " "
                body = String(line.dropFirst())
                if kind != .context {
                    rows.append(SelRow(isHunk: false, change: nextChange, end: nextChange + 1)); rowLocs.append(rowLoc)
                    nextChange += 1
                    if curHunk >= 0 { rows[curHunk].end = nextChange }
                }
            }
            let row = NSMutableAttributedString(string: gutter, attributes: [
                .font: code, .foregroundColor: kind == .context ? NSColor.tertiaryLabelColor : NSColor.secondaryLabelColor])
            row.append(NSAttributedString(string: marker + "  ", attributes: [
                .font: code, .foregroundColor: kind == .added ? NSColor.systemGreen : kind == .removed ? NSColor.systemRed : NSColor.labelColor]))
            row.addAttribute(.diffGutter, value: true, range: NSRange(location: 0, length: row.length))
            if job != nil, !line.hasPrefix("@@"), !line.hasPrefix("\\") {
                hunk.append(DiffCodeLine(kind: kind == .added ? .added : kind == .removed ? .removed : .context, text: body,
                                         loc: out.length + row.length))
                job?.bytes += body.utf8.count
            }
            row.append(NSAttributedString(string: body + "\n", attributes: [
                .font: code, .foregroundColor: kind == .hunk || line.hasPrefix("\\") ? NSColor.secondaryLabelColor : NSColor.labelColor]))
            row.addAttributes([.diffLineKind: kind.rawValue, .paragraphStyle: kind == .hunk ? hunkStyle : codeStyle,
                               .baselineOffset: kind == .hunk ? hunkOffset : codeOffset],
                              range: NSRange(location: 0, length: row.length))
            out.append(row)
        }
        flushTitle()
        flushJob()
        setContent(out)
        self.jobs = jobs
        if let selection, selection.changeCount == nextChange {
            selRows = rows
            rowIndex = Dictionary(uniqueKeysWithValues: zip(rowLocs, rows.indices))
            lineSelection = selection
        } else { setInteractive(false) }
        highlight()
    }

    // MARK: Line selection

    private func setInteractive(_ on: Bool) {
        let width = 8 + (on ? Self.stripWidth : 0)
        if textView.textContainerInset.width != width { textView.textContainerInset = NSSize(width: width, height: 12) }
        if !on { selRows = []; rowIndex = [:]; drag = nil; lineSelection = nil }
        textView.window?.invalidateCursorRects(for: textView)
    }

    private func refreshTicks() {
        var ticks: [Int: DiffLayoutManager.Tick] = [:]
        if let sel = lineSelection {
            for (loc, i) in rowIndex {
                let r = selRows[i]
                if r.isHunk {
                    let n = r.end - r.change
                    guard n > 0 else { continue }
                    let off = (r.change ..< r.end).filter { sel.unselected.contains($0) }.count
                    ticks[loc] = off == 0 ? .on : off == n ? .off : .mixed
                } else { ticks[loc] = sel.unselected.contains(r.change) ? .off : .on }
            }
        }
        layout.ticks = ticks
        layout.tickX = 8 + Self.stripWidth / 2
        textView.needsDisplay = true
    }

    /// Row under a point (text view coordinates). `stripOnly`: only inside the tick column, on the first fragment of a wrapped line.
    private func row(at p: NSPoint, stripOnly: Bool) -> Int? {
        guard !selRows.isEmpty, let container = textView.textContainer else { return nil }
        if stripOnly && p.x > layout.originX - 4 { return nil }
        let o = textView.textContainerOrigin
        let gi = layout.glyphIndex(for: NSPoint(x: p.x - o.x, y: p.y - o.y), in: container)
        let ci = layout.characterIndexForGlyph(at: gi)
        let start = (textView.string as NSString).paragraphRange(for: NSRange(location: ci, length: 0)).location
        guard let idx = rowIndex[start] else { return nil }
        if stripOnly {
            let first = layout.lineFragmentRect(forGlyphAt: layout.glyphIndexForCharacter(at: start), effectiveRange: nil)
            if layout.lineFragmentRect(forGlyphAt: gi, effectiveRange: nil).minY != first.minY { return nil }
        }
        return idx
    }

    fileprivate func gutterMouseDown(_ e: NSEvent) -> Bool {
        guard let sel = lineSelection, let i = row(at: textView.convert(e.locationInWindow, from: nil), stripOnly: true) else { return false }
        let r = selRows[i]
        var next = sel
        let select: Bool
        if r.isHunk {
            guard r.end > r.change else { return true }
            select = (r.change ..< r.end).contains { sel.unselected.contains($0) }   // anything off -> select all, else deselect all
            for c in r.change ..< r.end { if select { next.unselected.remove(c) } else { next.unselected.insert(c) } }
            commit(next, select: select)
            return true
        } else {
            select = sel.unselected.contains(r.change)
            if select { next.unselected.remove(r.change) } else { next.unselected.insert(r.change) }
            drag = (i, select, sel.unselected)
        }
        commit(next, select: select)
        return true
    }

    fileprivate func gutterMouseDragged(_ e: NSEvent) {
        guard let d = drag, var sel = lineSelection,
              let j = row(at: textView.convert(e.locationInWindow, from: nil), stripOnly: false) else { return }
        textView.autoscroll(with: e)
        sel.unselected = d.base
        for k in min(d.start, j) ... max(d.start, j) where !selRows[k].isHunk {
            if d.select { sel.unselected.remove(selRows[k].change) } else { sel.unselected.insert(selRows[k].change) }
        }
        commit(sel, select: d.select)
    }

    fileprivate func drawStrip(in dirty: NSRect, of tv: NSTextView) {
        guard lineSelection != nil, let container = tv.textContainer else { return }
        let o = tv.textContainerOrigin
        layout.drawStrip(forGlyphRange: layout.glyphRange(forBoundingRect: NSRect(x: 0, y: dirty.minY - o.y, width: container.size.width, height: dirty.height), in: container), origin: o)
    }

    #if DEBUG
    var debugState: String { "frame=\(frame) doc=\(documentView?.frame ?? .zero) hidden=\(isHiddenOrHasHiddenAncestor) chars=\(textView.textStorage?.length ?? 0) jobs=\(jobs.count) highlighting=\(highlightTask.map { !$0.isCancelled } ?? false)" }
    /// Snapshot/test runs: replays synthetic gutter mouse events, e.g. "c2,c3,d7-8" (click row 2, click row 3, drag row 7 to 8;
    /// rows are numbered over hunk headers and +/- lines in order). Goes through the real hit-testing.
    func debugSimulate(_ spec: String) {
        let o = textView.textContainerOrigin
        func point(_ row: Int) -> NSPoint {
            let loc = rowIndex.first { $0.value == row }?.key ?? 0
            let r = layout.lineFragmentRect(forGlyphAt: layout.glyphIndexForCharacter(at: loc), effectiveRange: nil)
            return NSPoint(x: layout.tickX, y: r.maxY - 11 + o.y)   // inside the tick column
        }
        func event(_ type: NSEvent.EventType, _ p: NSPoint) -> NSEvent {
            NSEvent.mouseEvent(with: type, location: textView.convert(p, to: nil), modifierFlags: [], timestamp: 0,
                               windowNumber: window?.windowNumber ?? 0, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
        }
        for step in spec.split(separator: ",") {
            let nums = step.dropFirst().split(separator: "-").compactMap { Int($0) }
            guard let a = nums.first else { continue }
            textView.mouseDown(with: event(.leftMouseDown, point(a)))
            if step.hasPrefix("d"), let b = nums.last { textView.mouseDragged(with: event(.leftMouseDragged, point(b))) }
            textView.mouseUp(with: event(.leftMouseUp, point(nums.last ?? a)))
        }
        FileHandle.standardError.write(Data("SIM unselected=\(lineSelection?.unselected.sorted() ?? [])\n".utf8))
    }
    #endif

    fileprivate func gutterMouseUp() { drag = nil }
    fileprivate var isDragging: Bool { drag != nil }

    private func commit(_ s: DiffLineSelection, select: Bool) {
        var s = s
        for g in s.ties where g.contains(where: s.unselected.contains) && !g.allSatisfy(s.unselected.contains) {   // tied lines move together
            if select { s.unselected.subtract(g) } else { s.unselected.formUnion(g) }
        }
        guard s != lineSelection else { return }
        lineSelection = s
        onSelectionChange?(s)
    }

    fileprivate func addTickCursorRects(to tv: NSTextView) {
        guard !selRows.isEmpty, let container = tv.textContainer else { return }
        let o = tv.textContainerOrigin
        let visible = tv.visibleRect.offsetBy(dx: -o.x, dy: -o.y)
        let tied = Set((lineSelection?.ties ?? []).flatMap { $0 })
        tv.removeAllToolTips()
        layout.enumerateLineFragments(forGlyphRange: layout.glyphRange(forBoundingRect: visible, in: container)) { rect, _, _, glyphRange, _ in
            let ci = self.layout.characterIndexForGlyph(at: glyphRange.location)
            guard self.rowIndex[ci] != nil else { return }
            let r = NSRect(x: 0, y: rect.minY + o.y, width: self.layout.originX - 4, height: rect.height)
            tv.addCursorRect(r, cursor: .pointingHand)
            if let i = self.rowIndex[ci], !self.selRows[i].isHunk, tied.contains(self.selRows[i].change) { tv.addToolTip(r, owner: tv, userData: nil) }
        }
    }

    fileprivate func discardMenuItem(action: Selector) -> NSMenuItem? {
        guard let sel = lineSelection, onDiscardSelected != nil, canDiscardLines, sel.unselected.count < sel.changeCount else { return nil }
        return NSMenuItem(title: String(localized: "Discard Selected Lines…", comment: "Diff context menu item; discards the lines ticked for commit"), action: action, keyEquivalent: "")
    }

    fileprivate func discardSelected() { if let s = lineSelection { onDiscardSelected?(s) } }

    // MARK: Syntax highlighting

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        highlight()
    }

    /// Tokenizes every file of the current diff on a background task and recolours code in place.
    /// A generation token (bumped by `setContent`) drops results for a diff that is no longer shown.
    private func highlight() {
        highlightTask?.cancel()
        guard !jobs.isEmpty, documentView === textView else { return }
        let dark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        let jobs = jobs, gen = generation
        highlightTask = Task.detached(priority: .userInitiated) { [weak self] in
            for job in jobs {
                let spans = DiffHighlighter.spans(for: job, dark: dark)
                if Task.isCancelled { return }
                // Chunked so a huge file (hundreds of thousands of spans) never blocks the main thread for seconds.
                for start in stride(from: 0, to: spans.count, by: 2_000) {
                    if Task.isCancelled { return }
                    let chunk = spans[start ..< min(start + 2_000, spans.count)]
                    await MainActor.run { self?.apply(chunk, generation: gen, dark: dark) }
                }
            }
        }
    }

    private func apply(_ spans: ArraySlice<DiffSpan>, generation gen: Int, dark: Bool) {
        guard gen == generation, let storage = textView.textStorage else { return }
        func font(_ bold: Bool, _ italic: Bool) -> NSFont {
            var t: NSFontDescriptor.SymbolicTraits = []
            if bold { t.insert(.bold) }
            if italic { t.insert(.italic) }
            return t.isEmpty ? codeFont : NSFont(descriptor: codeFont.fontDescriptor.withSymbolicTraits(t), size: codeFont.pointSize) ?? codeFont
        }
        let fonts = [font(false, false), font(true, false), font(false, true), font(true, true)]
        var colors: [UInt32: NSColor] = [:]
        // Colours are layout-manager temporary attributes: display-only, so recolouring a big diff never invalidates
        // layout (storage edits did, which made scrolling stutter while highlighting ran). Only bold/italic touch the storage.
        // Temporary attributes are set outside any storage edit transaction (layout-manager state must not change mid-edit).
        var styled: [DiffSpan] = []
        for s in spans where NSMaxRange(s.range) <= storage.length {
            let color = s.rgba.map { rgba in colors[rgba] ?? { let c = NSColor(srgbRed: CGFloat(rgba >> 24) / 255, green: CGFloat(rgba >> 16 & 0xFF) / 255,
                                              blue: CGFloat(rgba >> 8 & 0xFF) / 255, alpha: CGFloat(rgba & 0xFF) / 255); colors[rgba] = c; return c }() } ?? .labelColor
            layout.addTemporaryAttribute(.foregroundColor, value: color, forCharacterRange: s.range)
            if s.bold || s.italic { styled.append(s) }
        }
        guard !styled.isEmpty else { return }
        storage.beginEditing()
        for s in styled { storage.addAttribute(.font, value: fonts[(s.bold ? 1 : 0) + (s.italic ? 2 : 0)], range: s.range) }
        storage.endEditing()
    }

    /// "@@ -195,10 +195,7 @@ …" -> (195, 195)
    nonisolated static func hunkStart(_ line: String) -> (old: Int, new: Int)? {
        let parts = line.split(separator: " ")
        guard parts.count >= 3,
              let o = Int(parts[1].dropFirst().split(separator: ",").first ?? ""),
              let n = Int(parts[2].dropFirst().split(separator: ",").first ?? "") else { return nil }
        return (o, n)
    }

    func show(message: String) {
        setInteractive(false)
        setContent(NSAttributedString(string: message, attributes: [
            .font: NSFont.systemFont(ofSize: 13), .foregroundColor: NSColor.secondaryLabelColor,
        ]))
    }

    private func setContent(_ s: NSAttributedString) {
        highlightTask?.cancel()
        generation += 1
        jobs = []
        if documentView !== textView { documentView = textView }
        layout.removeTemporaryAttribute(.foregroundColor, forCharacterRange: NSRange(location: 0, length: textView.textStorage?.length ?? 0))
        textView.textStorage?.setAttributedString(s)
        scrollToTop()
    }

    /// Top of the content *below* the toolbar: scrolling to (0,0) ignores the automatic top inset under the
    /// glass toolbar and would park the first lines behind it.
    func scrollToTop() {
        contentView.scroll(to: NSPoint(x: 0, y: -contentInsets.top))
        reflectScrolledClipView(contentView)
    }

    // MARK: Images

    static let imageExtensions: Set<String> = ["png", "jpg", "jpeg", "gif", "webp", "heic", "heif", "tif", "tiff", "bmp", "ico", "icns", "svg", "pdf"]
    static func isImage(_ path: String) -> Bool { imageExtensions.contains((path as NSString).pathExtension.lowercased()) }

    /// GitHub-style image comparison: Before | After on a checkerboard with pixel size and file size.
    /// Pass nil for a side that doesn't exist (added / deleted file).
    func show(imageBefore before: Data?, after: Data?) {
        func panel(_ title: String, _ data: Data?, tint: NSColor) -> NSView? {
            guard let data else { return nil }
            guard let image = NSImage(data: data) else {
                let l = NSTextField(labelWithString: String(localized: "\(title): not a previewable image", comment: "Image diff panel; title is Before/After/Added/Deleted")); l.textColor = .secondaryLabelColor; return l
            }
            let px = image.representations.first.map { NSSize(width: $0.pixelsWide, height: $0.pixelsHigh) } ?? image.size
            let dims = px.width > 0 ? "\(Int(px.width)) × \(Int(px.height))" : String(localized: "\(Int(image.size.width)) × \(Int(image.size.height)) pt", comment: "Image size in points")
            let header = NSStackView(views: [
                { let t = NSTextField(labelWithString: title); t.font = .systemFont(ofSize: 12, weight: .semibold); t.textColor = tint; return t }(),
                { let t = NSTextField(labelWithString: "\(dims)  ·  \(ByteCountFormatter.string(fromByteCount: Int64(data.count), countStyle: .file))")
                  t.font = .systemFont(ofSize: 11); t.textColor = .secondaryLabelColor; return t }(),
            ])
            header.spacing = 8
            let well = CheckerboardView()
            let iv = NSImageView(image: image)
            iv.imageScaling = .scaleProportionallyUpOrDown
            iv.translatesAutoresizingMaskIntoConstraints = false
            well.addSubview(iv)
            // show at natural size, but at least 64pt and at most 360pt on the long edge
            let longEdge = max(image.size.width, image.size.height, 1)
            let scale = min(max(64 / longEdge, 1), 360 / longEdge)
            let size = NSSize(width: image.size.width * scale, height: image.size.height * scale)
            NSLayoutConstraint.activate([
                iv.widthAnchor.constraint(equalToConstant: size.width), iv.heightAnchor.constraint(equalToConstant: size.height),
                iv.centerXAnchor.constraint(equalTo: well.centerXAnchor), iv.centerYAnchor.constraint(equalTo: well.centerYAnchor),
                well.widthAnchor.constraint(equalToConstant: max(size.width + 32, 160)),
                well.heightAnchor.constraint(equalToConstant: size.height + 32),
            ])
            let col = NSStackView(views: [header, well])
            col.orientation = .vertical
            col.alignment = .leading
            col.spacing = 8
            return col
        }
        let panels = [panel(after == nil ? String(localized: "Deleted", comment: "Image diff panel title") : String(localized: "Before", comment: "Image diff panel title"), before, tint: .systemRed),
                      panel(before == nil ? String(localized: "Added", comment: "Image diff panel title") : String(localized: "After", comment: "Image diff panel title"), after, tint: .systemGreen)].compactMap { $0 }
        guard !panels.isEmpty else { return show(message: String(localized: "Image not available", comment: "Diff placeholder message")) }
        let row = NSStackView(views: panels)
        row.alignment = .top
        row.spacing = 24
        let container = FlippedView()
        row.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(row)
        NSLayoutConstraint.activate([
            row.topAnchor.constraint(equalTo: container.topAnchor, constant: 20),
            row.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: 20),
        ])
        container.frame = NSRect(origin: .zero, size: NSSize(width: row.fittingSize.width + 40, height: row.fittingSize.height + 40))
        setInteractive(false)
        highlightTask?.cancel()
        generation += 1
        jobs = []
        documentView = container
        scrollToTop()
    }
}

private final class FlippedView: NSView { override var isFlipped: Bool { true } }

/// Text view that routes gutter clicks to the owning DiffView (line selection) and adds the discard menu item.
private final class DiffTextView: NSTextView, NSViewToolTipOwner {
    weak var owner: DiffView?
    func view(_ view: NSView, stringForToolTip tag: NSView.ToolTipTag, point: NSPoint, userData data: UnsafeMutableRawPointer?) -> String {
        String(localized: "This line has no trailing newline, so it is selected together with the lines added after it.", comment: "Tooltip on diff selection ticks that are tied together")
    }
    override func mouseDown(with event: NSEvent) { if owner?.gutterMouseDown(event) != true { super.mouseDown(with: event) } }
    override func clicked(onLink link: Any, at charIndex: Int) {
        if link as? String == DiffView.showAnywayLink { owner?.pendingLargeDiff?() } else { super.clicked(onLink: link, at: charIndex) }
    }
    override func mouseDragged(with event: NSEvent) {
        if owner?.isDragging == true { owner?.gutterMouseDragged(event) } else { super.mouseDragged(with: event) }
    }
    override func mouseUp(with event: NSEvent) {
        if owner?.isDragging == true { owner?.gutterMouseUp() } else { super.mouseUp(with: event) }
    }
    override func resetCursorRects() { super.resetCursorRects(); owner?.addTickCursorRects(to: self) }
    /// Copy and drag both come through here: plain code only, without line numbers and +/- markers.
    override func writeSelection(to pboard: NSPasteboard, types: [NSPasteboard.PasteboardType]) -> Bool {
        guard let storage = textStorage else { return false }
        var text = ""
        for r in selectedRanges.map(\.rangeValue) {
            storage.enumerateAttribute(.diffGutter, in: r) { gutter, sub, _ in
                if gutter == nil { text += (storage.string as NSString).substring(with: sub) }
            }
        }
        pboard.clearContents()
        return pboard.setString(text, forType: .string)
    }
    override func draw(_ dirtyRect: NSRect) {
        NSGraphicsContext.saveGraphicsState()   // super leaves its clip (the text container) set
        super.draw(dirtyRect)
        NSGraphicsContext.restoreGraphicsState()
        owner?.drawStrip(in: dirtyRect, of: self)
    }
    override func menu(for event: NSEvent) -> NSMenu? {
        let m = super.menu(for: event)
        if let item = owner?.discardMenuItem(action: #selector(discard)) {
            item.target = self
            m?.insertItem(item, at: 0); m?.insertItem(.separator(), at: 1)
        }
        return m
    }
    @objc private func discard() { owner?.discardSelected() }
}

/// Transparent-pixel checkerboard behind image previews (adapts to Light/Dark).
private final class CheckerboardView: NSView {
    override init(frame: NSRect) {
        super.init(frame: frame)
        translatesAutoresizingMaskIntoConstraints = false
        wantsLayer = true
        layer?.cornerRadius = 8
        layer?.masksToBounds = true
        layer?.borderWidth = 1
    }
    required init?(coder: NSCoder) { fatalError() }
    override func draw(_ dirtyRect: NSRect) {
        NSColor.textBackgroundColor.setFill(); bounds.fill()
        NSColor.quaternaryLabelColor.withAlphaComponent(0.35).setFill()
        let s: CGFloat = 8
        for y in stride(from: 0, to: bounds.height, by: s) {
            for x in stride(from: 0, to: bounds.width, by: s) where (Int(x / s) + Int(y / s)) % 2 == 0 {
                NSRect(x: x, y: y, width: s, height: s).fill()
            }
        }
        layer?.borderColor = NSColor.separatorColor.cgColor
    }
}

nonisolated private enum DiffLineKind: Int { case context, added, removed, hunk, fileHeader
    var color: NSColor? {
        switch self {
        case .added: .systemGreen.withAlphaComponent(0.13)
        case .removed: .systemRed.withAlphaComponent(0.13)
        case .hunk: .systemBlue.withAlphaComponent(0.08)
        case .fileHeader: .quaternarySystemFill
        case .context: nil
        }
    }
    /// extra tint over the line-number gutter
    var gutterColor: NSColor? {
        switch self {
        case .added: .systemGreen.withAlphaComponent(0.15)
        case .removed: .systemRed.withAlphaComponent(0.15)
        default: nil
        }
    }
}

nonisolated private extension NSAttributedString.Key {
    static let diffLineKind = NSAttributedString.Key("Stemma.diffLineKind")
    /// Marks the line-number + marker prefix of a diff row (left out when copying).
    static let diffGutter = NSAttributedString.Key("Stemma.diffGutter")
}

/// Paints full-width line backgrounds, a stronger tint over the line-number gutter for +/- lines,
/// and the two gutter dividers (GitHub style).
nonisolated private final class DiffLayoutManager: NSLayoutManager {
    var numberChars = 3
    var charWidth: CGFloat = 7
    var originX: CGFloat = 16
    enum Tick { case on, off, mixed }
    var ticks: [Int: Tick] = [:]      // row start character -> tick state (interactive mode only)
    var tickX: CGFloat = 20

    override func drawBackground(forGlyphRange glyphsToShow: NSRange, at origin: NSPoint) {
        super.drawBackground(forGlyphRange: glyphsToShow, at: origin)
        guard let storage = textStorage else { return }
        let tv = firstTextView
        let width = MainActor.assumeIsolated {   // AppKit draws on the main thread
            max(tv?.bounds.width ?? 0, tv?.enclosingScrollView?.contentSize.width ?? 0)
        }
        // dividers sit in the middle of the 2-space gaps after each number column
        let div1 = originX + (CGFloat(numberChars) + 1) * charWidth
        let div2 = originX + (CGFloat(numberChars) * 2 + 3) * charWidth
        enumerateLineFragments(forGlyphRange: glyphsToShow) { rect, used, _, glyphRange, _ in
            let charIndex = self.characterIndexForGlyph(at: glyphRange.location)
            guard charIndex < storage.length,
                  let raw = storage.attribute(.diffLineKind, at: charIndex, effectiveRange: nil) as? Int,
                  let kind = DiffLineKind(rawValue: raw) else { return }
            let isCode = kind == .context || kind == .added || kind == .removed
            // paragraphSpacingBefore is part of `rect`; header/hunk bands cover only the fixed line box (`used`)
            let box = isCode ? rect : NSRect(x: rect.minX, y: rect.maxY - used.height, width: rect.width, height: used.height)
            let band = NSRect(x: 0, y: box.minY + origin.y, width: max(width, rect.maxX), height: box.height)
            if let color = kind.color { color.setFill(); band.fill(using: .sourceOver) }
            if let gutter = kind.gutterColor {
                gutter.setFill()
                NSRect(x: 0, y: band.minY, width: div2, height: band.height).fill(using: .sourceOver)
            }
            guard kind != .fileHeader else { return }
            NSColor.separatorColor.setFill()
            for x in [div1, div2] { NSRect(x: x.rounded(), y: band.minY, width: 1, height: band.height).fill(using: .sourceOver) }
        }
    }

    /// Interactive mode: the text view clips `drawBackground` to the text container, so the selection strip to the left of it
    /// (the container inset) is tinted and ticked here, from `DiffTextView.draw`.
    func drawStrip(forGlyphRange glyphs: NSRange, origin: NSPoint) {
        guard let storage = textStorage else { return }
        enumerateLineFragments(forGlyphRange: glyphs) { rect, used, _, glyphRange, _ in
            let charIndex = self.characterIndexForGlyph(at: glyphRange.location)
            guard charIndex < storage.length,
                  let raw = storage.attribute(.diffLineKind, at: charIndex, effectiveRange: nil) as? Int,
                  let kind = DiffLineKind(rawValue: raw) else { return }
            let isCode = kind == .context || kind == .added || kind == .removed
            let box = isCode ? rect : NSRect(x: rect.minX, y: rect.maxY - used.height, width: rect.width, height: used.height)
            let band = NSRect(x: 0, y: box.minY + origin.y, width: origin.x, height: box.height)
            if let color = kind.color { color.setFill(); band.fill(using: .sourceOver) }
            if let gutter = kind.gutterColor { gutter.setFill(); band.fill(using: .sourceOver) }
            if let tick = self.ticks[charIndex] { self.drawTick(tick, centerY: band.midY) }
        }
    }

    /// GitHub Desktop-style gutter tick: accent-filled with a white check (selected), dash (some), empty box (none).
    private func drawTick(_ tick: Tick, centerY: CGFloat) {
        let s: CGFloat = 14
        let r = NSRect(x: (tickX - s / 2).rounded(), y: (centerY - s / 2).rounded(), width: s, height: s)
        let box = NSBezierPath(roundedRect: r.insetBy(dx: 0.5, dy: 0.5), xRadius: 3.5, yRadius: 3.5)
        if tick == .off {
            NSColor.textBackgroundColor.setFill(); box.fill()
            NSColor.secondaryLabelColor.setStroke(); box.lineWidth = 1; box.stroke()
            return
        }
        NSColor.controlAccentColor.setFill(); box.fill()
        let mark = NSBezierPath()
        if tick == .on {   // flipped coordinates: y grows downward
            mark.move(to: NSPoint(x: r.minX + s * 0.25, y: r.minY + s * 0.52))
            mark.line(to: NSPoint(x: r.minX + s * 0.43, y: r.minY + s * 0.70))
            mark.line(to: NSPoint(x: r.minX + s * 0.76, y: r.minY + s * 0.30))
        } else {
            mark.move(to: NSPoint(x: r.minX + s * 0.27, y: r.midY)); mark.line(to: NSPoint(x: r.minX + s * 0.73, y: r.midY))
        }
        NSColor.white.setStroke(); mark.lineWidth = 1.7; mark.lineCapStyle = .round; mark.lineJoinStyle = .round; mark.stroke()
    }
}
