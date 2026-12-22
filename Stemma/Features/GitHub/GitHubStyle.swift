import AppKit

// Symbol + colour vocabulary for GitHub objects (CLAUDE.md colour table), for modules showing issues/PRs.

extension NSColor {
    /// "d73a4a" or "#d73a4a" -> colour (nil if malformed). Label colours are fixed hex by design (user-defined on GitHub).
    convenience init?(hex: String) {
        let h = hex.hasPrefix("#") ? String(hex.dropFirst()) : hex
        guard h.count == 6, let v = UInt32(h, radix: 16) else { return nil }
        self.init(srgbRed: CGFloat(v >> 16 & 0xFF) / 255, green: CGFloat(v >> 8 & 0xFF) / 255, blue: CGFloat(v & 0xFF) / 255, alpha: 1)
    }
}

struct GitHubSymbol {
    let name: String
    let color: NSColor
    /// Tinted template image for an NSImageView/cell.
    func image(accessibilityDescription: String? = nil) -> NSImage {
        let base = NSImage(systemSymbolName: name, accessibilityDescription: accessibilityDescription) ?? NSImage()
        return base.withSymbolConfiguration(.init(paletteColors: [color])) ?? base
    }
}

extension GitHubLabel {
    var nsColor: NSColor { NSColor(hex: color) ?? .secondaryLabelColor }
}

extension GitHubIssue {
    var symbol: GitHubSymbol { isOpen ? .init(name: "circle.circle", color: .systemGreen) : .init(name: "checkmark.circle", color: .systemPurple) }
}

extension GitHubPullRequest {
    var symbol: GitHubSymbol {
        switch state {
        case "MERGED": .init(name: "arrow.triangle.merge", color: .systemPurple)
        case "CLOSED": .init(name: "arrow.triangle.pull", color: .systemRed)
        default: isDraft ? .init(name: "arrow.triangle.pull", color: .secondaryLabelColor)
                         : .init(name: "arrow.triangle.pull", color: .systemGreen)
        }
    }
}

extension GitHubChecksSummary.Overall {
    var symbol: GitHubSymbol {
        switch self {
        case .success: .init(name: "checkmark.circle.fill", color: .systemGreen)
        case .failure: .init(name: "xmark.circle.fill", color: .systemRed)
        case .pending: .init(name: "clock.fill", color: .systemOrange)
        }
    }
}
