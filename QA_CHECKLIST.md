# Stemma click-through QA (~15 min)

Setup: `scripts/qa-run.sh` (builds the fixture in `/tmp/stemma-qa`, launches the Debug app with its own repo list and session key `qa`; your real repos and tabs are untouched). Re-run it to reset everything. Build first if needed: `xcodebuild -project Stemma.xcodeproj -scheme Stemma -derivedDataPath build -quiet build`.

Fixture `stemma-demo` (remote = local bare `origin.git`): `main` with 39 commits, tags `v0.1.0` `v0.2.0` `v1.0.0`, stash `!!GitHub_Desktop<main>`, uncommitted work of every kind (modified `README.md`, added `added.txt`, deleted `delete-me.txt`, renamed `old-name.txt`, untracked `untracked.txt` + `notes/`, 3-hunk `multi.txt`, Latin-1 `latin1.txt`, changed `image.png`). Branches: `feature/clean` (merges cleanly), `feature/conflict` (conflicts with main in `conflict-a.txt`, `conflict-b.txt`), `feature/diverged` (ahead 1 / behind 1), `feature/rebase` (2 commits, pushed), `feature/pick` (1 commit "Pick me"), `feature/publish-me` (never pushed), and three `feature/a-very-long-branch-name-…` branches for truncation: one ahead 2, one ahead 2 / behind 3, one behind 2. `origin/main` has one commit you have not fetched. Second repo: `plain-repo` (no remote).

Terminal for verifying: `cd /tmp/stemma-qa/stemma-demo`. When a branch switch asks about uncommitted changes, pick **Bring my changes** unless a step says otherwise.

## 1. Welcome & tabs
- [ ] Launch: Welcome window lists `stemma-demo` and `plain-repo` -> yes, both, with project icons.
- [ ] Double-click `stemma-demo` -> main window opens, Welcome closes, Changes tab shows 9+ files.
- [ ] ⌘N -> Welcome reappears. Double-click `plain-repo` -> second native tab next to the first.
- [ ] ⌘W on the second tab -> it closes, `stemma-demo` stays. Reopen `plain-repo`, quit (⌘Q), run `scripts/qa-run.sh` again (repo ids are fixed, so the saved session still matches) -> both tabs restored, same tab selected.
- [ ] ⌘1..⌘5 switch Changes / History / Graph / Issues / Pull Requests.

## 2. Changes
- [ ] Select `multi.txt` -> diff shows 3 hunks with tick marks in the gutter.
- [ ] Click the tick on one inserted line -> that tick turns off, hunk tick shows mixed, file checkbox shows mixed.
- [ ] Click a hunk-header tick twice -> all lines in the hunk off, then on. Drag over several ticks -> they toggle together.
- [ ] Untick all files (header checkbox), tick only `multi.txt` (it keeps the line tick off), summary "QA partial", Commit -> `git show HEAD:multi.txt` lacks the unticked line, `git diff multi.txt` still shows it.
- [ ] Undo bar appears ("Committed just now") -> click Undo: HEAD returns, summary text restored, files staged again.
- [ ] Select `latin1.txt` -> diff renders `café crème` correctly. Select `image.png` -> image change shown (no crash, no garbage).
- [ ] Select `README.md`, right-click -> Discard Changes… -> confirmation alert -> Discard: file reverts (`git status`). Cancel path leaves it.
- [ ] Right-click `untracked.txt` -> Ignore File -> `.gitignore` gets the entry, file leaves the list.
- [ ] Right-click `multi.txt` diff -> Discard Selected Lines… on unticked lines -> alert, lines removed from file.
- [ ] Repository > Stash All Changes (⌥⌘S) -> "Replace the existing stash?" alert -> Replace: worktree clean, `git stash list` has one entry. A "Stashed Changes" row appears; Repository > Pop Stash (⌥⇧⌘S) restores everything, stash gone.

## 3. History & Graph
- [ ] ⌘2: commits list newest first; select one -> detail pane shows files and diff; branch/tag labels visible.
- [ ] Right-click top commit > Create Tag Here… -> name `qa-tag`, Create -> `git tag -l qa-tag`, tag chip appears on that row.
- [ ] Right-click an older commit > Create Branch Here… `qa/from-history` -> checked out at that commit.
- [ ] Right-click a commit > Revert -> new "Revert …" commit on top (`git log -1`).
- [ ] Right-click a commit > Reset Current Branch to Here > Soft / Mixed / Hard -> Hard asks for confirmation; HEAD moves each time (reset fixture afterwards).
- [ ] Right-click > Copy SHA -> paste in a text field matches `git rev-parse`.
- [ ] ⌘3 Graph, scope "All Branches": lanes drawn, `feature/pick` tip "Pick me" on top. Right-click it > Cherry-pick -> "Pick me" copied onto main, `pick.txt` exists.
- [ ] Scope popup "Current Branch" and a single branch -> list narrows accordingly.

## 4. Sidebar ref menus
- [ ] Sections Branches / Remotes / Tags / Stashes / Worktrees with counts; colours: local green, remote purple, tag orange, stash teal.
- [ ] Filter field "clean" -> only matching refs remain; clear restores.
- [ ] Double-click `feature/publish-me` -> becomes current (`git branch --show-current`).
- [ ] Right-click a local branch -> Checkout / Merge / Rebase / Rename / Delete / Copy Name enabled sensibly (current branch: Checkout, Merge, Delete disabled).
- [ ] Right-click a tag -> Checkout (Detached), Push Tag, Delete…. Right-click the stash -> Restore / Drop (Drop asks confirmation).

## 5. Branch popover & sheets
- [ ] Toolbar branch button -> popover with Branches / Tags / Worktrees segments, ↑/↓ counts (`feature/diverged` shows ↑1 ↓1), filter works.
- [ ] Single-click `feature/pick` -> switches immediately (bring-changes alert first).
- [ ] New Branch… `qa/new-branch` from `main` -> sheet validates (duplicate name shows an error, valid shows green), Create -> checked out.
- [ ] Branch > Rename Branch… -> `qa/renamed`; `git branch` shows it.
- [ ] Branch > Delete Branch… pick `qa/renamed` while on another branch -> confirm alert -> gone. Delete `feature/publish-me` (unmerged) -> extra "isn't fully merged" alert.
- [ ] Back on `main`. Branch > Merge into Current Branch… `feature/clean` -> preview "will merge 1 commit", green check -> Merge: merge commit, `clean.txt` present.
- [ ] Rerun the fixture (`scripts/qa-run.sh`). Merge `feature/conflict` -> preview warns "conflicts in 2 files" with the file list; Merge opens the Conflicts sheet (section 6).
- [ ] Check out `feature/rebase`; Branch > Rebase Current Branch… onto `main` -> clean rebase. Branch label shows ↑/↓; Repository > Force Push with Lease… (⌥⌘P) is offered -> confirm -> `git -C /tmp/stemma-qa/origin.git log -1 feature/rebase` has the rebased commits. A plain Push before that is rejected, not forced.
- [ ] Branch > New Worktree… (new branch `qa/wt`, pick a folder under `/tmp/stemma-qa`) -> worktree appears in popover Worktrees and sidebar; double-click opens it in a new tab; Remove… deletes it after confirmation.

## 6. Conflicts sheet
- [ ] Trigger: on fixture `main`, merge `feature/conflict`. Sheet lists `conflict-a.txt` and `conflict-b.txt`, header names current/incoming branches; Changes tab shows the "Resolve conflicts to continue the merge" banner.
- [ ] `conflict-a.txt` > Use Current -> row disappears; `git show :2:conflict-a.txt` style check: file keeps "main version A".
- [ ] `conflict-b.txt` > Use Incoming -> "branch version B". Sheet shows "All conflicts resolved"; Continue enabled.
- [ ] More (…) menu on a row -> Open in Editor works. Mark as Resolved on a file still containing markers asks "still contains conflict markers".
- [ ] Continue -> merge commit (`git log -1 --format=%P` shows two parents); sheet closes.
- [ ] Rerun fixture, repeat the merge, click Abort… -> confirm -> back to pre-merge state (no MERGE_HEAD, `git status` same as at start).
- [ ] Submodules (sidebar, bottom): right-click the Submodules header -> Add Submodule… (URL + folder) -> row appears, change is staged. A fresh clone shows the row dimmed (not initialized) -> Initialize and Update. Open opens it as its own tab; an orange dot marks a submodule checked out at another commit -> Update to Recorded Commit. Remove Submodule… asks first and stages the removal.
- [ ] Subtrees (sidebar, bottom; needs a clean tree): right-click the Subtrees header -> Add Subtree… (URL, branch, folder, squash) -> files imported as a commit, row appears. Pull from “branch” merges new upstream commits (conflicts open the Conflicts sheet); Push to “branch”… asks first. An existing folder is listed without downloading; Stop Tracking only removes it from the list.
- [ ] Merge editor: in the Conflicts sheet click Merge… on a conflicted text file -> Current / Base / Incoming show the selected conflict; Use Current / Use Incoming / Use Both replace it in the Result (⌘Z undoes), the result is editable by hand; Save and Mark Resolved (⌘↩) is enabled once no conflict is left and stages the file. Disabled for files deleted on one side; binary files show an alert.
- [ ] Interactive rebase (needs a clean tree: commit or stash first): History -> right-click a commit a few below the tip -> Rebase Interactively from Here… -> drag a row, Reword one, Squash one, Drop one -> Rebase (dropping asks first) -> History shows the rewritten commits. Squash on the first row disables Rebase with a message; with uncommitted changes, or across a merge commit, it refuses with an alert.
- [ ] Rebase variant: rebase `feature/conflict` onto `main` -> conflicts -> resolve -> Continue (repeats if the next commit conflicts) -> done. Abort also works.

## 7. Sync
- [ ] Sync button shows fetch state and "last fetched"; Fetch (⇧⌘T) -> `main` becomes behind 1 (`origin/main` had an unfetched commit).
- [ ] Pull (⇧⌘P) with uncommitted changes -> either succeeds or shows a clear error (no silent loss). Stash first, then Pull -> main fast-forwards.
- [ ] Commit something, Push (⌘P) -> `git -C /tmp/stemma-qa/origin.git log -1 main` matches.
- [ ] `feature/publish-me`: button reads Publish Branch -> click -> branch exists on origin and gets an upstream.
- [ ] `feature/diverged`: Pull offers/handles divergence (merge or rebase) without data loss; conflicts open the Conflicts sheet.
- [ ] Auto-fetch: Settings > auto-fetch 1 min, push a commit from another clone to origin (`git clone /tmp/stemma-qa/origin.git /tmp/stemma-qa/other`, commit, push), wait: behind count updates without clicking.

## 8. Settings (⌘,)
- [ ] Appearance Light/Dark/System switches the whole app live.
- [ ] Choose editor and terminal; auto-fetch interval persists after relaunch.

## 9. Open In
- [ ] Toolbar Open-in button and Repository menu: Open in Editor (⇧⌘A), Open in Terminal (⌃`), Show in Finder (⇧⌘F) each open the right app at `/tmp/stemma-qa/stemma-demo`.
- [ ] View on GitHub is disabled on the fixture repos.

## 10. Issues & Pull Requests (GitHub repo)
- [ ] Fixture repos: Issues and Pull Requests tabs show "N/A" (no GitHub remote).
- [ ] Add one of your own throwaway GitHub repos in the real app profile (or `QA_GITHUB_SLUG=owner/name scripts/qa-run.sh` to label the demo repo): Issues list, filter, open an issue, comments render markdown; PRs list, preview a PR, Create Pull Request sheet opens (do not submit on a real repo).

## 11. Dark mode & window size
- [ ] Settings > Dark: Changes, History, Graph, sidebar, diff colours, popover, sheets and alerts are readable; ticks, lane colours and SF Symbol colours keep their meaning.
- [ ] Resize to the 820x500 minimum on each tab and with a sheet open -> nothing clipped under the toolbar, buttons reachable, no overlapping text.
- [ ] Toggle sidebar (⌃⌘S) and full screen (⌃⌘F) -> layout stays correct.

Done when every box is ticked; note failures with the step number.
