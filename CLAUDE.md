# Stemma

Lightweight macOS Git client (SourceTree + GitHub Desktop). Swift 6, **mainly AppKit**. SwiftUI is allowed only where it is needed (today no Stemma source file imports it; the SwiftHighlight package links it). **No Catalyst, no UIKit.** Third-party code comes in as Swift packages (SPM) pinned to an exact version, with a license that is compatible with MIT; ask the owner before you add one. Current packages: [SwiftHighlight](https://github.com/CreatureSurvive/SwiftHighlight) 1.0.0 (MIT) for syntax highlighting inside `DiffView`. One more exception: bundled [mermaid.js](https://github.com/mermaid-js/mermaid) (MIT, `Stemma/Vendor/mermaid.min.js`, 12.4.0 from the npm tarball, integrity-checked), run only by `GHRenderedView` in an isolated script world to draw Mermaid diagrams in issue/PR bodies — never loaded from a CDN. macOS 15 minimum, Liquid Glass (macOS 26+), SF Symbols. Tested and verified on macOS 27 only: macOS 26 and macOS 15 build, but nobody tested them.

## Build / run / verify
```sh
xcodebuild -project Stemma.xcodeproj -scheme Stemma -derivedDataPath build -quiet build
# Screenshot without Screen Recording permission (DEBUG only). Run the binary directly with YOUR OWN output path;
# never `open` the app (reuses another agent's instance), never `pkill Stemma`, never `defaults delete`.
build/Build/Products/Debug/Stemma.app/Contents/MacOS/Stemma -snapshot /tmp/ag-<module>.png -snapshotTab 2   # 0..4 = MainTab
# Core git layer self-check (throwaway repo in /tmp):
swiftc -o /tmp/corecheck Stemma/Core/{Shell,Git,GitModels,GitOps,GH}.swift Tests/CoreCheck/main.swift && /tmp/corecheck
```
A change is not done until it builds with **zero errors and zero new warnings** and passes the UI audit below.
Release builds are stripped (`DEPLOYMENT_POSTPROCESSING` + `STRIP_INSTALLED_PRODUCT` in the Release configuration): an unstripped binary holds the full source folder path of the build machine. Keep these two settings.
Snapshot artifacts to ignore (not bugs): source-list selection renders as a black bar; glass buttons/bezels render blank.

## Localization (hard rule)
- Development language en-US; strings live in `Stemma/Localizable.xcstrings` (Xcode String Catalog, keys extracted automatically at build).
- **Never hard-code user-facing text.** Use `String(localized: "Commit to \(branch)", comment: "Commit button; branch name")` for every label, button, menu item, alert, placeholder, tooltip, accessibility label and error message shown to users. Use interpolation (not concatenation) so word order can change per language; use `String(localized:)` with plurals-friendly phrasing (`"\(count) changed files"` — the catalog handles plural variants).
- After adding/changing strings run `scripts/sync-strings.sh` (builds + syncs the catalog; a plain build doesn't update it) and commit the catalog.
- Not localized: git command arguments, SF Symbol names, identifiers, log messages, file paths, branch/commit text from git.
- Dates/numbers/sizes via formatters (`RelativeDateTimeFormatter`, `DateFormatter` with `.dateStyle`, `ByteCountFormatter`), never hand-built strings.

## Safety (hard rules)
- Test mutating git ops (commit, reset, rebase, stash, discard, push, force push, clone, create) **only on throwaway repos under /tmp**, using a local bare repo (`git init --bare`) as the remote.
- **Never** push to a real remote, and never mutate the user's real work repos (the repos listed in the app's sidebar; `CLAUDE.local.md`, not in git, names their folder).
- Destructive UI actions (discard, hard reset, force push, delete branch, drop stash) need an NSAlert confirmation.

## UI audit (required for every UI change)
- Snapshot each screen you touched and check: standard macOS margins (20pt window edges, 8pt between related controls), consistent alignment, nothing under the titlebar/toolbar (safe area), no clipped/truncated text at the 820×500 minimum window size, sensible empty / loading / error states.
- Use standard AppKit + Liquid Glass first: NSTableView/NSOutlineView (`.inset`/`.sourceList` styles), NSSplitViewController, NSToolbar items, popovers, sheets, NSAlert, `bezelStyle = .glass`, NSGlassEffectView. Custom drawing only where AppKit has nothing (graph lanes, diff backgrounds).
- **Sheets/dialogs**: title leading-aligned at top-left (bold), optional secondary line under it; one NSGridView/stack pinned to 20pt margins; label column right-aligned and only as wide as the longest label; title, form, messages and buttons share the same leading edge; primary button bottom-right with `keyEquivalent = "\r"` (default/accent), Cancel to its left (Esc); 20pt above the button row. Warnings/info as a callout: SF Symbol (e.g. `exclamationmark.triangle.fill` systemOrange) + text in labelColor, lists in a small scrollable table — never a coloured paragraph.
- **Toolbar item views**: no `.glass`/bordered bezel inside toolbar items (the toolbar already draws the glass capsule — nesting gives "double glass"); heights match neighbouring items. Before macOS 26 the toolbar draws no capsule, so `ToolbarContentView` adds a rounded fill there.
- **Icon + text**: consistent ~6pt gap between an SF Symbol and its text everywhere (don't rely on default NSButton image+title spacing). Side-by-side controls share the same control size/height.
- **Colour vocabulary for SF Symbols** (user wants colour, not all-black icons — but colour must carry meaning and stay consistent across modules; system colours only so Light/Dark adapt):
  - Branches/refs: current/HEAD `controlAccentColor`, local branch `.systemGreen`, remote branch `.systemPurple`, tag `.systemOrange`, stash `.systemTeal`, worktree `.systemIndigo`, submodule `.systemBrown`, subtree `.systemMint`.
  - File status: added/untracked `.systemGreen`, modified `.systemOrange`, deleted `.systemRed`, renamed/copied `.systemBlue`, conflicted `.systemRed` (warning symbol).
  - Sync: pull/behind `.systemBlue`, push/ahead `.systemOrange`, force push `.systemRed`, fetch `.secondaryLabelColor`, publish `.systemGreen`.
  - GitHub: issue open `.systemGreen`, closed `.systemPurple`; PR open `.systemGreen`, draft `.secondaryLabelColor`, merged `.systemPurple`, closed `.systemRed`; checks pass green / fail red / pending orange.
  - Callouts: warning `.systemOrange`, error `.systemRed`, success `.systemGreen`, info `.systemBlue`.
  - Project types: each `ProjectType` shows its real multicolour brand logo (`ProjectType.icon(side:)`, bundled SVGs in `Stemma/Assets.xcassets/ProjectType`, sources and licences in `Stemma/Vendor/logos-LICENSE.txt`; never downloaded at run time). A black logo needs a `-dark.svg` variant. `.unknown` shows the folder symbol in `.secondaryLabelColor`. A new type needs a logo, a title, a `classify` rule, a test, and a higher `rules` number in `AddRepoBackfill.swift`.
  - Settings pane icons: coloured like System Settings (`.paletteColors`/multicolor), app icons (editors/terminals) use the real `NSWorkspace` app icon.
  - Use `contentTintColor` / `NSImage.SymbolConfiguration(paletteColors:)` / `.multicolor()` / `.hierarchicalColor`. Keep text in label colours; colour the symbol, not the sentence. Toolbar template icons stay monochrome except where state needs colour (sync direction, branch icon accent).
- SF Symbols for all icons (exceptions: project type logos, real app icons); semantic colors only (`.labelColor`, `.secondaryLabelColor`, `.systemGreen`…), so Light/Dark both work.

## Project rules
- Xcode project uses a **synchronized folder** (`Stemma/`): just add `.swift` files, never edit `project.pbxproj`.
- Swift file names must be unique across all folders (one module).
- Default actor isolation is **MainActor**. Background work goes through `Shell`/`GitClient`/`GH` (already `nonisolated`, `@concurrent`). Mark pure parsing helpers `nonisolated` if you call them off-main.
- Window uses `fullSizeContentView`: pin top content to `view.safeAreaLayoutGuide.topAnchor` (scroll views handle it automatically).
- Liquid Glass: use standard components (toolbar, sidebar split item, `NSButton.useGlassBezel()` (never `bezelStyle = .glass` directly), `NSGlassEffectView`, `NSGlassEffectContainerView`, `NSSplitViewItem` accessories). Verify any new AppKit API exists in the SDK before using it:
  `grep -rn "Symbol" $(xcrun --sdk macosx --show-sdk-path)/System/Library/Frameworks/AppKit.framework/Headers`
- Errors: surface to the user (`RepoViewController.present(error:)` or `NSAlert(error:)`), never swallow failures of mutating git operations.
- Backward support: an API newer than macOS 15 needs `if #available` with a fallback that leaves the macOS 27 path as it is (`#if` cannot do this: one binary runs on all systems). An SF Symbol newer than macOS 15 needs a fallback name: check `/System/Library/CoreServices/CoreGlyphs.bundle/Contents/Resources/name_availability.plist`.
- Keep it lean: no protocols with one implementation, no speculative config, no new dependency without the owner's approval.

## Core API (owned by foundation; do not modify — ask instead)
- `Shell.run(exe, args, cwd:, env:, stdin:, onStderrLine:) async throws -> Shell.Result` — env has PATH extended, `GIT_TERMINAL_PROMPT=0`, `GIT_EDITOR=true`, `GIT_OPTIONAL_LOCKS=0`. **Cancelling the calling Task terminates the process** and throws `CancellationError` (use this for Cancel buttons — keep the Task and call `.cancel()`; never pkill).
- `GitClient(url)` / `repo.git`: `run(_ args...) async throws -> String` (throws `GitError` with stderr), `runRaw` (non-throwing on exit code), `GitClient.global(args, cwd:)` (clone, global config), `currentBranch()`, `remoteURL()`, `gitDir()`, `operationState()` (.merge/.rebase/.cherryPick/.revert), `GitClient.githubSlug(fromRemote:)`.
- **Shared models** (`Core/GitModels.swift`): `FileChange` (path, oldPath, index/worktree status, kind, isStaged, hasUnstagedChanges, isConflicted, isUntracked), `StatusSummary` (branch, headSHA, upstream, ahead, behind, files, conflicted), `Commit` (sha, shortSHA, parents, author, email, date, subject, refs), `Branch`, `Stash`, `Worktree`, `Remote`, `ResetMode`. **Do not redeclare these.**
- **Shared ops** (`Core/GitOps.swift`, all on `GitClient`): `status()`, `log(revs, limit:, skip:, extra:)`, `branches()`, `tags()`, `stashes()`, `worktrees()`, `remotes()`, `diff(file:staged:)`, `files(inCommit:)`, `diff(commit:path:)`, `files(inRange:)`, `diff(range:path:)`, `stage/stageAll/unstage/unstageAll`, `commit(message:amend:)`, `discard(_:)` (new files → Trash), `checkout`, `checkoutRemote`, `checkoutDetached`, `createBranch(_:from:checkout:)`, `renameBranch`, `deleteBranch(_:force:)`, `deleteRemoteBranch`, `createTag(_:at:message:)`, `deleteTag`, `pushTag`, `merge(_:noFastForward:)`, `rebase(onto:)`, `cherryPick(_:)`, `revert(_:)`, `reset(to:mode:)`, `continueOperation(_:)`, `abortOperation(_:)`, `stash(message:includeUntracked:)`, `stashPop/Apply/Drop`, `fetch(remote:onProgress:)`, `pull(rebase:onProgress:)`, `push(remote:branch:setUpstream:forceWithLease:onProgress:)`, `addWorktree`, `removeWorktree`.
  After merge/rebase/cherryPick/revert/pull/stashPop throws, check `operationState()` / `status().conflicted` and call `ConflictsSheet.present(repo:on:)`.
  Only add module-private helpers as `extension GitClient` in **your own folder** with a module-prefixed file name; if you need a new general op, ask instead of duplicating.
- `GH.run(args, cwd:)`, `GH.api(path, as:, method:, fields:)` (JSON, snake_case→camelCase, ISO dates), `GH.isInstalled`, `GH.isLoggedIn()`. Auth is gh's own (`gh auth login`). No tokens stored by this app.
- `Repo` (id, path, name, githubSlug?, isPrivate?, projectType, url, git, owner, githubURL). `repo.notifyChanged()` after any mutating op.
- `RepoStore.shared`: `repos`, `add(path:) async throws -> Repo`, `update(_:)`, `remove(_:)`.
- `MainWindowController.repo` / `RepoViewController.repo` — the repo of THIS window (one repo per native window tab; use it for everything shown in a window, `MainWindowController.repo(in: window)` from static helpers). `AppState.repo` is only the key window's repo for window-less code paths. Open repos via `Workspace.shared.open(repo)` (dedupes, opens a tab). Notifications: `.currentRepoDidChange`, `.repoDidChange` (object = repo path), `.repoListDidChange`. Post on main.
- `AppSettings`: `appearance` (+`applyAppearance()`), `editorBundleID`, `shellBundleID`, `autoFetchMinutes`.
- `RepoViewController`: base for tabs. Override `loadView()` + `reload()`; reload runs on repo/state change while visible.
- `DiffView` (NSScrollView): `show(diff:)`, `show(message:)`. `EmptyStateView(symbol:title:subtitle:).center(in:)`.
- `MainWindowController`: `repo`, `select(MainTab)`, `tabs`. Menu items (`MainMenu` in AppDelegate.swift) use nil-targeted selectors. **Implement them in `extension MainWindowController` in your module folder** with `@objc func name(_ sender: Any?)`; an item stays disabled until implemented. Validation is centralized in `MainWindowController.validateMenuItem` (repo actions need a repo, GitHub actions a GitHub repo) — **do not add another `validateMenuItem`**; re-check preconditions inside the action and show an alert.

## Module ownership (edit only your folder; replace the STUB files there)
| Module | Folder | Owns | Menu actions to implement |
|---|---|---|---|
| A Settings & Integrations | `Features/Settings/` | `SettingsWindowController`, `OpenInToolbarButton` | `openInEditor:` `openInTerminal:` `showInFinder:` `viewOnGitHub:` |
| B GitHub | `Features/GitHub/` | `AccountViewController`, typed GitHub API (issues, PRs, comments, create PR) | — |
| C Changes | `Features/Changes/` | `ChangesViewController` | `stashChanges:` `popStash:` |
| D History & Graph | `Features/History/` | `HistoryViewController`, `GraphViewController` | — |
| E Branches & Sync | `Features/Branches/` | `BranchToolbarButton`, `SyncToolbarButton`, `ConflictsSheet` | `push:` `forcePushWithLease:` `pull:` `fetch:` `newBranch:` `renameBranch:` `deleteBranch:` `mergeIntoCurrentBranch:` `rebaseCurrentBranch:` `newTag:` `newWorktree:` |
| F Add Repo | `Features/AddRepo/` | `ProjectType` (+detect), clone/create/add-existing UI | `cloneRepository:` `newRepository:` `addExistingRepository:` |
| G Issues & PRs (wave 2) | `Features/Issues/`, `Features/PullRequests/` | `IssuesViewController`, `PullRequestsViewController`, PR preview | `previewPullRequest:` `createPullRequest:` |

Notes per module: **D** owns the commit context menu in History & Graph (checkout, branch from here, tag here, cherry-pick, revert, reset to here soft/mixed/hard, copy SHA) using Core ops. **E** owns conflict resolution UI and the after-rebase "Force push with lease" state. **B** must run `gh auth setup-git` after sign-in (HTTPS push otherwise fails with `GIT_TERMINAL_PROMPT=0`). git only streams progress to a pipe with `--progress` (Core ops already pass it).

Cross-module calls go only through the type names above (they exist as stubs). Non-GitHub repos (`repo.githubSlug == nil`) show "N/A" in Issues/PRs.
