import AppKit
import Foundation

public enum StatusBarRenderer {
    /// Applies a crisp `93% •` (with optional leading template provider glyph) to an `NSStatusBarButton`.
    @MainActor
    public static func configure(
        button: NSStatusBarButton,
        provider: SubscriptionProvider?,
        percentText: String,
        health: QuotaHealthLevel,
        showGlyph: Bool,
        tooltip: String
    ) {
        button.toolTip = tooltip

        if showGlyph {
            let symbolName = provider?.symbolName ?? "gauge.with.dots.needle.67percent"
            let config = NSImage.SymbolConfiguration(pointSize: 12.5, weight: .medium)
            if let symbol = NSImage(systemSymbolName: symbolName, accessibilityDescription: provider?.displayName ?? "AI Usage")?
                .withSymbolConfiguration(config) {
                symbol.isTemplate = true
                button.image = symbol
                button.imagePosition = .imageLeading
                button.imageHugsTitle = true
            } else {
                button.image = nil
            }
        } else {
            button.image = nil
        }

        let font = NSFont.monospacedDigitSystemFont(ofSize: 13, weight: .semibold)
        let title = NSMutableAttributedString(
            string: percentText,
            attributes: [
                .font: font,
                .baselineOffset: 0
            ]
        )

        // Append a crisp colored status dot (non-template image so it stays green/amber/red).
        let spacer = NSAttributedString(string: " ", attributes: [.font: NSFont.systemFont(ofSize: 4)])
        title.append(spacer)

        let dotAttachment = NSTextAttachment()
        dotAttachment.image = makeDotImage(color: health.nsDotColor, diameter: 5.5)
        dotAttachment.bounds = CGRect(x: 0, y: 2.2, width: 5.5, height: 5.5)
        title.append(NSAttributedString(attachment: dotAttachment))

        button.attributedTitle = title
    }

    private static func makeDotImage(color: NSColor, diameter: CGFloat) -> NSImage {
        let size = NSSize(width: diameter, height: diameter)
        let image = NSImage(size: size, flipped: false) { rect in
            color.setFill()
            NSBezierPath(ovalIn: rect).fill()
            return true
        }
        image.isTemplate = false
        return image
    }
}
