import UIKit

/// Arca Design System — Pure UIKit, Apple native system blue & semantic neutral palette.
/// Zero custom brand greens, zero fake glass effects; adapts automatically to Light & Dark Mode.
@MainActor
enum ArcaTheme {

    // MARK: - Apple Semantic Palette

    /// Primary Arca tech-blue accent (Apple native systemBlue).
    static let accent = UIColor.systemBlue

    /// Low-contrast Arca blue pill fill.
    static let accentTintFill = UIColor.systemBlue.withAlphaComponent(0.12)

    /// Page canvas background (native inset-grouped canvas).
    static let canvasBackground = UIColor.systemGroupedBackground

    /// Elevated grouped surface for list rows and grouped containers.
    static let surfaceBackground = UIColor.secondarySystemGroupedBackground

    /// Subtle semantic fill for neutral pills and compact wells.
    static let subtleFill = UIColor.tertiarySystemFill

    /// Semantic status colors (strictly reserved for true state meaning).
    static let successStatus = UIColor.systemGreen
    static let warningStatus = UIColor.systemOrange
    static let warningTintFill = UIColor.systemOrange.withAlphaComponent(0.14)
    static let errorStatus = UIColor.systemRed
    static let errorTintFill = UIColor.systemRed.withAlphaComponent(0.14)

    /// Semantic text & separator hierarchy.
    static let primaryText = UIColor.label
    static let secondaryText = UIColor.secondaryLabel
    static let tertiaryText = UIColor.tertiaryLabel
    static let separator = UIColor.separator

    // MARK: - Metrics

    enum Radius {
        static let icon: CGFloat = 11
        static let card: CGFloat = 16
    }

    // MARK: - Dynamic Type Typography

    static func font(for style: UIFont.TextStyle, weight: UIFont.Weight? = nil) -> UIFont {
        let preferred = UIFont.preferredFont(forTextStyle: style)
        guard let weight else { return preferred }
        let weighted = UIFont.systemFont(ofSize: preferred.pointSize, weight: weight)
        return UIFontMetrics(forTextStyle: style).scaledFont(for: weighted)
    }

    static func monospacedDigitFont(for style: UIFont.TextStyle, weight: UIFont.Weight = .regular) -> UIFont {
        let baseSize = UIFont.preferredFont(forTextStyle: style).pointSize
        let base = UIFont.monospacedDigitSystemFont(ofSize: baseSize, weight: weight)
        return UIFontMetrics(forTextStyle: style).scaledFont(for: base)
    }

    static func label(
        _ text: String = "",
        style: UIFont.TextStyle = .body,
        weight: UIFont.Weight? = nil,
        color: UIColor? = nil,
        lines: Int = 0
    ) -> UILabel {
        let l = UILabel()
        l.text = text
        l.font = font(for: style, weight: weight)
        l.textColor = color ?? primaryText
        l.numberOfLines = lines
        l.adjustsFontForContentSizeCategory = true
        return l
    }

    // MARK: - Navigation Bar Configuration

    /// Configures large titles and system blue tint without overriding Apple's native Liquid Glass bar appearances.
    static func configureNavigationBar(_ navigationBar: UINavigationBar, prefersLargeTitles: Bool = true) {
        navigationBar.prefersLargeTitles = prefersLargeTitles
        navigationBar.tintColor = accent
    }

    // MARK: - Haptics

    static func selectionHaptic() {
        UISelectionFeedbackGenerator().selectionChanged()
    }

    static func lightImpactHaptic() {
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
    }

    // MARK: - App Icon Resolution

    /// Preserves original app bundle icon images unmodified (original aspect ratio, never replaced by SF Symbols).
    /// Preview glyphs are rendered only for isolated preview entries that lack a real `.app` bundle on disk.
    static func resolveAppIcon(_ descriptor: AppIconDescriptor, size: CGFloat = 46) -> UIImage? {
        switch descriptor {
        case .iconFile(let path):
            return UIImage(contentsOfFile: path)
        case .previewGlyph(let name, let tintHex, let backdropHex):
            return renderPreviewAppIcon(
                symbol: name,
                tint: colorFromHex(tintHex),
                backdrop: colorFromHex(backdropHex),
                size: size
            )
        }
    }

    static func colorFromHex(_ hex: Int) -> UIColor {
        UIColor(
            red: CGFloat((hex >> 16) & 0xFF) / 255.0,
            green: CGFloat((hex >> 8) & 0xFF) / 255.0,
            blue: CGFloat(hex & 0xFF) / 255.0,
            alpha: 1.0
        )
    }

    private static func renderPreviewAppIcon(symbol: String, tint: UIColor, backdrop: UIColor, size: CGFloat) -> UIImage {
        let renderer = UIGraphicsImageRenderer(size: CGSize(width: size, height: size))
        return renderer.image { _ in
            let rect = CGRect(origin: .zero, size: CGSize(width: size, height: size))
            let path = UIBezierPath(roundedRect: rect, cornerRadius: Radius.icon)
            backdrop.setFill()
            path.fill()

            let symConfig = UIImage.SymbolConfiguration(pointSize: size * 0.44, weight: .semibold)
            if let img = UIImage(systemName: symbol, withConfiguration: symConfig)?.withTintColor(tint, renderingMode: .alwaysOriginal) {
                let imgSize = img.size
                let origin = CGPoint(x: (size - imgSize.width) / 2, y: (size - imgSize.height) / 2)
                img.draw(at: origin)
            }
        }
    }
}
