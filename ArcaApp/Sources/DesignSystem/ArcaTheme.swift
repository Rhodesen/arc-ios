import UIKit

/// Arca Unified Design System — Graphite & Glacier Blue · Pure UIKit.
/// Single centralized source of truth for all colors, surfaces, typography, and haptics.
/// Zero purple accents, zero ambient glows, zero decorative gradients, zero heavy shadows.
@MainActor
enum ArcaTheme {

    // MARK: - Core Tokens (Graphite & Glacier Blue)

    /// Primary canvas background: Deep Titanium Black (#080B0E) in Dark / crisp neutral in Light.
    static let canvasBackground = dynamic(light: 0xF3F5F7, dark: 0x080B0E)

    /// Elevated glass surface: Graphite Gray (#20252B) in Dark / clean white in Light.
    static let surfaceBackground = dynamic(light: 0xFFFFFF, dark: 0x20252B)

    /// Deeper, understated graphite card surface for native inset-grouped Settings & detail lists.
    static let groupedSurfaceBackground = dynamic(light: 0xFFFFFF, dark: 0x15191E)

    /// Restrained interactive accent: Glacier Blue (#8BBCEB) in Dark / accessible Glacier Blue in Light.
    static let accent = dynamic(light: 0x2F6FAE, dark: 0x8BBCEB)

    /// Low-contrast Glacier Blue fill for restrained glass buttons & chips.
    static let accentTintFill = UIColor { traits in
        traits.userInterfaceStyle == .dark
            ? colorFromHex(0x8BBCEB).withAlphaComponent(0.14)
            : colorFromHex(0x2F6FAE).withAlphaComponent(0.11)
    }

    /// Secondary neutral ink: Mist Silver Gray (#A5ADB6) in Dark / slate gray in Light.
    static let secondaryText = dynamic(light: 0x5E6772, dark: 0xA5ADB6)

    /// Primary ink: Soft White (#F2F4F7) in Dark / deep graphite in Light.
    static let primaryText = dynamic(light: 0x11161C, dark: 0xF2F4F7)

    /// Tertiary muted ink for subtle metadata and disabled states.
    static let tertiaryText = dynamic(light: 0x8B949E, dark: 0x6E7781)

    /// Subtle semantic fill for tracks, icon wells, and count badges.
    static let subtleFill = UIColor { traits in
        traits.userInterfaceStyle == .dark
            ? colorFromHex(0xA5ADB6).withAlphaComponent(0.13)
            : colorFromHex(0x20252B).withAlphaComponent(0.07)
    }

    /// Subtle graphite tint passed to iOS 26 UIGlassEffect so surfaces stay cohesive across Dark/Light.
    static let nativeGlassTint = UIColor { traits in
        traits.userInterfaceStyle == .dark
            ? colorFromHex(0x20252B).withAlphaComponent(0.32)
            : UIColor.white.withAlphaComponent(0.34)
    }

    /// Slightly denser graphite tint for the top floating status capsule for clear contrast over nav bar.
    static let capsuleGlassTint = UIColor { traits in
        traits.userInterfaceStyle == .dark
            ? colorFromHex(0x20252B).withAlphaComponent(0.56)
            : UIColor.white.withAlphaComponent(0.68)
    }

    /// Fine architectural hairline border for glass/graphite surfaces.
    static let hairlineBorder = UIColor { traits in
        traits.userInterfaceStyle == .dark
            ? UIColor.white.withAlphaComponent(0.10)
            : UIColor.black.withAlphaComponent(0.08)
    }

    /// Semantic status colors (restrained & purposeful).
    static let successStatus = dynamic(light: 0x2E8B57, dark: 0x5EC28B)
    static let warningStatus = dynamic(light: 0xC47B1B, dark: 0xE0A254)
    static let errorStatus = UIColor.systemRed

    /// Semantic separator.
    static let separator = UIColor { traits in
        traits.userInterfaceStyle == .dark
            ? UIColor.white.withAlphaComponent(0.12)
            : UIColor.separator.resolvedColor(with: traits)
    }

    // MARK: - Metrics

    enum Radius {
        static let icon: CGFloat = 11
        static let card: CGFloat = 20
        static let badge: CGFloat = 10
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

    /// Configures native large titles and Glacier Blue tint without stripping iOS 26 Liquid Glass chrome.
    static func configureNavigationBar(_ navigationBar: UINavigationBar, prefersLargeTitles: Bool = true) {
        navigationBar.prefersLargeTitles = prefersLargeTitles
        navigationBar.tintColor = accent
    }

    // MARK: - Haptics

    static func selectionHaptic() {
        guard GeneralPreferences.haptics else { return }
        UISelectionFeedbackGenerator().selectionChanged()
    }

    static func lightImpactHaptic() {
        guard GeneralPreferences.haptics else { return }
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
    }

    static func mediumImpactHaptic() {
        guard GeneralPreferences.haptics else { return }
        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
    }

    static func successNotificationHaptic() {
        guard GeneralPreferences.haptics else { return }
        UINotificationFeedbackGenerator().notificationOccurred(.success)
    }

    // MARK: - App Icon Resolution (RAM-Cached, Pre-Decoded for 120Hz Scroll)

    private static let iconCache: NSCache<NSString, UIImage> = {
        let cache = NSCache<NSString, UIImage>()
        cache.countLimit = 96
        return cache
    }()

    private static var pendingIcons: [String: Task<UIImage?, Never>] = [:]

    private nonisolated static func decodeIcon(path: String, maxPixels: CGFloat) -> UIImage? {
        guard let raw = UIImage(contentsOfFile: path) else { return nil }
        if max(raw.size.width, raw.size.height) * raw.scale > maxPixels * 1.5,
           let thumbnail = raw.preparingThumbnail(of: CGSize(width: maxPixels, height: maxPixels)) {
            return thumbnail
        }
        return raw.preparingForDisplay() ?? raw
    }

    static func cachedLibraryIcon(_ descriptor: AppIconDescriptor) -> UIImage? {
        guard case .iconFile(let path) = descriptor else { return resolveAppIcon(descriptor) }
        return iconCache.object(forKey: "file:\(path):180" as NSString)
    }

    // Share the same background decode between startup and visible cells.
    @discardableResult
    static func prewarmLibraryIcon(_ descriptor: AppIconDescriptor) -> Task<UIImage?, Never>? {
        guard case .iconFile(let path) = descriptor else { return nil }
        if let task = pendingIcons[path] { return task }
        let key = "file:\(path):180" as NSString
        guard iconCache.object(forKey: key) == nil else { return nil }
        let decode = Task.detached(priority: .userInitiated) {
            decodeIcon(path: path, maxPixels: 180)
        }
        let task = Task { @MainActor in
            let image = await decode.value
            if let image { iconCache.setObject(image, forKey: key) }
            pendingIcons[path] = nil
            return image
        }
        pendingIcons[path] = task
        return task
    }

    static func resolveAppIcon(_ descriptor: AppIconDescriptor, size: CGFloat = 48) -> UIImage? {
        let px = Int(size.rounded())
        switch descriptor {
        case .iconFile(let path):
            // `preparingThumbnail(of:)` expects PIXELS, not points.
            // Preserve full @3x SpringBoard PNG resolution (min 180px) while still pre-decoding
            // into GPU-ready RAM for 120Hz scrolling.
            let maxPixels = max(size * 3.0, 180)
            let key = "file:\(path):\(Int(maxPixels.rounded()))" as NSString
            if let cached = iconCache.object(forKey: key) {
                return cached
            }
            guard let decoded = decodeIcon(path: path, maxPixels: maxPixels) else { return nil }
            iconCache.setObject(decoded, forKey: key)
            return decoded
        case .previewGlyph(let name, let tintHex, let backdropHex):
            let key = "glyph:\(name):\(tintHex):\(backdropHex):\(px)" as NSString
            if let cached = iconCache.object(forKey: key) {
                return cached
            }
            let rendered = renderPreviewAppIcon(
                symbol: name,
                tint: colorFromHex(tintHex),
                backdrop: colorFromHex(backdropHex),
                size: size
            )
            iconCache.setObject(rendered, forKey: key)
            return rendered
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
