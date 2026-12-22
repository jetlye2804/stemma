import AppKit

/// Launch check: Stemma runs the git command-line tool. On a fresh Mac `/usr/bin/git` is only Apple's stub until the
/// Command Line Tools (or Xcode) are installed, so say so up front instead of failing every git call.
@MainActor enum GitCheck {
    #if DEBUG
    static var debugWindow: NSWindow?
    #endif
    /// True when a real git is available (Homebrew / Command Line Tools / Xcode).
    nonisolated static func gitAvailable() async -> Bool {
        #if DEBUG
        if UserDefaults.standard.bool(forKey: "simulateNoGit") { return false }
        #endif
        let exe = GitClient.executable
        guard FileManager.default.isExecutableFile(atPath: exe) else { return false }
        guard exe == "/usr/bin/git" else { return true }   // Homebrew or another real install
        // The stub works once a developer directory exists (Command Line Tools or Xcode).
        return (try? await Shell.run("/usr/bin/xcode-select", ["-p"]))?.status == 0
    }

    static func checkAtLaunch() {
        Task {
            guard await !gitAvailable() else { return }
            let alert = NSAlert()
            alert.alertStyle = .warning
            alert.messageText = String(localized: "Stemma needs Git", comment: "Launch alert title when git is not installed")
            alert.informativeText = String(localized: "Git comes with Apple's Command Line Tools. Install them (it takes a few minutes), then reopen Stemma. If you use Homebrew, “brew install git” works too.",
                                           comment: "Launch alert text when git is not installed")
            alert.addButton(withTitle: String(localized: "Install Command Line Tools", comment: "Launch alert button: run xcode-select --install"))
            alert.addButton(withTitle: String(localized: "Later", comment: "Launch alert button"))
            #if DEBUG
            if UserDefaults.standard.string(forKey: "snapshotShow") == "gitcheck" {   // snapshot: no modal loop (it would block the capture)
                alert.layout(); alert.window.center(); alert.window.makeKeyAndOrderFront(nil); debugWindow = alert.window
                return
            }
            #endif
            if alert.runModal() == .alertFirstButtonReturn {
                _ = try? await Shell.run("/usr/bin/xcode-select", ["--install"])   // opens Apple's installer dialog
            }
        }
    }
}
