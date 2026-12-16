import UIKit

/// Suite D: Visual Quality, Typography, Dynamic Type, Safe Area, Dark/Light & Accessibility Benchmark
/// Demonstrates:
/// - Full Apple HIG typography scale using UIFont.preferredFont(forTextStyle:)
/// - Dynamic Type AX1–AX5 adaptive reflow (horizontal -> vertical stack)
/// - Live Safe Area, readableContentGuide, viewport bounds & size class metrics (zero UIScreen.main.bounds)
/// - Light / Dark semantic color verification with live local appearance preview switch
/// - VoiceOver grouped card with accessibilityCustomActions & live visual-accommodation readouts
final class SuiteDVisualQualityViewController: UIViewController {

    private let scrollView = UIScrollView()
    private let contentStack = UIStackView()

    private let metricsLabel = BenchmarkStyle.makeLabel(text: "", style: .footnote, color: .secondaryLabel)
    private let a11yReadoutLabel = BenchmarkStyle.makeLabel(text: "", style: .footnote, color: .secondaryLabel)
    private let adaptiveRow = UIStackView()
    private let appearanceControl = UISegmentedControl(items: ["System", "Light", "Dark"])
    private var swatchBoxes: [UIView] = []
    private var voiceOverActionCounter = 0
    private let voiceOverCard = BenchmarkStyle.makeContentCard()
    private let voiceOverStatusLabel = BenchmarkStyle.makeLabel(text: "Custom actions triggered: 0", style: .footnote, color: .secondaryLabel)

    override func viewDidLoad() {
        super.viewDidLoad()
        title = "Visual Quality"
        view.backgroundColor = .systemGroupedBackground

        configureLayout()
        buildAppearanceSwitcher()
        buildViewportAndSafeAreaSection()
        buildTypographyHierarchySection()
        buildDynamicTypeAdaptiveSection()
        buildAccessibilitySection()

        if #available(iOS 17.0, *) {
            registerForTraitChanges(
                [UITraitPreferredContentSizeCategory.self, UITraitHorizontalSizeClass.self, UITraitUserInterfaceStyle.self]
            ) { (self: SuiteDVisualQualityViewController, _) in
                self.refreshAdaptiveMetrics()
            }
        }
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        refreshAdaptiveMetrics()
    }

    override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        if #unavailable(iOS 17.0) {
            refreshAdaptiveMetrics()
        }
    }

    private func configureLayout() {
        scrollView.translatesAutoresizingMaskIntoConstraints = false
        scrollView.alwaysBounceVertical = true
        view.addSubview(scrollView)

        contentStack.axis = .vertical
        contentStack.spacing = 16
        contentStack.isLayoutMarginsRelativeArrangement = true
        contentStack.directionalLayoutMargins = NSDirectionalEdgeInsets(top: 16, leading: 16, bottom: 28, trailing: 16)
        contentStack.translatesAutoresizingMaskIntoConstraints = false
        scrollView.addSubview(contentStack)

        NSLayoutConstraint.activate([
            scrollView.topAnchor.constraint(equalTo: view.topAnchor),
            scrollView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            scrollView.bottomAnchor.constraint(equalTo: view.bottomAnchor),

            contentStack.topAnchor.constraint(equalTo: scrollView.contentLayoutGuide.topAnchor),
            contentStack.leadingAnchor.constraint(equalTo: scrollView.contentLayoutGuide.leadingAnchor),
            contentStack.trailingAnchor.constraint(equalTo: scrollView.contentLayoutGuide.trailingAnchor),
            contentStack.bottomAnchor.constraint(equalTo: scrollView.contentLayoutGuide.bottomAnchor),
            contentStack.widthAnchor.constraint(equalTo: scrollView.frameLayoutGuide.widthAnchor),
        ])
    }

    private func buildAppearanceSwitcher() {
        let card = BenchmarkStyle.makeContentCard()
        let title = BenchmarkStyle.makeLabel(text: "Appearance & Semantic Colors", style: .headline)

        appearanceControl.selectedSegmentIndex = 0
        appearanceControl.accessibilityIdentifier = "suiteD.appearanceControl"
        appearanceControl.addAction(UIAction { [weak self] _ in
            guard let self else { return }
            switch self.appearanceControl.selectedSegmentIndex {
            case 1: self.overrideUserInterfaceStyle = .light
            case 2: self.overrideUserInterfaceStyle = .dark
            default: self.overrideUserInterfaceStyle = .unspecified
            }
            self.view.setNeedsLayout()
            self.view.layoutIfNeeded()
            self.refreshAdaptiveMetrics()
        }, for: .valueChanged)

        let swatches = UIStackView(arrangedSubviews: [
            makeSwatch(name: "Background", fill: .systemBackground, text: .label),
            makeSwatch(name: "Grouped", fill: .secondarySystemGroupedBackground, text: .label),
            makeSwatch(name: "Accent", fill: BenchmarkStyle.accentTint, text: .systemBackground),
        ])
        swatches.axis = .horizontal
        swatches.spacing = 8
        swatches.distribution = .fillEqually

        let stack = UIStackView(arrangedSubviews: [title, appearanceControl, swatches])
        stack.axis = .vertical
        stack.spacing = 10
        stack.isLayoutMarginsRelativeArrangement = true
        stack.directionalLayoutMargins = NSDirectionalEdgeInsets(top: 14, leading: 14, bottom: 14, trailing: 14)
        stack.translatesAutoresizingMaskIntoConstraints = false
        card.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: card.topAnchor),
            stack.leadingAnchor.constraint(equalTo: card.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: card.trailingAnchor),
            stack.bottomAnchor.constraint(equalTo: card.bottomAnchor),
        ])
        contentStack.addArrangedSubview(card)
    }

    private func makeSwatch(name: String, fill: UIColor, text: UIColor) -> UIView {
        let box = UIView()
        box.backgroundColor = fill
        box.layer.cornerCurve = .continuous
        box.layer.cornerRadius = 10
        BenchmarkStyle.applyHairlineBorder(to: box, traitCollection: traitCollection)
        swatchBoxes.append(box)

        let label = BenchmarkStyle.makeLabel(text: name, style: .caption1, weight: .semibold, color: text)
        label.textAlignment = .center
        label.translatesAutoresizingMaskIntoConstraints = false
        box.addSubview(label)
        NSLayoutConstraint.activate([
            box.heightAnchor.constraint(greaterThanOrEqualToConstant: 44),
            label.topAnchor.constraint(equalTo: box.topAnchor, constant: 8),
            label.leadingAnchor.constraint(equalTo: box.leadingAnchor, constant: 4),
            label.trailingAnchor.constraint(equalTo: box.trailingAnchor, constant: -4),
            label.bottomAnchor.constraint(equalTo: box.bottomAnchor, constant: -8),
        ])
        return box
    }

    private func buildViewportAndSafeAreaSection() {
        let card = BenchmarkStyle.makeContentCard()
        let title = BenchmarkStyle.makeLabel(text: "Safe Area & Multi-Device Geometry", style: .headline)
        metricsLabel.accessibilityIdentifier = "suiteD.metricsReadout"

        let stack = UIStackView(arrangedSubviews: [title, metricsLabel])
        stack.axis = .vertical
        stack.spacing = 6
        stack.isLayoutMarginsRelativeArrangement = true
        stack.directionalLayoutMargins = NSDirectionalEdgeInsets(top: 14, leading: 14, bottom: 14, trailing: 14)
        stack.translatesAutoresizingMaskIntoConstraints = false
        card.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: card.topAnchor),
            stack.leadingAnchor.constraint(equalTo: card.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: card.trailingAnchor),
            stack.bottomAnchor.constraint(equalTo: card.bottomAnchor),
        ])
        contentStack.addArrangedSubview(card)
    }

    private func buildTypographyHierarchySection() {
        let card = BenchmarkStyle.makeContentCard()
        let styles: [(String, UIFont.TextStyle)] = [
            ("Large Title — Primary Screen Anchor", .largeTitle),
            ("Title 2 — Section Heading", .title2),
            ("Headline — Card & Row Emphasis", .headline),
            ("Body — Primary Readable Content", .body),
            ("Subheadline — Supporting Context", .subheadline),
            ("Footnote — Metadata & Status", .footnote),
            ("Caption 1 — Compact Label", .caption1),
        ]
        let labels = styles.map { BenchmarkStyle.makeLabel(text: $0.0, style: $0.1) }
        let stack = UIStackView(arrangedSubviews: labels)
        stack.axis = .vertical
        stack.spacing = 8
        stack.isLayoutMarginsRelativeArrangement = true
        stack.directionalLayoutMargins = NSDirectionalEdgeInsets(top: 14, leading: 14, bottom: 14, trailing: 14)
        stack.translatesAutoresizingMaskIntoConstraints = false
        card.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: card.topAnchor),
            stack.leadingAnchor.constraint(equalTo: card.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: card.trailingAnchor),
            stack.bottomAnchor.constraint(equalTo: card.bottomAnchor),
        ])
        contentStack.addArrangedSubview(card)
    }

    private func buildDynamicTypeAdaptiveSection() {
        let card = BenchmarkStyle.makeContentCard()
        let title = BenchmarkStyle.makeLabel(text: "Dynamic Type AX Reflow Row", style: .headline)

        let leftLabel = BenchmarkStyle.makeLabel(text: "Adaptive Key Label", style: .body, weight: .medium)
        leftLabel.setContentCompressionResistancePriority(.required, for: .horizontal)

        let rightLabel = BenchmarkStyle.makeLabel(
            text: "Reflows vertically under AX1–AX5 so text never truncates.",
            style: .subheadline,
            color: .secondaryLabel
        )

        adaptiveRow.axis = .horizontal
        adaptiveRow.spacing = 12
        adaptiveRow.alignment = .firstBaseline
        adaptiveRow.addArrangedSubview(leftLabel)
        adaptiveRow.addArrangedSubview(rightLabel)

        let stack = UIStackView(arrangedSubviews: [title, adaptiveRow])
        stack.axis = .vertical
        stack.spacing = 10
        stack.isLayoutMarginsRelativeArrangement = true
        stack.directionalLayoutMargins = NSDirectionalEdgeInsets(top: 14, leading: 14, bottom: 14, trailing: 14)
        stack.translatesAutoresizingMaskIntoConstraints = false
        card.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: card.topAnchor),
            stack.leadingAnchor.constraint(equalTo: card.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: card.trailingAnchor),
            stack.bottomAnchor.constraint(equalTo: card.bottomAnchor),
        ])
        contentStack.addArrangedSubview(card)
    }

    private func buildAccessibilitySection() {
        let title = BenchmarkStyle.makeLabel(text: "Accessibility & VoiceOver Composite Card", style: .headline)
        a11yReadoutLabel.accessibilityIdentifier = "suiteD.a11yReadout"
        voiceOverStatusLabel.accessibilityIdentifier = "suiteD.voiceOverStatus"

        voiceOverCard.isAccessibilityElement = true
        voiceOverCard.accessibilityIdentifier = "suiteD.voiceOverCard"
        voiceOverCard.accessibilityTraits = .summaryElement
        voiceOverCard.accessibilityLabel = "Accessibility Benchmark Summary Card"
        voiceOverCard.accessibilityCustomActions = [
            UIAccessibilityCustomAction(name: "Run Accessibility Ping") { [weak self] _ in
                guard let self else { return false }
                self.voiceOverActionCounter += 1
                self.voiceOverStatusLabel.text = "Custom actions triggered: \(self.voiceOverActionCounter)"
                return true
            }
        ]

        let stack = UIStackView(arrangedSubviews: [title, a11yReadoutLabel, voiceOverStatusLabel])
        stack.axis = .vertical
        stack.spacing = 8
        stack.isLayoutMarginsRelativeArrangement = true
        stack.directionalLayoutMargins = NSDirectionalEdgeInsets(top: 14, leading: 14, bottom: 14, trailing: 14)
        stack.translatesAutoresizingMaskIntoConstraints = false
        voiceOverCard.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: voiceOverCard.topAnchor),
            stack.leadingAnchor.constraint(equalTo: voiceOverCard.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: voiceOverCard.trailingAnchor),
            stack.bottomAnchor.constraint(equalTo: voiceOverCard.bottomAnchor),
        ])
        contentStack.addArrangedSubview(voiceOverCard)
    }

    private func refreshAdaptiveMetrics() {
        let isAX = traitCollection.preferredContentSizeCategory.isAccessibilityCategory
        adaptiveRow.axis = isAX ? .vertical : .horizontal
        adaptiveRow.alignment = isAX ? .fill : .firstBaseline
        let resolvedSeparator = UIColor.separator.resolvedColor(with: traitCollection).cgColor
        for box in swatchBoxes {
            box.layer.borderColor = resolvedSeparator
        }

        let b = view.bounds
        let safe = view.safeAreaInsets
        let hClass = traitCollection.horizontalSizeClass == .regular ? "regular" : "compact"
        let styleName = traitCollection.userInterfaceStyle == .dark ? "dark" : "light"

        metricsLabel.text = """
        Viewport: \(Int(b.width))×\(Int(b.height)) pt | Horizontal Size Class: \(hClass) | Style: \(styleName)
        SafeAreaInsets: top \(Int(safe.top)), bottom \(Int(safe.bottom)), left \(Int(safe.left)), right \(Int(safe.right))
        ReadableWidth: \(Int(view.readableContentGuide.layoutFrame.width)) pt | iOS Runtime: \(UIDevice.current.systemVersion)
        """

        a11yReadoutLabel.text = """
        Dynamic Type: \(traitCollection.preferredContentSizeCategory.rawValue) (AX=\(isAX))
        Reduce Motion: \(UIAccessibility.isReduceMotionEnabled) | Reduce Transparency: \(UIAccessibility.isReduceTransparencyEnabled)
        Increase Contrast: \(UIAccessibility.isDarkerSystemColorsEnabled) | VoiceOver: \(UIAccessibility.isVoiceOverRunning)
        """
        voiceOverCard.accessibilityValue = a11yReadoutLabel.text
    }
}
