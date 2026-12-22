import AppKit

extension NSButton {
    /// Copy-button feedback: a green checkmark for a moment (announced to VoiceOver), then the original icon again.
    func flashCopied() {
        guard contentTintColor != .systemGreen else { return }   // already showing the checkmark
        let copied = String(localized: "Copied", comment: "Feedback after a copy button is clicked")
        let (oldImage, oldTint) = (image, contentTintColor)
        image = NSImage(systemSymbolName: "checkmark", accessibilityDescription: copied)
        contentTintColor = .systemGreen
        NSAccessibility.post(element: self, notification: .announcementRequested, userInfo: [.announcement: copied])
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self] in
            self?.image = oldImage
            self?.contentTintColor = oldTint
        }
    }
}
