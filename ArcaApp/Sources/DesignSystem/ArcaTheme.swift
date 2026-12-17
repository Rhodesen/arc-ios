import UIKit

/// Arca Design System — Pure UIKit, Apple HIG-aligned, restrained warm-paper & sage aesthetic.
/// Content layers stay crisp and opaque; Liquid Glass is reserved strictly for navigation & control chrome.
@MainActor
enum ArcaTheme {

    // MARK: - Palette

    /// Primary canvas background (#F7F6F2 light / #1C1C1E dark).
    static let canvasBackground = dynamic(light: 0xF7F6F2, dark: 0x1C1C1E)

    /// Elevated grouped surface (#FFFFFF light / #2C2C2E dark).
    static let surfaceBackground = dynamic(light: 0xFFFFFF, dark: 0x2C2C2E)

    /// Subtle secondary fill for compact tracks, pills, and icon wells.
    static let subtleFill = dynamic(light: 0xECEBE5, dark: 0x38383A)

    /// Restrained sage brand accent (#829675 light / brighter accessible sage dark).
    static let sageAccent = dynamic(light: 0x829675, dark: 0x95AB88)

    /// Higher-contrast sage for small text, inline actions, and icons on light/dark surfaces.
    static let sageInk = dynamic(light: 0x556B49, dark: 0xA8BE9B)

    /// Subtle sage tint background for selected pills and compact primary actions.
    static let sageWash = dynamic(light: 0xE7EDE3, dark: 0x2D3529)

    /// Expiry warning amber (#B98752 light / accessible warm amber dark).
    static let expiryWarning = dynamic(light: 0xB98752, dark: 0xD2A06A)

    /// Semantic system text & separator hierarchy (never hardcoded black/white).
    static let primaryText = UIColor.label
    static let secondaryText = UIColor.secondaryLabel
    static let tertiaryText = UIColor.tertiaryLabel
    static let separator = UIColor.separator

    // MARK: - Metrics

    enum Spacing {
        static let xs: CGFloat = 4
        static let sm: CGFloat = 8
        static let md: CGFloat = 12
        static let lg: CGFloat = 16
        static let xl: CGFloat = 20
        static let xxl: CGFloat = 24
    }

    enum Radius {
        static let icon: CGFloat = 11
        static let card: CGFloat = 16
        static let dockPill: CGFloat = 28
    }

    // MARK: - Color Helper

    static func dynamic(light: Int, dark: Int) -> UIColor {
        UIColor { traits in
            let hex = traits.userInterfaceStyle == .dark ? dark : light
            return UIColor(
                red: CGFloat((hex >> 16) & 0xFF) / 255.0,
                green: CGFloat((hex >> 8) & 0xFF) / 255.0,
                blue: CGFloat(hex & 0xFF) / 255.0,
                alpha: 1.0
            )
        }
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
        color: UIColor = primaryText,
        lines: Int = 0
    ) -> UILabel {
        let l = UILabel()
        l.text = text
        l.font = font(for: style, weight: weight)
        l.textColor = color
        l.numberOfLines = lines
        l.adjustsFontForContentSizeCategory = true
        return l
    }

    // MARK: - Navigation & Bar Appearance

    static func configureNavigationBar(_ navigationBar: UINavigationBar, prefersLargeTitles: Bool = true) {
        navigationBar.prefersLargeTitles = prefersLargeTitles
        navigationBar.tintColor = sageInk

        // Preserve default translucent/Liquid Glass bar behavior (never force opaque background)
        let standard = UINavigationBarAppearance()
        standard.configureWithDefaultBackground()

        let scrollEdge = UINavigationBarAppearance()
        scrollEdge.configureWithTransparentBackground()

        navigationBar.standardAppearance = standard
        navigationBar.scrollEdgeAppearance = scrollEdge
    }

    // MARK: - Motion & Haptics

    static func animate(_ changes: @escaping () -> Void, completion: (() -> Void)? = nil) {
        if UIAccessibility.isReduceMotionEnabled {
            changes()
            completion?()
        } else if #available(iOS 17.0, *) {
            UIView.animate(springDuration: 0.30, bounce: 0.12, animations: changes) { _ in
                completion?()
            }
        } else {
            UIView.animate(
                withDuration: 0.28,
                delay: 0,
                usingSpringWithDamping: 0.88,
                initialSpringVelocity: 0,
                animations: changes
            ) { _ in
                completion?()
            }
        }
    }

    static func selectionHaptic() {
        UISelectionFeedbackGenerator().selectionChanged()
    }

    static func lightImpactHaptic() {
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
    }

    // MARK: - Crisp Rendered Placeholder App Icons (Preview Mode Only)

    static func renderPreviewAppIcon(symbol: String, tint: UIColor, backdrop: UIColor, size: CGFloat = 46) -> UIImage {
        let renderer = UIGraphicsImageRenderer(size: CGSize(width: size, height: size))
        return renderer.image { ctx in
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
