import AppKit

/// Shared "Remove repository" confirmation: drop it from Stemma only, or also move its folder to the Trash.
@MainActor enum RepoRemoval {
    /// `removed` runs after the repo left the list (either choice); nothing happens on Cancel or a failed trash.
    static func confirm(_ repo: Repo, window: NSWindow?, removed: @escaping () -> Void = {}) {
        let alert = NSAlert()
        alert.messageText = String(localized: "Remove “\(repo.name)” from Stemma?", comment: "Alert title; repository name")
        alert.informativeText = String(localized: "Remove keeps the folder on disk. Remove and Move to Trash also moves \((repo.path as NSString).abbreviatingWithTildeInPath) to the Trash, including uncommitted changes and untracked files.", comment: "Alert text for removing a repository; folder path")
        alert.addButton(withTitle: String(localized: "Remove", comment: "Alert button: remove repo from the list only"))
        let trash = alert.addButton(withTitle: String(localized: "Remove and Move to Trash", comment: "Alert button: remove repo and trash its folder"))
        trash.hasDestructiveAction = true
        alert.addButton(withTitle: String(localized: "Cancel", comment: "Alert button")).keyEquivalent = "\u{1b}"
        let handle: (NSApplication.ModalResponse) -> Void = { response in
            switch response {
            case .alertFirstButtonReturn:
                Workspace.shared.close(repo)
                RepoStore.shared.remove(repo)
                removed()
            case .alertSecondButtonReturn:
                do { try FileManager.default.trashItem(at: repo.url, resultingItemURL: nil) }
                catch {   // keep it in the list if the folder couldn't be trashed
                    Alerts.show(error, on: window?.isVisible == true ? window : nil)
                    return
                }
                Workspace.shared.close(repo)
                RepoStore.shared.remove(repo)
                removed()
            default: break
            }
        }
        if let window { alert.beginSheetModal(for: window, completionHandler: handle) } else { handle(alert.runModal()) }
    }
}
