import UIKit

/// Arca Design System — Pure UIKit, Apple first-party system blue & semantic neutral palette.
/// Zero custom brand greens, zero fake glass effects; all colors adapt automatically to Light & Dark Mode.
@MainActor
enum ArcaTheme {

    // MARK: - Apple Semantic Palette

    /// Primary interactive accent (Apple native systemBlue).
    static let accent = UIColor.systemBlue

    /// Page canvas background (native inset-grouped canvas).
    static let canvasBackground = UIColor.systemGroupedBackground

    /// Elevated grouped surface for list rows and grouped containers.
    static let surfaceBackground = UIColor.secondarySystemGroupedBackground

    /// Subtle semantic fill for progress tracks and compact neutral wells.
    static let subtleFill = UIColor.tertiarySystemFill

    /// Semantic status colors (strictly reserved for true state meaning, never decorative brand).
    static let successStatus = UIColor.systemGreen
    static let warningStatus = UIColor.systemOrange
    static let errorStatus = UIColor.systemRed

    /// Semantic text & separator hierarchy.
    static let primaryText = UIColor.label
    static let secondaryText = UIColor.secondaryLabel
    static let tertiaryText = UIColor.tertiaryLabel
    static let separator = UIColor.separator

    // MARK: - Metrics

    enum Radius {
        static let icon: CGFloat = 11
        static let card: CGFloat = 14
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

    // MARK: - Native Account Avatar Bar Image

    /// Produces a crisp, optically centered image for a native UIBarButtonItem.
    /// The system owns the outer circular Liquid Glass container and touch feedback (no customView or fake glass).
    static func makeAccountAvatarImage(account: AccountSnapshot) -> UIImage? {
        if let initial = account.avatarInitial {
            let lower = initial.lowercased()
            if lower.count == 1, let ascii = lower.first, ascii >= "a", ascii <= "z" {
                let sizeCfg = UIImage.SymbolConfiguration(pointSize: 21, weight: .regular)
                let paletteCfg = UIImage.SymbolConfiguration(paletteColors: [.white, .systemGray])
                if let sym = UIImage(systemName: "\(ascii).circle.fill", withConfiguration: sizeCfg.applying(paletteCfg)) {
                    return sym.withRenderingMode(.alwaysOriginal)
                }
            }
            return renderMonogramAvatar(initial: initial, size: 24)
        }

        let sizeCfg = UIImage.SymbolConfiguration(pointSize: 21, weight: .regular)
        let paletteCfg = UIImage.SymbolConfiguration(paletteColors: [.white, .systemGray2])
        return UIImage(systemName: "person.crop.circle.fill", withConfiguration: sizeCfg.applying(paletteCfg))?
            .withRenderingMode(.alwaysOriginal)
    }

    private static func renderMonogramAvatar(initial: String, size: CGFloat) -> UIImage {
        let renderer = UIGraphicsImageRenderer(size: CGSize(width: size, height: size))
        return renderer.image { _ in
            let rect = CGRect(origin: .zero, size: CGSize(width: size, height: size))
            UIColor.systemGray.setFill()
            UIBezierPath(ovalIn: rect).fill()

            let attrs: [NSAttributedString.Key: Any] = [
                .font: UIFont.systemFont(ofSize: size * 0.54, weight: .semibold),
                .foregroundColor: UIColor.white,
            ]
            let text = NSAttributedString(string: initial, attributes: attrs)
            let textSize = text.size()
            let origin = CGPoint(x: (size - textSize.width) / 2, y: (size - textSize.height) / 2)
            text.draw(at: origin)
        }.withRenderingMode(.alwaysOriginal)
    }

    // MARK: - Haptics

    static func selectionHaptic() {
        UISelectionFeedbackGenerator().selectionChanged()
    }

    static func lightImpactHaptic() {
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
    }

    // MARK: - Preview Icon Renderer (Preview Mode Only)

    static func colorFromHex(_ hex: Int) -> UIColor {
        UIColor(
            red: CGFloat((hex >> 16) & 0xFF) / 255.0,
            green: CGFloat((hex >> 8) & 0xFF) / 255.0,
            blue: CGFloat(hex & 0xFF) / 255.0,
            alpha: 1.0
        )
    }

    static func renderPreviewAppIcon(symbol: String, tint: UIColor, backdrop: UIColor, size: CGFloat = 46) -> UIImage {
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
