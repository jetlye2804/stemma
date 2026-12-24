# Stemma

**English** · [简体中文](README.zh-CN.md) · [繁體中文](README.zh-TW.md)

Stemma is a native Git client for macOS. It combines the daily workflow of GitHub Desktop with the commit graph and sidebar of Sourcetree.

![The Graph view of Stemma on a demo repository: the sidebar with branches, remotes and tags, and the commit graph](docs/screenshot-graph.png)

Current version: 1.3.9 (33). Download it from the [Releases page](https://github.com/jetlye2804/stemma/releases/latest). The build is not notarized, so macOS blocks the first open. The [Install](#install) section shows how to open it.

## Why Stemma exists

I use GitHub Desktop and Sourcetree, and I wanted one native Mac app that has the good parts of both. The numbers below are measurements, and the [Measurements](#measurements) section shows how I made them.

### GitHub Desktop

GitHub Desktop has a clear workflow, but it is an [Electron app](https://github.blog/engineering/architecture-optimization/how-four-native-developers-wrote-an-electron-app/) written in TypeScript and React. An Electron app includes its own copy of the Chromium browser and Node.js. That has three costs:

- **Memory**: GitHub Desktop 4.0.1 runs as 4 processes that use about 168 MB after start. Stemma runs as 1 process that uses about 33 MB.
- **Start time**: the first window of GitHub Desktop is on screen after about 0.79 seconds. The first window of Stemma is on screen after about 0.26 seconds.
- **Size**: the GitHub Desktop download is 556 MB, and the app is 1.2 GB on disk. The Stemma download is 8.0 MB, and the app is 15 MB on disk.

### Sourcetree

Sourcetree is a native AppKit app, and Atlassian still releases updates for it. These are the facts that made me want something newer:

- **Only maintenance releases**: each release in 2026 is a "Minor Release" with bug fixes and security fixes, as the [release notes](https://product-downloads.atlassian.com/software/sourcetree/ReleaseNotes/Sourcetree_4.2.21.html) show.
- **No Liquid Glass**: the release notes show no adoption of Liquid Glass. The only visual change in 2026 is a new app icon.
- **An old baseline**: Sourcetree 4.2.21 still supports macOS 10.15, which Apple released in 2019.
- **Size**: the download is 72 MB, and the app is 180 MB on disk. That is about 12 times the size of Stemma.

Sourcetree is not heavy on memory: after start it uses 34 MB, about the same as Stemma. Its first window is on screen after about 0.45 seconds.

One part is my opinion and not a measurement: the Sourcetree interface looks dated on current macOS.

### Measurements

| | Stemma 1.3.6 | GitHub Desktop 4.0.1 | Sourcetree 4.2.21 |
|---|---|---|---|
| Technology | Swift, AppKit | Electron, TypeScript, React | AppKit |
| Download size | 8.0 MB | 556 MB | 72 MB |
| App size on disk | 15 MB | 1.2 GB | 180 MB |
| Processes after start | 1 | 4 | 1 |
| Memory after start | 33 MB | 168 MB | 34 MB |
| Time to the first window | 0.26 s | 0.79 s | 0.45 s |
| Minimum macOS | 27 | 13 | 10.15 |

How I measured, on 2026-12-22:

- The Mac has an Apple M4 Pro chip, 24 GB of memory and macOS 27.3.
- I started each app three times with an empty profile and no repository open. The table shows the middle value of the three runs.
- "Time to the first window" is the time from process start until the first window is on screen.
- "Memory" is the physical footprint that the macOS `footprint` tool reports, 15 seconds after start. For GitHub Desktop it is the sum of its 4 processes.
- The first of the three starts of GitHub Desktop was the slowest (3.4 seconds) and used the most memory (300 MB).
- The Stemma sizes are of the 1.3.6 release. The Stemma memory and time values are of 1.3.5, which has the same code except for one toolbar change.
- GitHub Desktop has an option for an empty profile folder. For Sourcetree I used a temporary home folder as the empty profile.
- GitHub Desktop includes its own Git (683 MB) and the Copilot CLI (194 MB). The Electron framework is 301 MB. Stemma uses the Git that is on your Mac.

Stemma is not affiliated with GitHub or Atlassian.

## Features

- **Changes**: select files, hunks or single lines for a commit. Commit, amend, undo, discard (to the Trash), ignore, stash and pop.
- **History and Graph**: a GitHub Desktop style history and a Sourcetree style graph. The commit menu has checkout, branch, tag, cherry-pick, revert and reset. The graph shows an "Uncommitted changes" row on top, and branch groups show a set of branches that you select together.
- **Branches and sync**: fetch, pull, push, publish, and force push with lease. Merge with a conflict preview, rebase, and interactive rebase (reorder, reword, squash, fixup, drop).
- **Conflicts**: a 3-way merge editor that shows current, base and incoming text, with a result you can edit.
- **Sidebar**: branches, remotes, tags, stashes, worktrees, submodules and subtrees, each with right-click actions.
- **GitHub**: issues and pull requests with comments, checks and review status. You can fold each comment, and you can preview a pull request before you create it.
- **Diffs**: syntax highlighting for 33 languages, image diffs with a before and after preview, and a guard for very large diffs.
- **Multiple repositories**: one native window tab for each repository. Stemma restores your tabs when it starts.
- **Add a repository**: clone from GitHub or a URL, create a new repository, or add an existing folder. Stemma detects the project type and shows its logo.
- **Languages**: English, Simplified Chinese and Traditional Chinese.
- **Appearance**: Light, Dark, or the same as the system setting.

## Requirements

- macOS 15 Sequoia or later, on a Mac with Apple silicon. Stemma builds for arm64 only, so an Intel Mac cannot run it.
- **Tested and verified on macOS 27 only.** The source builds for macOS 26 Tahoe and macOS 15 Sequoia, but I did not test or verify Stemma on these two systems.
- Liquid Glass shows on macOS 26 and later. On macOS 15, Stemma shows the standard controls of that system.
- Version 1.3.7 and older versions need macOS 27.
- Git, from Apple's Command Line Tools or from Homebrew. Stemma tells you when it starts if Git is missing.
- The [GitHub CLI](https://cli.github.com) (`gh`) for the GitHub features: sign-in, issues, pull requests and publish. It is optional. Stemma uses the login that `gh` holds and stores no tokens.
- Xcode 27, only if you build the app from source.

## Install

Apple did not notarize the release build. It has an ad hoc signature, not a Developer ID signature. macOS Gatekeeper blocks such an app the first time you open it, so you must allow it one time.

1. Download `Stemma-<version>.zip` from the [Releases page](https://github.com/jetlye2804/stemma/releases/latest).
2. Open the zip file, then move `Stemma.app` to your Applications folder.
3. Open Stemma. macOS shows a message that Apple could not verify the app. Click **Done**.
4. Open **System Settings › Privacy & Security** and scroll to **Security**.
5. Click **Open Anyway** next to the message about Stemma. This button stays for about one hour after step 3.
6. Click **Open Anyway** again in the dialog, then enter your password or use Touch ID.

After that, Stemma opens normally. You repeat these steps only when you download a new version.

As an alternative to steps 3 to 6, remove the quarantine attribute in Terminal:

```sh
xattr -dr com.apple.quarantine /Applications/Stemma.app
```

Do this only for a copy that you downloaded from the Releases page of this repository. If you prefer not to allow a build that Apple did not verify, build the app from source.

## Build from source

```sh
git clone https://github.com/jetlye2804/stemma.git
cd stemma
xcodebuild -project Stemma.xcodeproj -scheme Stemma -configuration Release \
  -derivedDataPath build CODE_SIGN_IDENTITY=- DEVELOPMENT_TEAM= -quiet build
open build/Build/Products/Release/Stemma.app
```

The project uses manual signing with my development team. The two overrides in the command sign the app ad hoc, so you do not need my certificate. As an alternative, open `Stemma.xcodeproj` in Xcode and select your own team.

## Technology

- **Swift 6 and AppKit.** No Stemma source file uses SwiftUI, and the app does not use Mac Catalyst or UIKit.
- **Liquid Glass in the full interface** on macOS 26 and later, through standard AppKit components: the toolbar, the sidebar, glass buttons and glass effect views. Icons are SF Symbols.
- **Git through the `git` command line** and GitHub through `gh`. Stemma has no Git library of its own.
- **One Swift package**, added through Swift Package Manager: [SwiftHighlight](https://github.com/CreatureSurvive/SwiftHighlight) 1.0.0 (MIT, pinned to the exact version), for syntax highlighting in diffs. This package links SwiftUI.
- **One bundled script**: [mermaid.js](https://github.com/mermaid-js/mermaid) 12.4.0 (MIT), which draws Mermaid diagrams in issue and pull request text. Stemma does not load it from a network.
- About 19,000 lines of Swift in 104 files.

## Built with Claude Code

[Claude Code](https://claude.com/claude-code) wrote all of the code in this repository. For each wave of work, parallel agents built one module each, and a separate agent reviewed the result before the merge to `main`.

- [CLAUDE.md](CLAUDE.md) holds the rules that the agents follow: module ownership, the core API, and the UI, safety and localization rules.
- [ROADMAP.md](ROADMAP.md) shows each wave and its status.

## Tests

- **Self-checks** in [Tests/](Tests/) are small command-line programs. They run Git operations only on temporary repositories under `/tmp`. The first lines of each `main.swift` show the command to run it. For example:

  ```sh
  swiftc -o /tmp/corecheck Stemma/Core/{Shell,Git,GitModels,GitOps,GH}.swift Tests/CoreCheck/main.swift && /tmp/corecheck
  ```

- **UI tests** are in [UITests/](UITests/).
- **Background tab check**: `scripts/qa-bgerror.sh` checks that a repository that breaks in a background tab does not open an error sheet.
- **Manual QA**: `scripts/qa-run.sh` builds a test repository under `/tmp/stemma-qa` and starts the Debug app on it. Your own repository list stays unchanged. [QA_CHECKLIST.md](QA_CHECKLIST.md) lists the steps.

## Roadmap

The next step is Developer ID signing and notarization, so that the release build opens without the Gatekeeper block. The full plan is in [ROADMAP.md](ROADMAP.md).

## License

Stemma is available under the [MIT License](LICENSE).

The MIT License of Stemma does not apply to the third-party parts:

- mermaid.js has the MIT License of its own authors. The text is in [mermaid-LICENSE.txt](Stemma/Vendor/mermaid-LICENSE.txt).
- SwiftHighlight has the MIT License of its own author. The text is in [SwiftHighlight-LICENSE.txt](Stemma/Vendor/SwiftHighlight-LICENSE.txt).
- The project type logos are trademarks of their owners. [logos-LICENSE.txt](Stemma/Vendor/logos-LICENSE.txt) gives the source and license of each set.
- The editor and terminal icons in `Stemma/AppIcons` are the property of their owners. Stemma shows them only to identify an app.
