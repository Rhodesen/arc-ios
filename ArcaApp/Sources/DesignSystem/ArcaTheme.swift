import UIKit

/// Arca Design System — Dark Liquid Glass · Purple Accent · Pure UIKit.
/// Uses genuine iOS 26 `UIGlassEffect` / `.glass()` where available and native `UIBlurEffect`
/// with optical specular borders on iOS 16–25 (never cheap flat `alpha` faking).
@MainActor
enum ArcaTheme {

    // MARK: - Purple Liquid Glass Palette

    /// Primary Arca Purple accent (luminous lavender-violet in Dark, refined royal violet in Light).
    static let accent = dynamic(light: 0x6D4AFF, dark: 0xA78BFA)

    /// Brighter highlight purple for glass button foregrounds & active badges.
    static let accentHighlight = dynamic(light: 0x5B35F5, dark: 0xC4B5FD)

    /// Subtle translucent purple tint for glass buttons & count pills.
    static let accentTintFill = UIColor { traits in
        traits.userInterfaceStyle == .dark
            ? colorFromHex(0x8B5CF6).withAlphaComponent(0.20)
            : colorFromHex(0x6D4AFF).withAlphaComponent(0.12)
    }

    /// Delicate luminous purple edge rim for glass pills/buttons.
    static let accentGlassBorder = UIColor { traits in
        traits.userInterfaceStyle == .dark
            ? colorFromHex(0xC4B5FD).withAlphaComponent(0.30)
            : colorFromHex(0x6D4AFF).withAlphaComponent(0.24)
    }

    /// Deep obsidian dark canvas for Dark Liquid Glass (adapts cleanly in Light mode).
    static let canvasBackground = dynamic(light: 0xF5F4F8, dark: 0x06050B)

    /// Elevated grouped surface for secondary inset-grouped screens (Settings, Detail).
    static let surfaceBackground = dynamic(light: 0xFFFFFF, dark: 0x15131F)

    /// Subtle semantic fill for neutral pills and compact wells.
    static let subtleFill = UIColor { traits in
        traits.userInterfaceStyle == .dark
            ? colorFromHex(0xA78BFA).withAlphaComponent(0.11)
            : UIColor.tertiarySystemFill.resolvedColor(with: traits)
    }

    /// Whisper-subtle ambient tint layered inside Liquid Glass cards (never solid purple!).
    static let glassCardTint = UIColor { traits in
        traits.userInterfaceStyle == .dark
            ? colorFromHex(0x1E192E).withAlphaComponent(0.46)
            : UIColor.white.withAlphaComponent(0.55)
    }

    /// iOS 26 UIGlassEffect whisper tint so dark glass picks up subtle violet depth without turning opaque.
    static let nativeGlassCardTint = UIColor { traits in
        traits.userInterfaceStyle == .dark
            ? colorFromHex(0x2B2144).withAlphaComponent(0.22)
            : colorFromHex(0xF3F0FF).withAlphaComponent(0.28)
    }

    /// Semantic status colors.
    static let successStatus = UIColor.systemGreen
    static let warningStatus = dynamic(light: 0xE67E00, dark: 0xFF9F43)
    static let warningTintFill = UIColor { traits in
        traits.userInterfaceStyle == .dark
            ? colorFromHex(0xFF9F43).withAlphaComponent(0.18)
            : colorFromHex(0xE67E00).withAlphaComponent(0.14)
    }
    static let warningGlassBorder = UIColor { traits in
        traits.userInterfaceStyle == .dark
            ? colorFromHex(0xFFB86C).withAlphaComponent(0.32)
            : colorFromHex(0xE67E00).withAlphaComponent(0.26)
    }
    static let errorStatus = UIColor.systemRed
    static let errorTintFill = UIColor.systemRed.withAlphaComponent(0.18)

    /// Subtle cool-lavender secondary text for normal expiry info on Dark Liquid Glass cards.
    static let expiryNormalText = dynamic(light: 0x5C5870, dark: 0xB8B2CC)

    /// Semantic text & separator hierarchy.
    static let primaryText = UIColor.label
    static let secondaryText = UIColor.secondaryLabel
    static let tertiaryText = UIColor.tertiaryLabel
    static let separator = UIColor.separator

    // MARK: - Metrics

    enum Radius {
        static let icon: CGFloat = 12
        static let card: CGFloat = 22
    }

    // MARK: - Color Helpers

    static func colorFromHex(_ hex: Int) -> UIColor {
        UIColor(
            red: CGFloat((hex >> 16) & 0xFF) / 255.0,
            green: CGFloat((hex >> 8) & 0xFF) / 255.0,
            blue: CGFloat(hex & 0xFF) / 255.0,
            alpha: 1.0
        )
    }

    static func dynamic(light: Int, dark: Int) -> UIColor {
        UIColor { traits in
            colorFromHex(traits.userInterfaceStyle == .dark ? dark : light)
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

    static func mediumImpactHaptic() {
        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
    }

    // MARK: - App Icon Resolution

    static func resolveAppIcon(_ descriptor: AppIconDescriptor, size: CGFloat = 50) -> UIImage? {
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

// MARK: - Subtle Dark Liquid Glass Ambient Backdrop

/// Restrained GPU-light ambient purple light field behind Dark Liquid Glass surfaces.
/// Gives native UIGlassEffect / UIBlurEffect subtle optical refraction without loud gradients or bitmaps.
@MainActor
final class ArcaAmbientBackdropView: UIView {

    private let primaryGlow = CAGradientLayer()
    private let secondaryGlow = CAGradientLayer()

    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        backgroundColor = ArcaTheme.canvasBackground

        primaryGlow.type = .radial
        primaryGlow.startPoint = CGPoint(x: 0.5, y: 0.5)
        primaryGlow.endPoint = CGPoint(x: 1.0, y: 1.0)
        layer.addSublayer(primaryGlow)

        secondaryGlow.type = .radial
        secondaryGlow.startPoint = CGPoint(x: 0.5, y: 0.5)
        secondaryGlow.endPoint = CGPoint(x: 1.0, y: 1.0)
        layer.addSublayer(secondaryGlow)

        updateColors()
    }

    required init?(coder: NSCoder) {
        fatalError("Programmatic UIKit only")
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let w = bounds.width
        // Top-right soft violet silk aura behind header buttons & upper cards
        primaryGlow.frame = CGRect(x: w * 0.22, y: -60, width: w * 0.92, height: 340)
        // Whisper-subtle deep indigo glow behind the card list for gentle glass refraction
        secondaryGlow.frame = CGRect(x: -w * 0.25, y: 150, width: w * 0.95, height: 360)
    }

    override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        updateColors()
    }

    private func updateColors() {
        backgroundColor = ArcaTheme.canvasBackground
        let isDark = (traitCollection.userInterfaceStyle == .dark)
        if isDark {
            primaryGlow.colors = [
                ArcaTheme.colorFromHex(0x8B5CF6).withAlphaComponent(0.32).cgColor,
                ArcaTheme.colorFromHex(0x5B21B6).withAlphaComponent(0.12).cgColor,
                UIColor.clear.cgColor,
            ]
            primaryGlow.locations = [0.0, 0.48, 1.0]

            secondaryGlow.colors = [
                ArcaTheme.colorFromHex(0x6D28D9).withAlphaComponent(0.14).cgColor,
                ArcaTheme.colorFromHex(0x3B1D74).withAlphaComponent(0.05).cgColor,
                UIColor.clear.cgColor,
            ]
            secondaryGlow.locations = [0.0, 0.55, 1.0]
        } else {
            primaryGlow.colors = [
                ArcaTheme.colorFromHex(0x8B5CF6).withAlphaComponent(0.12).cgColor,
                ArcaTheme.colorFromHex(0xC4B5FD).withAlphaComponent(0.04).cgColor,
                UIColor.clear.cgColor,
            ]
            primaryGlow.locations = [0.0, 0.5, 1.0]

            secondaryGlow.colors = [
                ArcaTheme.colorFromHex(0xA78BFA).withAlphaComponent(0.08).cgColor,
                UIColor.clear.cgColor,
            ]
            secondaryGlow.locations = [0.0, 1.0]
        }
    }
}
