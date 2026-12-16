import UIKit

/// Suite A: Liquid Glass Benchmark
/// Demonstrates genuine iOS 26+ UIKit Liquid Glass APIs:
/// - UIGlassEffect (.regular, .clear, isInteractive, tintColor)
/// - UIGlassContainerEffect (dynamic spacing & capsule merging/morphing)
/// - Native glass buttons (UIButton.Configuration.glass(), .prominentGlass(), .clearGlass())
/// - Floating navigation control bar + UIScrollEdgeElementContainerInteraction
/// On iOS 16–25 or Reduce Transparency, degrades honestly to standard opaque native UIKit controls
/// without using UIBlurEffect, gradients, or shadows to imitate Liquid Glass.
final class SuiteALiquidGlassViewController: UIViewController {

    private let scrollView = UIScrollView()
    private let contentStack = UIStackView()
    private let statusLabel = BenchmarkStyle.makeLabel(
        text: "Glass cluster: Expanded (spacing 16 pt)",
        style: .subheadline,
        color: .secondaryLabel
    )

    // Floating control bar overlaying bottom scroll edge
    private let floatingBarHost = UIView()
    private let floatingGlassContainer = UIVisualEffectView(effect: nil)
    private let floatingBarStack = UIStackView()

    // Interactive glass morphing cluster (two adjacent glass pills inside one UIGlassContainerEffect)
    private let morphContainerView = UIVisualEffectView(effect: nil)
    private let morphStack = UIStackView()
    private let leftGlassPill = UIVisualEffectView(effect: nil)
    private let rightGlassPill = UIVisualEffectView(effect: nil)
    private let clearGlassBadge = UIVisualEffectView(effect: nil)
    private var isClusterMerged = false
    private var isInteractiveGlassEnabled = true

    override func viewDidLoad() {
        super.viewDidLoad()
        title = "Liquid Glass"
        view.backgroundColor = .systemGroupedBackground

        configureNavigationItems()
        configureScrollContent()
        configureFloatingControlBar()
        refreshGlassSurfaces()

        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleAccessibilityChanged),
            name: UIAccessibility.reduceTransparencyStatusDidChangeNotification,
            object: nil
        )
    }

    deinit {
        NotificationCenter.default.removeObserver(self)
    }

    private func configureNavigationItems() {
        let toggleAction = UIAction(title: "Toggle Merge", image: UIImage(systemName: "rectangle.2.swap")) { [weak self] _ in
            self?.toggleClusterMerge()
        }
        let item = UIBarButtonItem(primaryAction: toggleAction)
        item.accessibilityIdentifier = "suiteA.navToggleMerge"
        #if compiler(>=6.2)
        if #available(iOS 26.0, *) {
            item.style = .prominent
        }
        #endif
        navigationItem.rightBarButtonItem = item
    }

    private func configureScrollContent() {
        scrollView.translatesAutoresizingMaskIntoConstraints = false
        scrollView.alwaysBounceVertical = true
        scrollView.contentInset.bottom = 104
        scrollView.verticalScrollIndicatorInsets.bottom = 104
        view.addSubview(scrollView)

        contentStack.axis = .vertical
        contentStack.spacing = 16
        contentStack.isLayoutMarginsRelativeArrangement = true
        contentStack.directionalLayoutMargins = NSDirectionalEdgeInsets(top: 16, leading: 16, bottom: 24, trailing: 16)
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

        // 1. Honest runtime capability banner
        contentStack.addArrangedSubview(BenchmarkStyle.makeModeBanner(mode: BenchmarkStyle.currentGlassMode()))

        // 2. UIGlassContainerEffect + sibling UIGlassEffect morphing showcase
        contentStack.addArrangedSubview(makeMorphShowcaseSection())

        // 3. Native UIButton.Configuration glass presets showcase
        contentStack.addArrangedSubview(makeNativeGlassButtonsSection())

        // 4. Scrolling content cards underneath floating bar (content layer is intentionally opaque, NEVER glass)
        let sectionHeader = BenchmarkStyle.makeLabel(
            text: "Opaque Content Layer (Scroll Under Floating Controls)",
            style: .headline,
            color: .label
        )
        contentStack.addArrangedSubview(sectionHeader)

        for idx in 1...6 {
            let card = BenchmarkStyle.makeContentCard()
            let title = BenchmarkStyle.makeLabel(text: "Content Surface #\(idx)", style: .headline)
            let body = BenchmarkStyle.makeLabel(
                text: "Per Apple HIG, scrolling content cards stay opaque so floating Liquid Glass controls maintain crisp optical refraction and hierarchy.",
                style: .subheadline,
                color: .secondaryLabel
            )
            let vStack = UIStackView(arrangedSubviews: [title, body])
            vStack.axis = .vertical
            vStack.spacing = 4
            vStack.isLayoutMarginsRelativeArrangement = true
            vStack.directionalLayoutMargins = NSDirectionalEdgeInsets(top: 14, leading: 14, bottom: 14, trailing: 14)
            vStack.translatesAutoresizingMaskIntoConstraints = false
            card.addSubview(vStack)
            NSLayoutConstraint.activate([
                vStack.topAnchor.constraint(equalTo: card.topAnchor),
                vStack.leadingAnchor.constraint(equalTo: card.leadingAnchor),
                vStack.trailingAnchor.constraint(equalTo: card.trailingAnchor),
                vStack.bottomAnchor.constraint(equalTo: card.bottomAnchor),
            ])
            contentStack.addArrangedSubview(card)
        }
    }

    private func makeMorphShowcaseSection() -> UIView {
        let card = BenchmarkStyle.makeContentCard()

        let header = BenchmarkStyle.makeLabel(
            text: "UIGlassContainerEffect & Sibling UIGlassEffect Morphing",
            style: .headline
        )
        statusLabel.accessibilityIdentifier = "suiteA.morphStatus"

        // Rich solid backdrop inside section so real refraction is visible on iOS 26+
        let stage = UIView()
        stage.backgroundColor = BenchmarkStyle.accentTint.withAlphaComponent(0.22)
        stage.layer.cornerCurve = .continuous
        stage.layer.cornerRadius = 14
        stage.clipsToBounds = true

        morphContainerView.translatesAutoresizingMaskIntoConstraints = false
        stage.addSubview(morphContainerView)

        morphStack.axis = .horizontal
        morphStack.spacing = 16
        morphStack.alignment = .center
        morphStack.distribution = .fillEqually
        morphStack.translatesAutoresizingMaskIntoConstraints = false
        morphContainerView.contentView.addSubview(morphStack)

        configureGlassPill(leftGlassPill, title: "Regular", symbol: "sparkles", id: "suiteA.regularPill")
        configureGlassPill(rightGlassPill, title: "Tinted", symbol: "checkmark.seal", id: "suiteA.tintedPill")
        configureGlassPill(clearGlassBadge, title: "Clear", symbol: "camera.aperture", id: "suiteA.clearPill")

        morphStack.addArrangedSubview(leftGlassPill)
        morphStack.addArrangedSubview(rightGlassPill)

        clearGlassBadge.translatesAutoresizingMaskIntoConstraints = false
        stage.addSubview(clearGlassBadge)

        let mergeButton = makeActionButton(
            title: "Toggle Container Merge",
            symbol: "arrow.left.and.right.circle",
            prominent: true,
            id: "suiteA.mergeButton"
        ) { [weak self] in
            self?.toggleClusterMerge()
        }

        let interactiveButton = makeActionButton(
            title: "Toggle Interactive Glass",
            symbol: "hand.tap",
            prominent: false,
            id: "suiteA.interactiveButton"
        ) { [weak self] in
            self?.toggleInteractiveGlass()
        }

        let controlsRow = UIStackView(arrangedSubviews: [mergeButton, interactiveButton])
        controlsRow.axis = .vertical
        controlsRow.spacing = 10

        let stack = UIStackView(arrangedSubviews: [header, statusLabel, stage, controlsRow])
        stack.axis = .vertical
        stack.spacing = 12
        stack.isLayoutMarginsRelativeArrangement = true
        stack.directionalLayoutMargins = NSDirectionalEdgeInsets(top: 14, leading: 14, bottom: 14, trailing: 14)
        stack.translatesAutoresizingMaskIntoConstraints = false
        card.addSubview(stack)

        NSLayoutConstraint.activate([
            morphContainerView.topAnchor.constraint(equalTo: stage.topAnchor, constant: 16),
            morphContainerView.leadingAnchor.constraint(equalTo: stage.leadingAnchor, constant: 16),
            morphContainerView.trailingAnchor.constraint(equalTo: stage.trailingAnchor, constant: -16),

            morphStack.topAnchor.constraint(equalTo: morphContainerView.contentView.topAnchor, constant: 8),
            morphStack.leadingAnchor.constraint(equalTo: morphContainerView.contentView.leadingAnchor, constant: 8),
            morphStack.trailingAnchor.constraint(equalTo: morphContainerView.contentView.trailingAnchor, constant: -8),
            morphStack.bottomAnchor.constraint(equalTo: morphContainerView.contentView.bottomAnchor, constant: -8),

            clearGlassBadge.topAnchor.constraint(equalTo: morphContainerView.bottomAnchor, constant: 12),
            clearGlassBadge.centerXAnchor.constraint(equalTo: stage.centerXAnchor),
            clearGlassBadge.bottomAnchor.constraint(equalTo: stage.bottomAnchor, constant: -16),

            stack.topAnchor.constraint(equalTo: card.topAnchor),
            stack.leadingAnchor.constraint(equalTo: card.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: card.trailingAnchor),
            stack.bottomAnchor.constraint(equalTo: card.bottomAnchor),
        ])

        return card
    }

    private func configureGlassPill(_ pill: UIVisualEffectView, title: String, symbol: String, id: String) {
        pill.translatesAutoresizingMaskIntoConstraints = false
        pill.accessibilityIdentifier = id
        pill.isAccessibilityElement = true
        pill.accessibilityLabel = "\(title) glass element"

        let icon = UIImageView(
            image: UIImage(systemName: symbol, withConfiguration: UIImage.SymbolConfiguration(textStyle: .subheadline))
        )
        icon.tintColor = .label
        icon.setContentHuggingPriority(.required, for: .horizontal)

        let label = BenchmarkStyle.makeLabel(text: title, style: .subheadline, weight: .semibold)
        let row = UIStackView(arrangedSubviews: [icon, label])
        row.axis = .horizontal
        row.spacing = 6
        row.alignment = .center
        row.isLayoutMarginsRelativeArrangement = true
        row.directionalLayoutMargins = NSDirectionalEdgeInsets(top: 10, leading: 14, bottom: 10, trailing: 14)
        row.translatesAutoresizingMaskIntoConstraints = false
        pill.contentView.addSubview(row)

        NSLayoutConstraint.activate([
            row.topAnchor.constraint(equalTo: pill.contentView.topAnchor),
            row.leadingAnchor.constraint(equalTo: pill.contentView.leadingAnchor),
            row.trailingAnchor.constraint(equalTo: pill.contentView.trailingAnchor),
            row.bottomAnchor.constraint(equalTo: pill.contentView.bottomAnchor),
            pill.heightAnchor.constraint(greaterThanOrEqualToConstant: 44),
        ])
    }

    private func makeNativeGlassButtonsSection() -> UIView {
        let card = BenchmarkStyle.makeContentCard()
        let title = BenchmarkStyle.makeLabel(text: "Native Glass Button Configurations", style: .headline)
        let subtitle = BenchmarkStyle.makeLabel(
            text: "Uses .prominentGlass(), .glass(), and .clearGlass() on iOS 26+, degrading to .filled() / .tinted() / .gray() on iOS 16–25.",
            style: .footnote,
            color: .secondaryLabel
        )

        let prominent = makeGlassPresetButton(kind: .prominent, title: "Prominent Glass", symbol: "star.fill", id: "suiteA.btnProminent")
        let regular = makeGlassPresetButton(kind: .regular, title: "Regular Glass", symbol: "slider.horizontal.3", id: "suiteA.btnRegular")
        let clear = makeGlassPresetButton(kind: .clear, title: "Clear Glass", symbol: "eye", id: "suiteA.btnClear")

        let stack = UIStackView(arrangedSubviews: [title, subtitle, prominent, regular, clear])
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
        return card
    }

    private enum GlassButtonKind {
        case prominent
        case regular
        case clear
    }

    private func makeGlassPresetButton(
        kind: GlassButtonKind,
        title: String,
        symbol: String,
        id: String,
        customAction: (() -> Void)? = nil
    ) -> UIButton {
        var config: UIButton.Configuration
        let mode = BenchmarkStyle.currentGlassMode()
        #if compiler(>=6.2)
        if #available(iOS 26.0, *), mode == .nativeLiquidGlass {
            switch kind {
            case .prominent: config = .prominentGlass()
            case .regular: config = .glass()
            case .clear: config = .clearGlass()
            }
        } else {
            config = fallbackButtonConfiguration(for: kind)
        }
        #else
        config = fallbackButtonConfiguration(for: kind)
        #endif

        config.title = title
        config.image = UIImage(systemName: symbol)
        config.imagePadding = 8
        config.cornerStyle = .capsule

        let button = UIButton(configuration: config, primaryAction: UIAction { [weak self] _ in
            if let customAction {
                customAction()
            } else {
                UISelectionFeedbackGenerator().selectionChanged()
                self?.statusLabel.text = "Tapped: \(title)"
            }
        })
        button.titleLabel?.adjustsFontForContentSizeCategory = true
        button.accessibilityIdentifier = id
        BenchmarkStyle.applyStandardButtonMinimumTarget(button)
        return button
    }

    private func fallbackButtonConfiguration(for kind: GlassButtonKind) -> UIButton.Configuration {
        switch kind {
        case .prominent:
            var c = UIButton.Configuration.filled()
            c.baseBackgroundColor = BenchmarkStyle.accentTint
            return c
        case .regular:
            return .tinted()
        case .clear:
            return .gray()
        }
    }

    private func makeActionButton(
        title: String,
        symbol: String,
        prominent: Bool,
        id: String,
        handler: @escaping () -> Void
    ) -> UIButton {
        var config: UIButton.Configuration = prominent ? .filled() : .tinted()
        if prominent {
            config.baseBackgroundColor = BenchmarkStyle.accentTint
        }
        config.title = title
        config.image = UIImage(systemName: symbol)
        config.imagePadding = 6
        config.cornerStyle = .capsule
        let button = UIButton(configuration: config, primaryAction: UIAction { _ in handler() })
        button.titleLabel?.adjustsFontForContentSizeCategory = true
        button.accessibilityIdentifier = id
        BenchmarkStyle.applyStandardButtonMinimumTarget(button)
        return button
    }

    private func configureFloatingControlBar() {
        floatingBarHost.translatesAutoresizingMaskIntoConstraints = false
        floatingBarHost.accessibilityIdentifier = "suiteA.floatingControlBar"
        view.addSubview(floatingBarHost)

        floatingGlassContainer.translatesAutoresizingMaskIntoConstraints = false
        floatingBarHost.addSubview(floatingGlassContainer)

        floatingBarStack.axis = .horizontal
        floatingBarStack.spacing = 10
        floatingBarStack.alignment = .center
        floatingBarStack.isLayoutMarginsRelativeArrangement = true
        floatingBarStack.directionalLayoutMargins = NSDirectionalEdgeInsets(top: 6, leading: 10, bottom: 6, trailing: 10)
        floatingBarStack.translatesAutoresizingMaskIntoConstraints = false
        floatingGlassContainer.contentView.addSubview(floatingBarStack)

        let topBtn = makeGlassPresetButton(kind: .regular, title: "Top", symbol: "arrow.up.to.line", id: "suiteA.floatTop") { [weak self] in
            guard let self else { return }
            let offset = CGPoint(x: 0, y: -self.scrollView.adjustedContentInset.top)
            self.scrollView.setContentOffset(offset, animated: !UIAccessibility.isReduceMotionEnabled)
            self.statusLabel.text = "Scrolled to top via floating bar"
        }

        let morphBtn = makeGlassPresetButton(kind: .prominent, title: "Morph", symbol: "sparkles", id: "suiteA.floatMorph") { [weak self] in
            self?.toggleClusterMerge()
        }

        floatingBarStack.addArrangedSubview(topBtn)
        floatingBarStack.addArrangedSubview(morphBtn)

        NSLayoutConstraint.activate([
            floatingBarHost.centerXAnchor.constraint(equalTo: view.safeAreaLayoutGuide.centerXAnchor),
            floatingBarHost.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor, constant: -14),

            floatingGlassContainer.topAnchor.constraint(equalTo: floatingBarHost.topAnchor),
            floatingGlassContainer.leadingAnchor.constraint(equalTo: floatingBarHost.leadingAnchor),
            floatingGlassContainer.trailingAnchor.constraint(equalTo: floatingBarHost.trailingAnchor),
            floatingGlassContainer.bottomAnchor.constraint(equalTo: floatingBarHost.bottomAnchor),

            floatingBarStack.topAnchor.constraint(equalTo: floatingGlassContainer.contentView.topAnchor),
            floatingBarStack.leadingAnchor.constraint(equalTo: floatingGlassContainer.contentView.leadingAnchor),
            floatingBarStack.trailingAnchor.constraint(equalTo: floatingGlassContainer.contentView.trailingAnchor),
            floatingBarStack.bottomAnchor.constraint(equalTo: floatingGlassContainer.contentView.bottomAnchor),
        ])

        #if compiler(>=6.2)
        if #available(iOS 26.0, *) {
            // Native iOS 26 scroll-edge interaction so content fades cleanly beneath floating controls
            let edgeInteraction = UIScrollEdgeElementContainerInteraction()
            edgeInteraction.scrollView = scrollView
            edgeInteraction.edge = .bottom
            floatingBarHost.addInteraction(edgeInteraction)
        }
        #endif
    }

    private func refreshGlassSurfaces() {
        let mode = BenchmarkStyle.currentGlassMode()

        #if compiler(>=6.2)
        if #available(iOS 26.0, *), mode == .nativeLiquidGlass {
            let containerEffect = UIGlassContainerEffect()
            containerEffect.spacing = isClusterMerged ? 28 : 8
            morphContainerView.effect = containerEffect
            morphContainerView.backgroundColor = nil
            morphContainerView.layer.borderWidth = 0

            let regularEffect = UIGlassEffect(style: .regular)
            regularEffect.isInteractive = isInteractiveGlassEnabled
            leftGlassPill.effect = regularEffect
            leftGlassPill.backgroundColor = nil
            leftGlassPill.layer.borderWidth = 0
            leftGlassPill.cornerConfiguration = .capsule()

            let tintedEffect = UIGlassEffect(style: .regular)
            tintedEffect.isInteractive = isInteractiveGlassEnabled
            tintedEffect.tintColor = BenchmarkStyle.accentTint.withAlphaComponent(0.35)
            rightGlassPill.effect = tintedEffect
            rightGlassPill.backgroundColor = nil
            rightGlassPill.layer.borderWidth = 0
            rightGlassPill.cornerConfiguration = .capsule()

            let clearEffect = UIGlassEffect(style: .clear)
            clearEffect.isInteractive = isInteractiveGlassEnabled
            clearGlassBadge.effect = clearEffect
            clearGlassBadge.backgroundColor = nil
            clearGlassBadge.layer.borderWidth = 0
            clearGlassBadge.cornerConfiguration = .capsule()

            let floatContainer = UIGlassContainerEffect()
            floatContainer.spacing = 12
            floatingGlassContainer.effect = floatContainer
            floatingGlassContainer.backgroundColor = nil
            floatingGlassContainer.layer.borderWidth = 0
            floatingGlassContainer.cornerConfiguration = .capsule()
            return
        }
        #endif

        // Honest native opaque UIKit fallback for iOS 16–25 / Pre-26 SDK / Reduce Transparency.
        // Explicitly does NOT apply UIBlurEffect, fake translucent gradients, or glass shadows.
        let fallbackContainers: [(UIVisualEffectView, UIColor)] = [
            (morphContainerView, .clear),
            (leftGlassPill, .secondarySystemBackground),
            (rightGlassPill, BenchmarkStyle.accentTint.withAlphaComponent(0.18)),
            (clearGlassBadge, .tertiarySystemBackground),
            (floatingGlassContainer, .secondarySystemBackground),
        ]
        for (effectView, fill) in fallbackContainers {
            effectView.effect = nil
            effectView.backgroundColor = fill
            effectView.layer.cornerCurve = .continuous
            effectView.layer.cornerRadius = 22
            effectView.clipsToBounds = true
            if fill != .clear {
                BenchmarkStyle.applyHairlineBorder(to: effectView, traitCollection: traitCollection)
            } else {
                effectView.layer.borderWidth = 0
            }
        }
    }

    private func toggleClusterMerge() {
        isClusterMerged.toggle()
        UISelectionFeedbackGenerator().selectionChanged()
        let updates = {
            self.morphStack.spacing = self.isClusterMerged ? 4 : 16
            self.refreshGlassSurfaces()
            self.morphContainerView.layoutIfNeeded()
        }
        statusLabel.text = isClusterMerged
            ? "Glass cluster: Merged (spacing 4 pt, container threshold 28 pt)"
            : "Glass cluster: Expanded (spacing 16 pt, container threshold 8 pt)"

        if UIAccessibility.isReduceMotionEnabled {
            updates()
        } else if #available(iOS 17.0, *) {
            UIView.animate(springDuration: 0.36, bounce: 0.16, animations: updates)
        } else {
            UIView.animate(withDuration: 0.36, delay: 0, usingSpringWithDamping: 0.85, initialSpringVelocity: 0, animations: updates)
        }
    }

    private func toggleInteractiveGlass() {
        isInteractiveGlassEnabled.toggle()
        UISelectionFeedbackGenerator().selectionChanged()
        refreshGlassSurfaces()
        statusLabel.text = "UIGlassEffect.isInteractive = \(isInteractiveGlassEnabled)"
    }

    @objc private func handleAccessibilityChanged() {
        refreshGlassSurfaces()
    }
}
