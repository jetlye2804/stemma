import AppKit

/// Step 2: the Create Pull Request form (BranchSheet standard) and the submit flow.
@MainActor enum PRCreateSheet {
    static func make(repo: Repo, slug: String, head: String, bases: [String], base: String, title: String, body: String,
                     state: PRPublishState, window: NSWindow?) -> BranchSheet {
        let sheet = BranchSheet(heading: String(localized: "Create Pull Request", comment: "Sheet title"),
                                primary: String(localized: "Create Pull Request", comment: "Primary button"), width: 560)
        let git = repo.git

        let basePopup = NSPopUpButton()
        basePopup.addItems(withTitles: bases)
        basePopup.selectItem(withTitle: base)
        basePopup.target = sheet
        basePopup.action = #selector(BranchSheet.changed(_:))

        let icon = NSImageView(image: NSImage(systemSymbolName: "arrow.triangle.branch", accessibilityDescription: nil) ?? NSImage())
        icon.contentTintColor = .systemGreen
        let headName = NSTextField(labelWithString: head)
        headName.lineBreakMode = .byTruncatingMiddle
        let headRow = NSStackView(views: [icon, headName])
        headRow.spacing = 6

        let titleField = NSTextField(string: title)
        titleField.placeholderString = String(localized: "Pull request title", comment: "Placeholder")
        titleField.delegate = sheet

        let scroll = NSTextView.scrollableTextView()
        let text = scroll.documentView as! NSTextView
        text.string = body
        text.font = .systemFont(ofSize: 13)
        text.isRichText = false
        text.isAutomaticQuoteSubstitutionEnabled = false
        text.isAutomaticDashSubstitutionEnabled = false
        // Text starts where the Title field's text starts, first line on the "Description:" label's baseline.
        text.textContainerInset = NSSize(width: 0, height: 4)
        text.textContainer?.lineFragmentPadding = 1.5
        scroll.drawsBackground = false
        let descBox = ChangesFieldBox(content: scroll)
        descBox.heightAnchor.constraint(greaterThanOrEqualToConstant: 130).isActive = true   // the resizable sheet grows this box
        let initial = descBox.heightAnchor.constraint(equalToConstant: 130)
        initial.priority = .init(1)
        initial.isActive = true

        let draft = NSButton(checkboxWithTitle: String(localized: "Create as draft", comment: "Checkbox"), target: nil, action: nil)

        sheet.addRow(String(localized: "Base:", comment: "Form label"), basePopup)
        sheet.addRow(String(localized: "Head:", comment: "Form label"), headRow)
        sheet.addRow(String(localized: "Title:", comment: "Form label"), titleField)
        sheet.addRow(String(localized: "Description:", comment: "Form label"), descBox)
        if let row = sheet.grid.cell(for: descBox)?.row, let label = row.cell(at: 0).contentView {
            row.yPlacement = .top
            row.rowAlignment = .none
            // box top + 2 (box inset) + 4 (text inset) + ascender = first line's baseline
            row.cell(at: 0).customPlacementConstraints = [label.firstBaselineAnchor.constraint(equalTo: descBox.topAnchor, constant: 6 + (text.font?.ascender ?? 12))]
        }
        sheet.addRow("", draft)
        draft.bottomAnchor.constraint(equalTo: sheet.grid.bottomAnchor).isActive = true   // extra sheet height → the description row (only flexible one)
        sheet.focus = titleField

        sheet.validate = {
            if titleField.stringValue.trimmingCharacters(in: .whitespaces).isEmpty { return .init(text: "", level: .error) }
            let b = basePopup.titleOfSelectedItem ?? base
            if await git.commitCount("\(b)..HEAD") == 0 {
                return .init(text: String(localized: "“\(head)” has no commits ahead of \(b), so there is nothing to open a pull request for.", comment: "Create PR validation error; branch, base"), level: .error)
            }
            if !state.hasUpstream {
                return .init(text: String(localized: "“\(head)” hasn't been published yet. It will be published to \(state.remote) first.", comment: "Create PR warning; branch, remote"), level: .warn)
            }
            if state.ahead > 0 {
                return .init(text: String(localized: "\(state.ahead) unpushed commits will be pushed to \(state.remote) first.", comment: "Create PR warning; count of commits, remote"), level: .warn)
            }
            return nil
        }
        sheet.onPrimary = {
            let input = (base: basePopup.titleOfSelectedItem ?? base, title: titleField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines),
                         body: text.string, draft: draft.state == .on)
            Task { await submit(repo: repo, slug: slug, head: head, input: input, window: window) }
        }
        return sheet
    }

    private static func submit(repo: Repo, slug: String, head: String, input: (base: String, title: String, body: String, draft: Bool), window: NSWindow?) async {
        let baseBranch = PRFlow.branchName(input.base)
        let args = GitHubAPI.createPullRequestArguments(slug, base: baseBranch, head: head, title: input.title, body: input.body, draft: input.draft)
        let state = await repo.git.prPublishState()
        let needsPush = !state.hasUpstream || state.ahead > 0
        if PRFlow.dryRun {
            let push = needsPush ? "git push --set-upstream \(state.remote) \(head)\n" : ""
            await Alerts.ask("Dry run: no pull request was created", push + "gh " + args.joined(separator: " "), style: .informational, on: window)
            return
        }
        if needsPush {
            let r = await Alerts.ask(state.hasUpstream ? String(localized: "Push “\(head)” first?", comment: "Alert title")
                                                          : String(localized: "Publish “\(head)” first?", comment: "Alert title"),
                                       String(localized: "GitHub can only open a pull request for commits that are on \(state.remote). The branch is pushed normally, never forced.", comment: "Alert text; remote name"),
                                       buttons: [state.hasUpstream ? String(localized: "Push and Continue", comment: "Button") : String(localized: "Publish and Continue", comment: "Button"),
                                                 String(localized: "Cancel", comment: "Button")], style: .informational, on: window)
            guard r == 0, await PRFlow.publish(repo, on: window) else { return }
        }
        do {
            let pr = try await GitHubAPI.createPullRequest(slug, base: baseBranch, head: head, title: input.title, body: input.body, draft: input.draft)
            let r = await Alerts.ask(String(localized: "Pull request #\(pr.number) created", comment: "Alert title; PR number"), pr.url.absoluteString,
                                       buttons: [String(localized: "Open on GitHub", comment: "Button"), String(localized: "Copy URL", comment: "Button"), String(localized: "Done", comment: "Button")],
                                       style: .informational, on: window)
            if r == 0 { NSWorkspace.shared.open(pr.url) }
            if r == 1 { NSPasteboard.copy(pr.url.absoluteString) }
        } catch {
            // gh prints the existing PR's URL when one is already open for this branch
            let msg = error.localizedDescription
            let url = msg.range(of: #"https://\S+/pull/\d+"#, options: .regularExpression).flatMap { URL(string: String(msg[$0])) }
            let ok = String(localized: "OK", comment: "Button")
            let r = await Alerts.ask(String(localized: "Couldn't create the pull request", comment: "Alert title"), msg,
                                       buttons: url == nil ? [ok] : [String(localized: "Open Existing", comment: "Button"), ok], style: .critical, on: window)
            if r == 0, let url { NSWorkspace.shared.open(url) }
        }
    }
}
