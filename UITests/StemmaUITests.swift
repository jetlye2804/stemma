import XCTest

/// End-to-end click-through tests. Every test rebuilds the fixture (`scripts/qa-setup.sh`, all under /tmp/stemma-qa),
/// launches the Debug app on it (`-repoStore` / `-sessionKey`, so the real repo list and tabs are untouched), drives the UI
/// and then asserts on the resulting git state read with `git -C`. English UI strings are assumed.
/// NOTE: XCUIApplication.launch() quits any running Stemma first. These tests take over mouse and keyboard.
@MainActor
final class StemmaUITests: XCTestCase {
    /// Fresh per test, inside the runner's own (sandbox-writable) temp dir; the unsandboxed app can read it.
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("stemma-qa-\(UUID().uuidString.prefix(8))").path
    var demo: String { root + "/stemma-demo" }
    var plain: String { root + "/plain-repo" }
    let sessionKey = "uitest-\(UUID().uuidString.prefix(8))"   // unique per test: no stale session, nothing to clean up
    var app = XCUIApplication()

    // MARK: Lifecycle

    override func setUp() async throws {
        continueAfterFailure = false
        // Fixture: scripts/qa-setup.sh <root> (repo root is two levels above this file); skips the test if it cannot run.
        let script = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("scripts/qa-setup.sh").path
        let (status, out) = run("/bin/bash", [script, root])
        guard status == 0 else { throw XCTSkip("Fixture setup failed (nothing was launched): \(out.suffix(500))") }
        launch()
    }

    override func tearDown() async throws {
        app.terminate()
        try? FileManager.default.removeItem(atPath: root)
    }

    func launch() {
        app = XCUIApplication()
        app.launchArguments = ["-repoStore", root + "/repos.json", "-sessionKey", sessionKey, "-AppleLanguages", "(en)"]   // the tests look for English text
        // The fixture's "remotes" are local folders; git refuses those as submodule URLs unless allowed (test app only).
        app.launchEnvironment = ["GIT_CONFIG_COUNT": "1", "GIT_CONFIG_KEY_0": "protocol.file.allow", "GIT_CONFIG_VALUE_0": "always"]
        app.launch()
    }

    // MARK: Helpers

    @discardableResult
    func run(_ exe: String, _ args: [String]) -> (Int32, String) {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: exe)
        p.arguments = args
        p.environment = ["PATH": (Self.gitPath as NSString).deletingLastPathComponent + ":/usr/bin:/bin:/usr/sbin:/sbin:/opt/homebrew/bin", "GIT_CONFIG_GLOBAL": "/dev/null", "HOME": NSHomeDirectory()]
        let pipe = Pipe()
        p.standardOutput = pipe
        p.standardError = pipe
        do { try p.run() } catch { return (-1, "\(error)") }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        return (p.terminationStatus, String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines))
    }

    /// The real git binary: `/usr/bin/git` is an xcrun shim, and xcrun refuses to run inside the (always sandboxed) UI test runner.
    static let gitPath = ["/Applications/Xcode.app/Contents/Developer/usr/bin/git", "/Library/Developer/CommandLineTools/usr/bin/git", "/opt/homebrew/bin/git"]
        .first { FileManager.default.isExecutableFile(atPath: $0) } ?? "/usr/bin/git"

    @discardableResult
    func git(_ dir: String, _ args: String...) -> String { run(Self.gitPath, ["-C", dir] + args).1 }

    /// Polls `cond` for up to `timeout` seconds.
    func waitUntil(_ what: String, timeout: TimeInterval = 20, _ cond: () -> Bool) {
        let end = Date().addingTimeInterval(timeout)
        while Date() < end {
            if cond() { return }
            Thread.sleep(forTimeInterval: 0.3)
        }
        XCTFail("Timed out waiting for: \(what)")
    }

    /// Main windows are titled "<repo> – <branch>".
    func window(_ repo: String) -> XCUIElement { app.windows.matching(NSPredicate(format: "title BEGINSWITH %@", repo + " ")).firstMatch }

    /// Any button whose label or title starts with `prefix` (NSAlert sheet buttons expose their text as title, not label,
    /// and aren't listed under `app.sheets`).
    func anyButton(_ prefix: String) -> XCUIElement {
        app.windows.buttons.matching(NSPredicate(format: "label BEGINSWITH %@ OR title BEGINSWITH %@", prefix, prefix)).firstMatch   // windows: skip the alert's Touch Bar copy
    }

    func el(_ id: String) -> XCUIElement { app.descendants(matching: .any).matching(identifier: id).firstMatch }

    func button(_ label: String, in scope: XCUIElement? = nil) -> XCUIElement {
        (scope ?? app).buttons.matching(NSPredicate(format: "label == %@ OR title == %@", label, label)).firstMatch
    }

    func click(_ e: XCUIElement, _ what: String, timeout: TimeInterval = 10) {
        XCTAssertTrue(e.waitForExistence(timeout: timeout), "\(what) not found")
        e.click()
    }

    func clickWhenEnabled(_ e: XCUIElement, _ what: String) {
        XCTAssertTrue(e.waitForExistence(timeout: 10), "\(what) not found")
        waitUntil("\(what) enabled", timeout: 10) { e.isEnabled }
        e.click()
    }

    func menu(_ bar: String, _ item: String) {
        let b = app.menuBars.menuBarItems[bar]
        b.click()
        click(b.menus.menuItems[item], "menu \(bar) > \(item)", timeout: 5)
    }

    func openRepo(_ name: String) {
        click(app.staticTexts[name].firstMatch, "Welcome row \(name)", timeout: 15)
        app.staticTexts[name].firstMatch.doubleClick()
    }

    func openDemo() {
        openRepo("stemma-demo")
        XCTAssertTrue(el("changes.check.README.md").waitForExistence(timeout: 20), "Changes list did not load")
    }

    /// Switching branches with uncommitted changes asks "leave / bring / cancel": bring them (nothing in the fixture conflicts).
    func answerBringChanges() {
        let b = anyButton("Bring my changes")
        if b.waitForExistence(timeout: 3) { b.click() }
    }

    func head() -> String { git(demo, "rev-parse", "HEAD") }
    func branch() -> String { git(demo, "branch", "--show-current") }
    func subject() -> String { git(demo, "log", "-1", "--format=%s") }
    func parents() -> Int { git(demo, "log", "-1", "--format=%P").split(separator: " ").count }

    /// Commit only `untracked.txt` and `added.txt` with `message` (everything else stays uncommitted).
    func commitTwoFiles(_ message: String) {
        click(el("changes.selectAll"), "select-all checkbox")   // all ticked -> none
        click(el("changes.check.untracked.txt"), "untracked.txt checkbox")
        click(el("changes.check.added.txt"), "added.txt checkbox")
        let summary = el("changes.summary")
        summary.click()
        summary.typeText(message)
        clickWhenEnabled(el("changes.commit"), "Commit button")
        waitUntil("HEAD is '\(message)'") { subject() == message }
    }

    // MARK: Changes

    func testCommitSelectedFiles() {
        openDemo()
        let before = head()
        commitTwoFiles("QA commit selected")
        XCTAssertEqual(git(demo, "rev-parse", "HEAD~1"), before)
        XCTAssertEqual(git(demo, "diff-tree", "--no-commit-id", "--name-only", "-r", "HEAD").split(separator: "\n").sorted(), ["added.txt", "untracked.txt"])
        let status = git(demo, "status", "--porcelain")
        XCTAssertTrue(status.contains("README.md") && status.contains("multi.txt"), "unselected files must stay uncommitted:\n\(status)")
        XCTAssertFalse(status.contains("untracked.txt") || status.contains("added.txt"))
    }

    /// Right-click a file -> Discard All Changes… -> confirm: every change is gone (new files go to the Trash).
    func testDiscardAllChangesFromContextMenu() {
        openDemo()
        app.staticTexts["README.md"].firstMatch.rightClick()
        click(app.menuItems["Discard All Changes\u{2026}"].firstMatch, "Discard All Changes menu item", timeout: 5)
        click(anyButton("Discard Changes"), "discard confirmation")
        waitUntil("working tree clean") { git(demo, "status", "--porcelain").isEmpty }
    }

    func testUndoLastCommit() {
        openDemo()
        let before = head()
        commitTwoFiles("QA to be undone")
        click(el("changes.undo"), "Undo button")
        waitUntil("HEAD back at \(before)") { head() == before }
        XCTAssertTrue(git(demo, "status", "--porcelain").contains("untracked.txt"), "undo keeps the files changed")
        XCTAssertEqual((el("changes.summary").value as? String) ?? "", "QA to be undone", "message restored into the summary field")
    }

    /// Unticks one inserted line of multi.txt through the diff gutter (coordinates follow DiffView's fixed row heights:
    /// 12pt inset + 30pt file title + 30pt hunk header + 3 context rows of 22pt, then the '+' row centre at +11pt).
    func testPartialCommitWithLineTick() {
        openDemo()
        click(el("changes.selectAll"), "select-all checkbox")
        click(el("changes.check.multi.txt"), "multi.txt checkbox")
        click(app.staticTexts["multi.txt"].firstMatch, "multi.txt row")
        let diff = el("diff.text")
        XCTAssertTrue(diff.waitForExistence(timeout: 10), "diff text view")
        diff.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: 20, dy: 149)).click()
        waitUntil("multi.txt shows a mixed (partial) checkbox") { "\(el("changes.check.multi.txt").value ?? "")" == "2" }
        let summary = el("changes.summary")
        summary.click()
        summary.typeText("QA partial commit")
        clickWhenEnabled(el("changes.commit"), "Commit button")
        waitUntil("partial commit created") { subject() == "QA partial commit" }
        let committed = git(demo, "show", "HEAD:multi.txt")
        XCTAssertTrue(committed.contains("inserted after 15") && committed.contains("inserted after 25"), "ticked hunks are committed")
        XCTAssertFalse(committed.contains("inserted after 05"), "unticked line must not be committed")
        XCTAssertTrue(git(demo, "diff", "HEAD", "--", "multi.txt").contains("+inserted after 05"), "unticked line stays in the worktree")
        XCTAssertTrue(git(demo, "status", "--porcelain").contains("README.md"), "other files untouched")
    }

    /// Select-all + copy in the diff gives plain code: no line-number gutter, no +/- markers.
    func testCopyFromDiffOmitsLineNumbers() {
        openDemo()
        click(app.staticTexts["multi.txt"].firstMatch, "multi.txt row")
        let diff = el("diff.text")
        XCTAssertTrue(diff.waitForExistence(timeout: 10), "diff text view")
        let saved = NSPasteboard.general.string(forType: .string)   // put the user's clipboard text back afterwards
        defer { NSPasteboard.general.clearContents(); if let saved { NSPasteboard.general.setString(saved, forType: .string) } }
        NSPasteboard.general.clearContents()
        diff.click()
        diff.typeKey("a", modifierFlags: .command)
        diff.typeKey("c", modifierFlags: .command)
        waitUntil("diff text on the clipboard", timeout: 5) { NSPasteboard.general.string(forType: .string) != nil }
        let copied = NSPasteboard.general.string(forType: .string) ?? ""
        XCTAssertTrue(copied.contains("\nline 05\ninserted after 05\nline 06\n"), "copied text should be bare code lines:\n\(copied)")
    }

    func testStashAndPopViaMenu() {
        openDemo()
        menu("Repository", "Stash All Changes")
        // The fixture already has a stash on main: GitHub Desktop style, the app asks before replacing it.
        let replace = anyButton("Replace")
        if replace.waitForExistence(timeout: 5) { replace.click() }
        waitUntil("worktree clean after stash") { git(demo, "status", "--porcelain").isEmpty }
        XCTAssertEqual(git(demo, "stash", "list").split(separator: "\n").count, 1)
        XCTAssertTrue(git(demo, "stash", "list").contains("!!GitHub_Desktop<main>"))
        menu("Repository", "Pop Stash")
        waitUntil("changes restored by pop") { !git(demo, "status", "--porcelain").isEmpty }
        waitUntil("stash list empty") { git(demo, "stash", "list").isEmpty }
        XCTAssertTrue(git(demo, "status", "--porcelain").contains("README.md"))
    }

    // MARK: Branches

    func testSwitchBranchByDoubleClickInSidebar() {
        openDemo()
        let node = app.outlines.staticTexts["publish-me"].firstMatch   // sidebar nests branches in folders: feature › publish-me
        XCTAssertTrue(node.waitForExistence(timeout: 10), "sidebar branch row")
        node.doubleClick()
        answerBringChanges()
        waitUntil("on feature/publish-me") { branch() == "feature/publish-me" }
    }

    func testSwitchBranchBySingleClickInPopover() {
        openDemo()
        click(el("toolbar.branch"), "branch toolbar button")
        let row = app.popovers.firstMatch.tables.staticTexts["feature/pick"].firstMatch
        click(row, "popover row feature/pick")
        answerBringChanges()
        waitUntil("on feature/pick") { branch() == "feature/pick" }
    }

    func testCreateBranchViaSheet() {
        openDemo()
        menu("Branch", "New Branch\u{2026}")
        let name = app.sheets.textFields.firstMatch
        click(name, "branch name field")
        name.typeText("qa/new-branch")
        clickWhenEnabled(button("Create Branch", in: app.sheets.firstMatch), "Create Branch button")
        waitUntil("on qa/new-branch") { branch() == "qa/new-branch" }
        XCTAssertEqual(head(), git(demo, "rev-parse", "main"), "starts at main")
    }

    func pickMergeBranch(_ name: String) {
        git(demo, "reset", "-q")   // git refuses to merge with staged changes; the fixture stages added.txt and a rename
        menu("Branch", "Merge into Current Branch\u{2026}")
        let popup = app.sheets.popUpButtons.firstMatch
        click(popup, "merge branch popup")
        click(app.menuItems[name].firstMatch, "popup item \(name)", timeout: 5)
        clickWhenEnabled(button("Merge", in: app.sheets.firstMatch), "Merge button")
    }

    func testMergeCleanBranch() {
        openDemo()
        pickMergeBranch("feature/clean")
        waitUntil("merge commit on main") { parents() == 2 }
        XCTAssertEqual(branch(), "main")
        XCTAssertTrue(FileManager.default.fileExists(atPath: demo + "/clean.txt"))
        XCTAssertEqual(run(Self.gitPath, ["-C", demo, "merge-base", "--is-ancestor", "feature/clean", "HEAD"]).0, 0)
    }

    func testMergeConflictUseIncomingContinue() {
        openDemo()
        pickMergeBranch("feature/conflict")
        let useIncoming = anyButton("Use Incoming")
        XCTAssertTrue(useIncoming.waitForExistence(timeout: 20), "conflicts sheet")
        for _ in 0..<2 {   // two conflicted files: conflict-a.txt, conflict-b.txt
            let unresolved = Int(git(demo, "diff", "--name-only", "--diff-filter=U").split(separator: "\n").count)
            useIncoming.click()
            waitUntil("one more file resolved") { git(demo, "diff", "--name-only", "--diff-filter=U").split(separator: "\n").count < unresolved }
        }
        clickWhenEnabled(anyButton("Continue"), "Continue button")
        waitUntil("merge commit created") { parents() == 2 }
        XCTAssertEqual(git(demo, "show", "HEAD:conflict-a.txt").split(separator: "\n")[1], "branch version A", "incoming (theirs) side wins")
        XCTAssertEqual(git(demo, "show", "HEAD:conflict-b.txt").split(separator: "\n")[1], "branch version B")
        XCTAssertTrue(git(demo, "status", "--porcelain").contains("README.md"), "unrelated uncommitted work survives the merge")
    }

    /// Built-in merge editor: one file resolved with the current side, the other with both sides, then Continue.
    func testMergeEditorResolvesConflicts() {
        openDemo()
        pickMergeBranch("feature/conflict")
        XCTAssertTrue(anyButton("Use Incoming").waitForExistence(timeout: 20), "conflicts sheet")
        func resolve(_ file: String, with button: String) {
            click(el("conflicts.merge.\(file)"), "Merge… button of \(file)")
            click(el(button), button)
            clickWhenEnabled(el("merge.save"), "Save and Mark Resolved")
            waitUntil("\(file) resolved") { !git(demo, "diff", "--name-only", "--diff-filter=U").contains(file) }
        }
        resolve("conflict-a.txt", with: "merge.useCurrent")
        XCTAssertEqual(git(demo, "show", ":conflict-a.txt").split(separator: "\n").prefix(3), ["common line 01", "main version A", "common line 03"])
        resolve("conflict-b.txt", with: "merge.useBoth")
        XCTAssertEqual(git(demo, "show", ":conflict-b.txt").split(separator: "\n").prefix(4).dropFirst(), ["main version B", "branch version B", "common line 03"])
        clickWhenEnabled(anyButton("Continue"), "Continue button")
        waitUntil("merge commit created") { parents() == 2 }
        XCTAssertTrue(git(demo, "status", "--porcelain").contains("README.md"), "unrelated uncommitted work survives the merge")
    }

    // MARK: History & Graph

    func testCherryPickFromGraphContextMenu() {
        openDemo()
        git(demo, "reset", "-q")   // like merge, git refuses to cherry-pick with staged changes
        app.typeKey("3", modifierFlags: .command)
        let row = app.staticTexts["Pick me"].firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 20), "Graph row 'Pick me'")
        row.rightClick()
        click(app.menuItems["Cherry-pick"].firstMatch, "Cherry-pick menu item", timeout: 5)
        waitUntil("cherry-picked commit on main") { subject() == "Pick me" }
        XCTAssertEqual(branch(), "main")
        XCTAssertTrue(FileManager.default.fileExists(atPath: demo + "/pick.txt"))
        XCTAssertNotEqual(head(), git(demo, "rev-parse", "feature/pick"), "a new commit, not the original")
    }

    /// Graph: the "Uncommitted changes" row opens Changes on a double-click. A branch group is made, changed and deleted
    /// from the "Show" popup, and a group whose branches are all deleted goes away.
    func testGraphUncommittedRowAndBranchGroups() {
        openDemo()
        app.typeKey("3", modifierFlags: .command)
        let wip = app.staticTexts["Uncommitted changes"].firstMatch
        XCTAssertTrue(wip.waitForExistence(timeout: 20), "Uncommitted changes row")
        wip.doubleClick()
        waitUntil("Changes tab shows") { self.el("changes.summary").isHittable }
        app.typeKey("3", modifierFlags: .command)

        let popup = el("graph.scope")
        func choose(_ item: String) {
            click(popup, "Show popup")
            click(app.menuItems[item].firstMatch, "popup item \(item)", timeout: 5)
        }
        let sheet = app.sheets.firstMatch
        // New: only feature/clean. It started before the tip of main (HEAD), so HEAD and the top row go away.
        XCTAssertTrue(app.staticTexts["Pick me"].firstMatch.waitForExistence(timeout: 20), "newest commit in All Branches")
        choose("New Group\u{2026}")
        let name = sheet.textFields.firstMatch
        click(name, "group name field")
        name.typeText("picks")
        XCTAssertFalse(button("Save", in: sheet).isEnabled, "Save needs a branch")
        click(sheet.checkBoxes["feature/clean"].firstMatch, "feature/clean checkbox")
        clickWhenEnabled(button("Save", in: sheet), "Save button")
        waitUntil("group is the scope") { popup.value as? String == "picks" }
        waitUntil("only the group's commits show") { !self.app.staticTexts["Pick me"].firstMatch.exists && self.app.staticTexts["Add clean feature"].firstMatch.exists }
        XCTAssertFalse(wip.exists, "HEAD is not in this group: no Uncommitted changes row")

        // Edit: new name and one more branch. Both are there when the sheet opens again.
        choose("Edit \u{201C}picks\u{201D}\u{2026}")
        click(name, "group name field")
        name.typeText("2")
        click(sheet.checkBoxes["feature/pick"].firstMatch, "feature/pick checkbox")
        clickWhenEnabled(button("Save", in: sheet), "Save button")
        waitUntil("new name is the scope") { popup.value as? String == "picks2" }
        waitUntil("the added branch and the top row show") { self.app.staticTexts["Pick me"].firstMatch.exists && wip.exists }
        choose("Edit \u{201C}picks2\u{201D}\u{2026}")
        XCTAssertTrue(sheet.checkBoxes["feature/clean"].firstMatch.waitForExistence(timeout: 5), "sheet opens again")
        XCTAssertEqual(sheet.checkBoxes["feature/clean"].firstMatch.value as? Int, 1, "feature/clean is saved")
        XCTAssertEqual(sheet.checkBoxes["feature/pick"].firstMatch.value as? Int, 1, "feature/pick is saved")
        click(button("Cancel", in: sheet), "Cancel button")

        // Delete: asks first, then All Branches shows again.
        choose("Delete \u{201C}picks2\u{201D}\u{2026}")
        click(anyButton("Delete"), "Delete confirmation")
        waitUntil("All Branches after delete") { popup.value as? String == "All Branches" }
        click(popup, "Show popup")
        XCTAssertTrue(app.menuItems["New Group\u{2026}"].firstMatch.waitForExistence(timeout: 5), "popup menu")
        XCTAssertFalse(app.menuItems["picks2"].firstMatch.exists, "deleted group is not in the popup")
        app.typeKey(.escape, modifierFlags: [])

        // A group goes away when all its branches are deleted.
        choose("New Group\u{2026}")
        click(name, "group name field")
        name.typeText("gone")
        click(sheet.checkBoxes["feature/pick"].firstMatch, "feature/pick checkbox")
        clickWhenEnabled(button("Save", in: sheet), "Save button")
        waitUntil("group is the scope") { popup.value as? String == "gone" }
        git(demo, "branch", "-D", "feature/pick")
        click(app.checkBoxes["Show remote branches"].firstMatch, "Show remote branches checkbox")   // makes the Graph load again
        waitUntil("All Branches after the branch is deleted") { popup.value as? String == "All Branches" }
        click(popup, "Show popup")
        XCTAssertTrue(app.menuItems["New Group\u{2026}"].firstMatch.waitForExistence(timeout: 5), "popup menu")
        XCTAssertFalse(app.menuItems["gone"].firstMatch.exists, "group without branches is removed")
        app.typeKey(.escape, modifierFlags: [])
    }

    /// The Graph bottom bar button hides and shows the commit detail pane; Esc clears the selection.
    func testGraphDetailToggleAndEscape() {
        openDemo()
        app.typeKey("3", modifierFlags: .command)
        let row = app.staticTexts["Pick me"].firstMatch
        click(row, "Graph row 'Pick me'", timeout: 20)
        let toggle = el("commits.detailToggle")
        XCTAssertTrue(toggle.waitForExistence(timeout: 10), "detail toggle button")
        let pane = el("commits.detail")   // hidden = moved below the bottom bar, so it cannot be clicked
        if toggle.label == "Show Commit Details" { toggle.click() }   // state is remembered between launches
        waitUntil("detail pane shows") { pane.isHittable }
        let frame = pane.frame
        toggle.click()
        waitUntil("detail pane fully below the bottom bar") { pane.frame.minY >= toggle.frame.midY - 12.5 && toggle.label == "Show Commit Details" }
        toggle.click()
        waitUntil("detail pane shown again, same place and size") { pane.isHittable && toggle.label == "Hide Commit Details" && abs(pane.frame.minY - frame.minY) < 1 && abs(pane.frame.height - frame.height) < 1 }
        row.click()
        app.typeKey(.escape, modifierFlags: [])
        XCTAssertTrue(app.staticTexts["Select a commit to see its changes"].waitForExistence(timeout: 5), "Esc clears the selection")
    }

    func testCreateTagFromHistoryContextMenu() {
        openDemo()
        app.typeKey("2", modifierFlags: .command)
        let row = app.staticTexts["Main edits conflict files"].firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 20), "History row")
        row.rightClick()
        click(app.menuItems["Create Tag Here\u{2026}"].firstMatch, "Create Tag Here menu item", timeout: 5)
        let name = app.sheets.textFields.firstMatch
        click(name, "tag name field")
        name.typeText("qa-tag")
        click(button("Create", in: app.sheets.firstMatch), "Create button")
        waitUntil("tag qa-tag exists") { git(demo, "tag", "-l", "qa-tag") == "qa-tag" }
        XCTAssertEqual(git(demo, "rev-parse", "qa-tag^{commit}"), git(demo, "rev-parse", "main"))
    }

    /// History search modes run `git log` over the whole branch: by changed text, then an author nobody has.
    func testSearchHistoryByChangedTextAndAuthor() {
        openDemo()
        app.typeKey("2", modifierFlags: .command)
        XCTAssertTrue(app.staticTexts["Add image"].firstMatch.waitForExistence(timeout: 20), "History rows")
        let field = el("history.search")
        func search(_ mode: String, _ text: String) {
            click(field.buttons.firstMatch, "search mode button")
            click(app.menuItems[mode].firstMatch, "search mode \(mode)", timeout: 5)
            field.click()
            field.typeKey("a", modifierFlags: .command)
            field.typeText(text + "\r")
        }
        search("Changed Text", "LINE 07")   // only "Add multi.txt" touched that line; matching ignores case
        waitUntil("only the commit that changed the text is listed") {
            app.staticTexts["Add multi.txt"].firstMatch.exists && !app.staticTexts["Add image"].firstMatch.exists
        }
        search("Author", "nobody-by-this-name")
        XCTAssertTrue(app.staticTexts["No matching commits"].firstMatch.waitForExistence(timeout: 10), "empty search result message")
    }

    /// Interactive rebase of the last four commits: move one, reword one, squash one, drop one.
    func testInteractiveRebaseMoveRewordSquashDrop() {
        git(demo, "reset", "--hard"); git(demo, "clean", "-fd")   // an interactive rebase needs a clean working tree
        openRepo("stemma-demo")
        app.typeKey("2", modifierFlags: .command)
        let row = app.staticTexts["Add feature 18"].firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 20), "History row")
        row.rightClick()
        click(app.menuItems["Rebase Interactively from Here\u{2026}"].firstMatch, "Rebase Interactively menu item", timeout: 5)
        func setAction(_ row: Int, _ title: String) {
            click(el("rebase.action.\(row)"), "action popup of row \(row)")
            click(app.menuItems[title].firstMatch, "action \(title)", timeout: 5)
        }
        // Oldest first: feature 18, 19, 20, "Main edits conflict files". Move the last one above feature 20, then drop it there.
        click(el("rebase.subject.3"), "last commit row")
        click(button("Move Up", in: app.sheets.firstMatch), "Move Up button")
        setAction(0, "Reword")
        let subject = el("rebase.subject.0")
        click(subject, "reword subject field")
        subject.typeKey("a", modifierFlags: .command)
        subject.typeText("Feature 18 reworded")
        setAction(1, "Squash")
        setAction(2, "Drop")
        clickWhenEnabled(button("Rebase", in: app.sheets.firstMatch), "Rebase button")
        click(anyButton("Drop and Rebase"), "drop confirmation")
        waitUntil("history rewritten") {
            git(demo, "log", "-3", "--format=%s").split(separator: "\n").map(String.init) == ["Add feature 20", "Feature 18 reworded", "Add feature 17"]
        }
        XCTAssertTrue(git(demo, "log", "-1", "--format=%B", "HEAD~1").contains("Add feature 19"), "squashed commit keeps its message in the body")
        XCTAssertEqual(git(demo, "status", "--porcelain"), "", "rebase finished with a clean tree")
    }

    // MARK: Submodules & subtrees

    /// Sidebar: add a submodule, add a subtree, then remove the submodule again (plain-repo stands in for the other repository).
    func testSubmoduleAndSubtreeFromSidebar() {
        git(demo, "reset", "--hard"); git(demo, "clean", "-fd")   // adding a subtree needs a clean working tree
        openRepo("stemma-demo")
        func sectionMenu(_ section: String, _ item: String) {
            let header = app.outlines.staticTexts[section].firstMatch
            XCTAssertTrue(header.waitForExistence(timeout: 20), "sidebar section \(section)")
            if !header.isHittable { app.outlines.firstMatch.scroll(byDeltaX: 0, deltaY: -2000) }   // the last sections can be below the fold
            header.rightClick()
            click(app.menuItems[item].firstMatch, "menu item \(item)", timeout: 5)
        }
        func type(_ id: String, _ text: String) { let f = el(id); click(f, id); f.typeText(text) }

        sectionMenu("Submodules", "Add Submodule\u{2026}")
        type("submodule.url", plain)
        clickWhenEnabled(button("Add Submodule", in: app.sheets.firstMatch), "Add Submodule button")
        waitUntil("submodule added") { git(demo, "submodule", "status").contains("plain-repo") }
        XCTAssertTrue(app.outlines.staticTexts["plain-repo"].firstMatch.waitForExistence(timeout: 10), "submodule row in the sidebar")
        git(demo, "-c", "user.name=QA", "-c", "user.email=qa@example.com", "commit", "-m", "Add submodule")

        sectionMenu("Subtrees", "Add Subtree\u{2026}")
        type("subtree.url", plain)
        type("subtree.prefix", "vendor/plain")
        clickWhenEnabled(button("Add Subtree", in: app.sheets.firstMatch), "Add Subtree button")
        waitUntil("subtree files imported") { git(demo, "ls-files", "vendor/plain").contains("vendor/plain/notes.txt") }
        XCTAssertTrue(app.outlines.staticTexts["vendor/plain"].firstMatch.waitForExistence(timeout: 10), "subtree row in the sidebar")

        app.outlines.staticTexts["plain-repo"].firstMatch.rightClick()
        click(app.menuItems["Remove Submodule\u{2026}"].firstMatch, "Remove Submodule menu item", timeout: 5)
        click(anyButton("Remove"), "remove confirmation")
        waitUntil("submodule removed") { git(demo, "submodule", "status").isEmpty }
    }

    // MARK: Tabs & windows

    func testWelcomeWindowOpensOnCmdN() {
        openDemo()
        let welcome = app.windows["Welcome to Stemma"]
        XCTAssertFalse(welcome.exists, "Welcome closes once a repo is open")
        app.typeKey("n", modifierFlags: .command)
        XCTAssertTrue(welcome.waitForExistence(timeout: 10), "Welcome window after ⌘N")
        XCTAssertTrue(app.staticTexts["plain-repo"].firstMatch.exists, "Welcome lists the fixture repos")
    }

    func testSecondRepoTabCloseAndRelaunchRestoresTabs() {
        openDemo()
        app.typeKey("n", modifierFlags: .command)
        openRepo("plain-repo")
        XCTAssertTrue(window("plain-repo").waitForExistence(timeout: 15), "second repo tab")
        Thread.sleep(forTimeInterval: 1)   // session save is debounced
        app.terminate()
        launch()
        XCTAssertTrue(window("plain-repo").waitForExistence(timeout: 20), "both tabs restored, second one selected")
        XCTAssertFalse(app.windows["Welcome to Stemma"].exists)
        app.typeKey("w", modifierFlags: .command)   // close the second tab
        XCTAssertTrue(window("stemma-demo").waitForExistence(timeout: 10))
        XCTAssertFalse(window("plain-repo").exists, "closed tab is gone")
        Thread.sleep(forTimeInterval: 1)
        app.terminate()
        launch()
        XCTAssertTrue(window("stemma-demo").waitForExistence(timeout: 20), "remaining tab restored")
        XCTAssertFalse(window("plain-repo").exists, "closed tab stays closed after relaunch")
    }
}
