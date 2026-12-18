import UIKit

/// Arca Unified Design System — Pure Apple OLED Native · Pure UIKit.
/// Single centralized source of truth for all semantic colors, surfaces, typography, and haptics.
/// Built on Apple systemGroupedBackground / secondarySystemGroupedBackground and crisp systemBlue.
@MainActor
enum ArcaTheme {

    // MARK: - Core Tokens (Apple Native OLED & Crisp Light)

    /// Primary canvas background: pure OLED black (#000000) in Dark / Apple grouped light (#F2F2F7) in Light.
    static let canvasBackground = UIColor.systemGroupedBackground

    /// Elevated card surface: crisp neutral dark (#1C1C1E) in Dark / pure white (#FFFFFF) in Light.
    static let surfaceBackground = UIColor.secondarySystemGroupedBackground

    /// Native inset-grouped surface for Settings & detail lists (matches iOS first-party Settings).
    static let groupedSurfaceBackground = UIColor.secondarySystemGroupedBackground

    /// Primary interactive accent: crisp Apple systemBlue (#0A84FF Dark / #007AFF Light).
    static let accent = UIColor.systemBlue

    /// Subtle semantic accent tint fill for restrained pills & badges.
    static let accentTintFill = UIColor { traits in
        UIColor.systemBlue.resolvedColor(with: traits)
            .withAlphaComponent(traits.userInterfaceStyle == .dark ? 0.16 : 0.11)
    }

    /// Primary, secondary, and tertiary system semantic ink.
    static let primaryText = UIColor.label
    static let secondaryText = UIColor.secondaryLabel
    static let tertiaryText = UIColor.tertiaryLabel

    /// Subtle semantic fill for tracks, icon wells, and count badges.
    static let subtleFill = UIColor.tertiarySystemFill

    /// Clean neutral tint passed to iOS 26 UIGlassEffect so surfaces stay cohesive across Dark/Light.
    static let nativeGlassTint = UIColor { traits in
        traits.userInterfaceStyle == .dark
            ? UIColor(white: 0.14, alpha: 0.34)
            : UIColor.white.withAlphaComponent(0.36)
    }

    /// Slightly denser neutral tint for the top floating status capsule for clear legibility over nav bar.
    static let capsuleGlassTint = UIColor { traits in
        traits.userInterfaceStyle == .dark
            ? UIColor(white: 0.14, alpha: 0.62)
            : UIColor.white.withAlphaComponent(0.74)
    }

    /// Hairline architectural border for dark cards (ultra-subtle in Dark, whisper-light in Light).
    static let hairlineBorder = UIColor { traits in
        traits.userInterfaceStyle == .dark
            ? UIColor.white.withAlphaComponent(0.07)
            : UIColor.black.withAlphaComponent(0.05)
    }

    /// Semantic status colors (crisp Apple system dynamic palette).
    static let successStatus = UIColor.systemGreen
    static let warningStatus = UIColor.systemOrange
    static let errorStatus = UIColor.systemRed

    /// Semantic separator.
    static let separator = UIColor.separator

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

    /// Reuses an existing `UISwitch` on the cell (or creates one properly sized via `sizeToFit()`)
    /// so iOS 26+ liquid-glass switches never reset to `(0, 0)` during reload or interactive pop transitions.
    static func reusableSwitch(in cell: UITableViewCell) -> UISwitch {
        let control: UISwitch
        if let existing = cell.accessoryView as? UISwitch {
            existing.removeTarget(nil, action: nil, for: .valueChanged)
            control = existing
        } else {
            let fresh = UISwitch()
            fresh.sizeToFit()
            cell.accessoryView = fresh
            control = fresh
        }
        control.onTintColor = accent
        return control
    }
}

extension UITableViewController {
    /// Defers `tableView.reloadData()` until any active interactive pop/push transition finishes
    /// and disables implicit animations so `UISwitch` and custom `accessoryView` frames never glitch to `(0, 0)`.
    func reloadTableSafelyAfterTransition() {
        if let tc = transitionCoordinator {
            tc.animate(alongsideTransition: nil) { [weak self] _ in
                guard let self, self.viewIfLoaded?.window != nil else { return }
                UIView.performWithoutAnimation {
                    self.tableView.reloadData()
                }
            }
            return
        }
        guard viewIfLoaded?.window != nil else { return }
        UIView.performWithoutAnimation {
            tableView.reloadData()
        }
    }
}
