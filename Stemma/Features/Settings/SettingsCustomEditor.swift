import AppKit

/// User-defined editor (Settings › Integrations › Custom…): an app bundle or an executable plus arguments,
/// where `%TARGET_PATH%` is replaced with the folder or file to open. Selected when `editorBundleID == CustomEditor.id`.
enum CustomEditor {
    static let id = "custom"
    nonisolated static let placeholder = "%TARGET_PATH%"
    private static let d = UserDefaults.standard

    static var path: String {
        get { d.string(forKey: "customEditorPath") ?? "" }
        set { d.set(newValue, forKey: "customEditorPath") }
    }
    static var arguments: String {
        get { d.string(forKey: "customEditorArgs") ?? placeholder }
        set { d.set(newValue, forKey: "customEditorArgs") }
    }

    static var isSelected: Bool { AppSettings.editorBundleID == id && !path.isEmpty }
    static var isApp: Bool { path.hasSuffix(".app") }
    static var name: String { (FileManager.default.displayName(atPath: path) as NSString).deletingPathExtension }

    static func icon(size: CGFloat) -> NSImage {
        let i = FileManager.default.fileExists(atPath: path) ? NSWorkspace.shared.icon(forFile: path)
            : NSImage(systemSymbolName: "terminal", accessibilityDescription: nil) ?? NSImage()
        i.size = NSSize(width: size, height: size)
        return i
    }

    /// Arguments split on whitespace with `%TARGET_PATH%` substituted inside each token (so a path with spaces stays one argument).
    /// ponytail: no shell-style quoting; add a quote-aware tokenizer if someone needs an argument containing spaces.
    nonisolated static func expand(_ args: String, target: String) -> [String] {
        args.split(whereSeparator: \.isWhitespace).map { $0.replacingOccurrences(of: placeholder, with: target) }
    }

    /// Opens `target` (repo folder or a file) with the custom editor; shows an alert on failure.
    static func open(_ target: URL, window: NSWindow?) {
        let fail: (String) -> Void = { message in
            Alerts.show(String(localized: "Couldn't open the custom editor", comment: "Alert title"), message, on: window)
        }
        guard FileManager.default.fileExists(atPath: path) else {
            return fail(String(localized: "“\(path)” doesn't exist. Choose the editor again in Settings > Integrations.", comment: "Alert message; editor path"))
        }
        let args = expand(arguments, target: target.path)
        if isApp {   // documents go to the app; any other arguments are passed on its command line
            let cfg = NSWorkspace.OpenConfiguration()
            cfg.arguments = args.filter { $0 != target.path }
            let docs = args.contains(target.path) ? [target] : []
            Task {
                do {
                    if docs.isEmpty { try await NSWorkspace.shared.openApplication(at: URL(fileURLWithPath: path), configuration: cfg) }
                    else { try await NSWorkspace.shared.open(docs, withApplicationAt: URL(fileURLWithPath: path), configuration: cfg) }
                } catch { fail(error.localizedDescription) }
            }
            return
        }
        guard FileManager.default.isExecutableFile(atPath: path) else {
            return fail(String(localized: "“\(path)” isn't an app or an executable file.", comment: "Alert message; editor path"))
        }
        let p = Process()   // fire and forget: GUI launchers (code, cursor, subl…) return at once
        p.executableURL = URL(fileURLWithPath: path)
        p.arguments = args
        var isDir: ObjCBool = false
        FileManager.default.fileExists(atPath: target.path, isDirectory: &isDir)
        p.currentDirectoryURL = isDir.boolValue ? target : target.deletingLastPathComponent()
        p.environment = Shell.environment   // GUI apps get a minimal PATH; launcher scripts may need node, brew tools…
        do { try p.run() } catch { fail(error.localizedDescription) }
    }
}
