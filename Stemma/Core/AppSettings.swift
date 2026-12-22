import AppKit

/// App preferences in UserDefaults. Git identity (name/email/default branch) lives in global git config, not here.
enum AppSettings {
    private static let d = UserDefaults.standard

    enum Appearance: String, CaseIterable { case system, light, dark }

    static var appearance: Appearance {
        get { Appearance(rawValue: d.string(forKey: "appearance") ?? "") ?? .system }
        set { d.set(newValue.rawValue, forKey: "appearance"); applyAppearance() }
    }

    /// Bundle identifier of the preferred code editor (e.g. com.microsoft.VSCode). Nil = not chosen.
    static var editorBundleID: String? {
        get { d.string(forKey: "editorBundleID") }
        set { d.set(newValue, forKey: "editorBundleID") }
    }

    /// Bundle identifier of the preferred terminal (e.g. com.apple.Terminal, com.googlecode.iterm2).
    static var shellBundleID: String {
        get { d.string(forKey: "shellBundleID") ?? "com.apple.Terminal" }
        set { d.set(newValue, forKey: "shellBundleID") }
    }

    /// Background fetch interval in minutes; 0 disables.
    static var autoFetchMinutes: Int {
        get { d.object(forKey: "autoFetchMinutes") as? Int ?? 5 }
        set { d.set(newValue, forKey: "autoFetchMinutes") }
    }

    static var lastSelectedRepoID: String? {
        get { d.string(forKey: "lastSelectedRepoID") }
        set { d.set(newValue, forKey: "lastSelectedRepoID") }
    }

    static func applyAppearance() {
        switch appearance {
        case .system: NSApp.appearance = nil
        case .light: NSApp.appearance = NSAppearance(named: .aqua)
        case .dark: NSApp.appearance = NSAppearance(named: .darkAqua)
        }
    }
}
