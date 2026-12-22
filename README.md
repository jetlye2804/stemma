# Stemma

Stemma is a native Git client for macOS. It combines the daily workflow of GitHub Desktop with the commit graph and sidebar of Sourcetree.

![The Graph view of Stemma on a demo repository: the sidebar with branches, remotes and tags, and the commit graph](docs/screenshot-graph.png)

Current version: 1.3.4 (28). Download it from the [Releases page](https://github.com/jetlye2804/stemma/releases/latest). The build is not notarized, so macOS blocks the first open. The [Install](#install) section shows how to open it.

## Why Stemma exists

I use GitHub Desktop and Sourcetree, and I wanted one app that has the good parts of both.

- **GitHub Desktop** has a clear workflow, but it is an [Electron app](https://github.blog/engineering/architecture-optimization/how-four-native-developers-wrote-an-electron-app/) written in TypeScript and React. An Electron app includes its own copy of the Chromium browser and Node.js. In my use, that means three problems: the app uses a lot of memory, it starts slowly, and the app file is large. I wanted a native Mac app. Stemma.app is 28 MB, and the download is 10 MB.
- **Sourcetree** is a native Mac app, and Atlassian still releases updates for it. But each release in 2026 is a minor release with bug fixes and security fixes. The [release notes](https://product-downloads.atlassian.com/software/sourcetree/ReleaseNotes/Sourcetree_4.2.21.html) show no adoption of Liquid Glass, and the interface looks dated on current macOS. In my opinion the app is also heavy to use.

Stemma is not affiliated with GitHub or Atlassian.

## Features

- **Changes**: select files, hunks or single lines for a commit. Commit, amend, undo, discard (to the Trash), ignore, stash and pop.
- **History and Graph**: a GitHub Desktop style history and a Sourcetree style graph. The commit menu has checkout, branch, tag, cherry-pick, revert and reset.
- **Branches and sync**: fetch, pull, push, publish, and force push with lease. Merge with a conflict preview, rebase, and interactive rebase (reorder, reword, squash, fixup, drop).
- **Conflicts**: a 3-way merge editor that shows current, base and incoming text, with a result you can edit.
- **Sidebar**: branches, remotes, tags, stashes, worktrees, submodules and subtrees, each with right-click actions.
- **GitHub**: issues and pull requests with comments, checks and review status. You can preview a pull request before you create it.
- **Diffs**: syntax highlighting, image diffs with a before and after preview, and a guard for very large diffs.
- **Multiple repositories**: one native window tab for each repository. Stemma restores your tabs when it starts.
- **Add a repository**: clone from GitHub or a URL, create a new repository, or add an existing folder. Stemma detects the project type and shows its logo.
- **Languages**: English, Simplified Chinese and Traditional Chinese.
- **Appearance**: Light and Dark.

## Requirements

- macOS 27 or later. macOS 27 runs only on Apple silicon, and Stemma builds for arm64 only.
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

- **Swift 6 and AppKit only.** The app does not use SwiftUI or Mac Catalyst.
- **Liquid Glass in the full interface**, through standard AppKit components: the toolbar, the sidebar, glass buttons and glass effect views. Icons are SF Symbols.
- **Git through the `git` command line** and GitHub through `gh`. Stemma has no Git library of its own.
- **One Swift package**, added through Swift Package Manager in Xcode: [shiki-swift](https://github.com/fayazara/shiki-swift) 0.1.2 (MIT, pinned to the exact version), for syntax highlighting in diffs.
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
- **Manual QA**: `scripts/qa-run.sh` builds a test repository under `/tmp/stemma-qa` and starts the Debug app on it. Your own repository list stays unchanged. [QA_CHECKLIST.md](QA_CHECKLIST.md) lists the steps.

## Roadmap

The next step is Developer ID signing and notarization, so that the release build opens without the Gatekeeper block. The full plan is in [ROADMAP.md](ROADMAP.md).

## License

Stemma is available under the [MIT License](LICENSE).

The MIT License of Stemma does not apply to the third-party parts:

- mermaid.js has the MIT License of its own authors. The text is in [mermaid-LICENSE.txt](Stemma/Vendor/mermaid-LICENSE.txt).
- shiki-swift has the MIT License of its own author. Xcode downloads it as a Swift package, and the license is in its repository.
- The project type logos are trademarks of their owners. [logos-LICENSE.txt](Stemma/Vendor/logos-LICENSE.txt) gives the source and license of each set.
- The editor and terminal icons in `Stemma/AppIcons` are the property of their owners. Stemma shows them only to identify an app.
