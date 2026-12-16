import UIKit

/// Shared semantic styling and honest runtime capability helpers for the standalone UIKit Benchmark.
/// Strictly pure UIKit — zero SwiftUI, zero WebView, and zero fake blur/gradient glass emulation.
@MainActor
enum BenchmarkStyle {

    @MainActor
    enum GlassRuntimeMode: Equatable {
        case nativeLiquidGlass
        case reduceTransparencyOpaque
        case nativeFallbackOldOS
        case nativeFallbackOldSDK

        var badgeTitle: String {
            switch self {
            case .nativeLiquidGlass:
                return "Native Liquid Glass Active (iOS 26+)"
            case .reduceTransparencyOpaque:
                return "Opaque Fallback (Reduce Transparency ON)"
            case .nativeFallbackOldOS:
                return "Native UIKit Fallback (iOS \(UIDevice.current.systemVersion) < 26)"
            case .nativeFallbackOldSDK:
                return "Native UIKit Fallback (Compiled Pre-iOS 26 SDK)"
            }
        }

        var detailDescription: String {
            switch self {
            case .nativeLiquidGlass:
                return "Using genuine UIGlassEffect, UIGlassContainerEffect, .glass()/.prominentGlass(), and UIScrollEdgeElementContainerInteraction."
            case .reduceTransparencyOpaque:
                return "Accessibility Reduce Transparency is active. Rendering opaque high-contrast native UIKit controls with 1 px hairline borders."
            case .nativeFallbackOldOS:
                return "Running on iOS \(UIDevice.current.systemVersion). Liquid Glass requires iOS 26.0+. Showing honest native UIKit controls (no UIBlurEffect imitation)."
            case .nativeFallbackOldSDK:
                return "Compiled with an Xcode SDK prior to iOS 26 (Swift < 6.2). Showing honest native UIKit controls (no UIBlurEffect imitation)."
            }
        }
    }

    static func currentGlassMode() -> GlassRuntimeMode {
        if UIAccessibility.isReduceTransparencyEnabled {
            return .reduceTransparencyOpaque
        }
        #if compiler(>=6.2)
        if #available(iOS 26.0, *) {
            return .nativeLiquidGlass
        }
        return .nativeFallbackOldOS
        #else
        return .nativeFallbackOldSDK
        #endif
    }

    static let accentTint = UIColor { traits in
        traits.userInterfaceStyle == .dark
            ? UIColor(red: 0.75, green: 0.85, blue: 0.69, alpha: 1.0)
            : UIColor(red: 0.28, green: 0.39, blue: 0.26, alpha: 1.0)
    }

    static func scaledFont(for textStyle: UIFont.TextStyle, weight: UIFont.Weight? = nil) -> UIFont {
        let base = UIFont.preferredFont(forTextStyle: textStyle)
        guard let weight else { return base }
        let weighted = UIFont.systemFont(ofSize: base.pointSize, weight: weight)
        return UIFontMetrics(forTextStyle: textStyle).scaledFont(for: weighted)
    }

    static func makeLabel(
        text: String,
        style: UIFont.TextStyle = .body,
        weight: UIFont.Weight? = nil,
        color: UIColor = .label
    ) -> UILabel {
        let label = UILabel()
        label.text = text
        label.font = scaledFont(for: style, weight: weight)
        label.textColor = color
        label.numberOfLines = 0
        label.adjustsFontForContentSizeCategory = true
        return label
    }

    /// Solid native content card (content layer NEVER uses Liquid Glass).
    static func makeContentCard() -> UIView {
        let card = UIView()
        card.backgroundColor = .secondarySystemGroupedBackground
        card.isOpaque = true
        card.layer.cornerCurve = .continuous
        card.layer.cornerRadius = 16
        return card
    }

    static func applyHairlineBorder(to view: UIView, traitCollection: UITraitCollection) {
        let scale = max(traitCollection.displayScale, 1.0)
        view.layer.borderWidth = 1.0 / scale
        view.layer.borderColor = UIColor.separator.cgColor
    }

    static func applyStandardButtonMinimumTarget(_ button: UIButton) {
        button.heightAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true
        button.widthAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true
    }

    static func makeModeBanner(mode: GlassRuntimeMode) -> UIView {
        let container = makeContentCard()
        container.accessibilityIdentifier = "benchmark.glassModeBanner"

        let title = makeLabel(text: mode.badgeTitle, style: .headline, color: .label)
        title.accessibilityIdentifier = "benchmark.glassModeTitle"
        let detail = makeLabel(text: mode.detailDescription, style: .footnote, color: .secondaryLabel)

        let stack = UIStackView(arrangedSubviews: [title, detail])
        stack.axis = .vertical
        stack.spacing = 6
        stack.isLayoutMarginsRelativeArrangement = true
        stack.directionalLayoutMargins = NSDirectionalEdgeInsets(top: 12, leading: 14, bottom: 12, trailing: 14)
        stack.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: container.topAnchor),
            stack.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            stack.bottomAnchor.constraint(equalTo: container.bottomAnchor),
        ])
        return container
    }
}
