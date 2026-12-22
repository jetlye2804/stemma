import AppKit

extension NSButton {
    /// Liquid Glass bezel on macOS 26 and later. An older system keeps the standard bezel that the button already has.
    func useGlassBezel() {
        if #available(macOS 26.0, *) { bezelStyle = .glass }
    }
}
