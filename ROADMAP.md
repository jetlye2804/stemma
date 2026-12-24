# Stemma Roadmap

Lightweight macOS Git client (SourceTree + GitHub Desktop) in Swift, mainly AppKit, macOS 15 minimum (tested on macOS 27 only), Liquid Glass on macOS 26 and later.
Each wave is built by parallel module agents, reviewed by a separate agent, fixed, and merged to `main`.
The module contract (file ownership, core API, UI, safety and localization rules) is in [CLAUDE.md](CLAUDE.md).

Status: ✅ done · 🚧 in progress · ⏳ planned · 💤 backlog (not scheduled)

**Now:** 1.4.0 (34) — the Graph shows an "Uncommitted changes" row on top when the working tree has changes, and branch groups in the Show popup show a set of selected branches together. 1.3.9 (33): in dark mode the icon of the active tab is a lighter accent colour, so it shows clearly on the selection pill. 1.3.8 (32): the minimum system is macOS 15 (was macOS 27), with each newer API behind a run-time check; tested and verified on macOS 27 only. 1.3.7 (31): the editor list shows Grok Build (the new name of Cursor) with its new icon; the pull request alert and the repository switcher say so when the GitHub CLI is not installed. 1.3.6 (30): the icon under the toolbar's glass lens takes the accent colour while the lens is dragged. 1.3.5 (29) was the first public release on GitHub: a repo that breaks while its window tab is in the background no longer brings that tab to the front; each comment in Issues and Pull Requests folds with a chevron; diff highlighting moved from shiki-swift to SwiftHighlight (about 100 times faster in the benchmark); UI suite last run green at 1.1.4 (19/19); next Developer ID signing + notarization.

---

## Wave 0: Foundation ✅
| Item | Status |
|---|---|
| Xcode project (synchronized folders), Swift 6, MainActor default, no dependencies | ✅ |
| Liquid Glass app icon (Stemma tree glyph as vector, Icon Composer `.icon`) | ✅ |
| Core: process runner (cancellable), `git` wrapper, `gh` wrapper | ✅ |
| Core: shared git models + typed ops (status, log, branches, stash, worktree, push, …) with self-check | ✅ |
| Main window: repo sidebar, glass toolbar, view switcher (Changes / History / Graph / Issues / PRs), menus | ✅ |
| Shared UI: diff view, empty states, repo view base class | ✅ |

## Wave 1: Core features ✅
| Module | Features | Status |
|---|---|---|
| A Settings & Integrations | Appearance, auto-fetch interval, editor/terminal choice, git identity and default branch; Open In editor / terminal / Finder / GitHub | ✅ |
| B GitHub | Sign in via `gh auth login` (one-time code), account pane, typed API for issues, PRs, comments, checks, create PR | ✅ |
| C Changes | File list with checkboxes (all or specific files), diff, commit / amend / undo, discard (to Trash), ignore, stash and pop (GitHub Desktop compatible), conflict banner | ✅ |
| D History & Graph | GitHub Desktop-style history, SourceTree-style graph (all / current / specific branch, hashes, author, date and time), commit detail, commit menu (checkout, branch, tag, cherry-pick, revert, reset) | ✅ |
| E Branches & Sync | Branch picker (branches / tags / worktrees), checkout, merge with conflict preview, rebase, rename, delete, tags, worktrees; fetch / pull / push / publish; force push with lease after rebase (safe lease); auto-fetch; conflict resolver (merge / rebase / cherry-pick / stash); interactive rebase from a commit (reorder, reword, squash, fixup, drop); built-in 3-way merge editor (current / base / incoming per conflict, editable result) | ✅ |
| Submodules & Subtrees | Sidebar sections: submodules with state (up to date / not initialized / other commit / conflict), add, open in a tab, update one or all, remove; subtrees: add (optionally squashed), pull, push, track an existing one | ✅ |
| F Add Repository | Clone from GitHub or URL (with progress and cancel), create new (README, .gitignore, publish to GitHub), add existing; project-type detection (iOS, Flutter, Laravel, WordPress, Node, NestJS, Vue, React, …) and private/public badge | ✅ |

## Polish round (from UI feedback) ✅
| Item | Status |
|---|---|
| Sheet layout standard, icon/text spacing, no double glass, matching control heights | ✅ |
| Colour vocabulary for symbols (branches, file status, sync, GitHub states, project types) | ✅ |
| Diff view: roomy layout, GitHub-style line-number gutter, centred text | ✅ |
| Image diffs: Before / After preview with checkerboard, pixel size and file size | ✅ |
| Graph and History: zebra rows, padded headers, centred badges, sensible lane width | ✅ |
| Branch popover: single click switches branch | ✅ |
| Settings redesigned in Xcode style (sidebar + grouped sections) | ✅ |
| SourceTree-style sidebar: Branches, Remotes, Tags, Stashes, Worktrees with right-click actions (checkout, merge, rebase, cherry-pick, push, delete…); branch actions on Graph rows | ✅ |
| Sidebar polish: big sections (e.g. 87 tags) start collapsed, uniform icon sizes, arrow keys navigate the Graph, stash click opens Changes | ✅ |
| Branch list: click jumps the Graph to the branch, double-click checks out | ✅ |
| Localization: every user-facing string through the String Catalog (en-US base), `scripts/sync-strings.sh` to sync | ✅ 533 strings |
| Syntax highlighting in diffs (GitHub Light/Dark themes, background highlighting, layout unchanged). 1.0 to 1.3.4: [shiki-swift](https://github.com/fayazara/shiki-swift), 242 languages, +14 MB. From 1.3.5: [SwiftHighlight](https://github.com/CreatureSurvive/SwiftHighlight) 1.0.0, 33 languages plus close matches for 7 more file types; 2,000 Swift lines take 1.3 ms, not 127 ms | ✅ |

## Wave 1.5: Multi-repo workspace ✅
| Item | Status |
|---|---|
| Welcome window: logo + Clone / New / Add Existing on the left, filterable repo list on the right (Xcode / Paw style); shown at launch with no tabs, after closing the last tab, and via Window › Welcome (⇧⌘1) | ✅ |
| Native macOS window tabs: one tab per repo (no duplicates, focus existing), closable, reorderable, drag out to a window, "+" opens repo picker | ✅ |
| Restore open tabs, order, selected tab and each tab's view (Changes / History / Graph) on relaunch | ✅ |
| Per-window repo context (replaces the single app-wide selection); sidebar shows only the tab's Branches / Remotes / Tags / Stashes / Worktrees / Submodules / Subtrees, filter searches refs | ✅ |

## Wave 2: GitHub exclusives ✅
| Item | Status |
|---|---|
| Issues tab: list (open / closed), labels, assignees, comments, detail | ✅ |
| Pull Requests tab: list (open / draft / merged / closed), checks, review status, comments, files | ✅ |
| Preview pull request before creating (compare branch with base: commits + diff), then create on GitHub | ✅ |
| Non-GitHub repos show "N/A" in Issues and Pull Requests | ✅ |

## Wave 3: Hardening 🚧
| Item | Status |
|---|---|
| Line- and hunk-level commit selection (GitHub Desktop ticks), byte-exact partial staging, safety-reviewed, 468-case check | ✅ |
| Uncommitted-changes count pill on the Changes toolbar icon | ✅ |
| Stable code signing (Apple Development, personal team) so macOS permissions persist | ✅ |
| Worktrees first-class: parent link, "repo · branch" tabs, status rows (changes, ahead/behind, merged), Compare, Merge, Remove + delete branch, Prune, Clean Up Merged Worktrees | ✅ |
| Repo switcher (header ▾): Local / GitHub tabs (remembered), Recent, by owner, worktrees nested, uncommitted dot; GitHub tab lists every repo — cloned ones open, others → Clone | ✅ |
| "What next?" cards under *No local changes* (GitHub Desktop style): Publish branch / Push N commits / Create or View pull request, Open in editor, Show in Finder, View on GitHub; Preview PR ⌥⌘R, Create PR ⌘R | ✅ |
| Sidebar: Branches / Remotes / Tags / Stashes / Worktrees always shown; empty ones start collapsed and expand to a dimmed "No tags" hint | ✅ |
| Create Pull Request sheet: resizable (description box grows), label/text alignment fixed | ✅ |
| Settings › Integrations: "Not Installed" section with Download links (Cursor, Antigravity, Windsurf, Kiro, Trae, Zed, JetBrains IDEs, VSCodium…, iTerm2, Warp, Ghostty, kitty, WezTerm, Alacritty); detection falls back to /Applications/<name>.app | ✅ |
| Polish: bundled 64px logos for not-installed editors/terminals; white state icon on selected issue/PR rows; label pills no longer stretch; zebra rows in PR preview lists; split panes can't collapse (Graph detail reopens); Graph column never truncates its header | ✅ |
| Launch check: "Stemma needs Git" with Install Command Line Tools when only Apple's git stub is present; toolbar branch + sync sections fixed width (no shifting while fetching) | ✅ |
| Clone / New Repository › Publish: HTTPS or SSH (remembered, first default from `gh config get git_protocol`); SSH clones run non-interactively | ✅ |
| Huge diffs (>50k lines, e.g. a 1,339-file PR) show "too large… Show Anyway" instead of freezing; PR preview Files tab opens on the first file; liquid Commits/Files picker | ✅ |
| Dark mode + 820×500 audit across all screens and sheets; consistent rounded fields and form labels | ✅ |
| Performance on huge repos (150k commits, 60k files): 76 s → 0.7 s large diffs, shared `git status`, skip unchanged reloads, off-main parsing | ✅ |
| Real GitHub QA on a scratch repo (create PR incl. draft/duplicate, issues, ETag 304s, PR states, checkout, publish) — all pass | ✅ |
| UI test suite (19 tests) + QA_CHECKLIST.md + fixture scripts | ✅ 19/19 green (~3.5 min); found + fixed: dead branch-button clicks, commit subjects + toolbar buttons missing from VoiceOver |
| Issues/PRs: Rendered/Raw markdown (GitHub HTML), inline images, avatars, disk cache with ETag (304s don't use rate limit), capsule filter control, left-aligned PR metadata | ✅ |
| Background window tabs do not reload and do not show error sheets until selected (a sheet brought the tab to the front); self-check `scripts/qa-bgerror.sh` | ✅ |
| Issues/PRs: each comment folds and unfolds with a chevron at the top right (no page JavaScript) | ✅ |
| Toolbar tabs: while the glass lens is dragged, the part of each icon under the lens takes the accent colour, like an iOS tab bar (AppKit does not do this; the lens position is worked out from the press point and the drag distance, checked on screen recordings) | ✅ |

### QA
| QA item | Status |
|---|---|
| Mutating actions click-through (commit, partial line commit, undo, stash/pop, switch branch ×2, new branch, merge, conflict resolve, cherry-pick, tag) | ✅ automated — 19 UI tests on throwaway repos, 19/19 green |
| GitHub flows (create PR incl. draft/duplicate, check out PR branch, publish, issues, ETag cache) on a scratch GitHub repo | ✅ |
| Tab flows: open second repo tab, close, relaunch restores | ✅ automated |
| Tab flows: reorder / drag-out / two windows side by side / Dock reopen / Welcome keyboard + context menu | ⏳ manual ([QA_CHECKLIST.md](QA_CHECKLIST.md)) |
| Dark mode + 820×500 visual audit (snapshots now support `-appearance dark`) | ✅ |
| Performance on very large repos (150k commits, 60k files, 1,339-file PR diff) | ✅ |
| Manual 15-minute pass of QA_CHECKLIST.md on the release build | ⏳ |
| Release build: ad-hoc signed (`build/Stemma.app`, Apple Silicon) | ✅ |
| Developer ID signing + notarization for sharing without Gatekeeper warnings | ⏳ needs a Developer ID certificate in Xcode |

## Backlog 💤
- OAuth App sign-in as an alternative to `gh`
