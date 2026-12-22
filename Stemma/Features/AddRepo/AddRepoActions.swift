import AppKit

/// Entry points for File › Clone / New / Add Existing Repository…, usable from any window (main window or Welcome).
/// The resulting repo opens as a new tab (or focuses its existing tab).
enum AddRepoFlow {
    static func clone(on window: NSWindow?, prefill: String? = nil) {
        let sheet = AddRepoCloneSheet()
        sheet.prefill = prefill
        present(sheet, on: window)
    }

    static func create(on window: NSWindow?) { present(AddRepoNewSheet(), on: window) }

    private static func present(_ sheet: AddRepoSheetController, on window: NSWindow?) {
        guard let host = window?.contentViewController else { return }
        sheet.onFinish = { Workspace.shared.open($0) }
        host.presentAsSheet(sheet)
    }

    static func addExisting(on window: NSWindow?) {
        guard let window else { return }
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = true
        panel.message = String(localized: "Choose one or more folders containing a Git repository", comment: "User-visible text")
        panel.prompt = String(localized: "Add", comment: "Open panel confirm button")
        panel.directoryURL = URL(fileURLWithPath: AddRepoSheetController.lastParent)
        panel.beginSheetModal(for: window) { response in
            guard response == .OK else { return }
            let urls = panel.urls
            Task { await addExisting(urls, on: window) }
        }
    }

    private static func addExisting(_ urls: [URL], on window: NSWindow) async {
        var added: [Repo] = []
        for url in urls {
            do {
                added.append(try await RepoStore.shared.add(path: url.path))
            } catch {
                // Offer `git init` only when the folder is genuinely not a repository; surface anything else.
                let probe = try? await GitClient(url).runRaw(["rev-parse", "--is-inside-work-tree"])
                guard let probe, probe.status != 0, probe.err.contains("not a git repository") else {
                    await Alerts.ask(error.localizedDescription, on: window)
                    continue
                }
                guard await Alerts.ask(String(localized: "“\(url.lastPathComponent)” is not a Git repository", comment: "Alert title; folder name"),
                                       String(localized: "Create a repository here, or skip this folder.", comment: "Alert message"),
                                       buttons: [String(localized: "Create Repository", comment: "Button title"), String(localized: "Skip", comment: "Button title")], on: window) == 0 else { continue }
                do {
                    try await GitClient(url).run("init", "-q")
                    added.append(try await RepoStore.shared.add(path: url.path))
                } catch {
                    await Alerts.ask(error.localizedDescription, on: window)
                }
            }
        }
        for r in added { Workspace.shared.open(r) }
    }
}

/// Menu actions on the main window (the Welcome window and the app delegate forward the same actions).
extension MainWindowController {
    @objc func cloneRepository(_ sender: Any?) { AddRepoFlow.clone(on: window) }
    @objc func newRepository(_ sender: Any?) { AddRepoFlow.create(on: window) }
    @objc func addExistingRepository(_ sender: Any?) { AddRepoFlow.addExisting(on: window) }
}
