import UIKit

/// Minimal native Liquid Glass floating dock:
/// - Left: 3-item navigation capsule (`资料库`, `空间`, `插件`) inside a real `UIGlassEffect(.regular)`.
/// - Right: Detached circular Liquid Glass `+` action button (`UIButton.Configuration.glass()`) opening native `UIMenu`.
/// Both sit inside a single `UIGlassContainerEffect` on iOS 26+ for unified optical compositing.
/// On iOS 16–25 or Reduce Transparency, degrades honestly to opaque elevated native surfaces (zero fake UIBlurEffect).
@MainActor
final class ArcaFloatingDockView: UIView {

    struct TabSpec {
        let id: String
        let title: String
        let symbol: String
        let selectedSymbol: String
    }

    private let glassContainerView = UIVisualEffectView(effect: nil)
    private let rowStack = UIStackView()
    private let navPillView = UIVisualEffectView(effect: nil)
    private let tabsStack = UIStackView()
    private var tabButtons: [UIButton] = []
    private let tabSpecs: [TabSpec]

    private let addButton: UIButton
    private let onSelectTab: (Int) -> Void
    private var selectedIndex: Int = 0

    #if compiler(>=6.2)
    private var activeEdgeInteraction: UIInteraction?
    #endif

    init(
        tabs: [TabSpec],
        onSelectTab: @escaping (Int) -> Void,
        onImportIPA: @escaping () -> Void
    ) {
        self.tabSpecs = tabs
        self.onSelectTab = onSelectTab
        self.addButton = Self.makeAddButton(onImportIPA: onImportIPA)
        super.init(frame: .zero)

        buildHierarchy()
        applySurfaces()
        updateSelectedTab(0, animated: false)

        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleReduceTransparencyChanged),
            name: UIAccessibility.reduceTransparencyStatusDidChangeNotification,
            object: nil
        )
    }

    required init?(coder: NSCoder) {
        fatalError("Programmatic UIKit only")
    }

    deinit {
        NotificationCenter.default.removeObserver(self)
    }

    /// Connects this floating dock to the currently visible tab's primary scroll view on iOS 26+
    /// so scrolling content receives the native soft scroll-edge fade beneath the glass dock.
    func bindScrollEdge(to scrollView: UIScrollView?) {
        #if compiler(>=6.2)
        if #available(iOS 26.0, *) {
            if let existing = activeEdgeInteraction {
                removeInteraction(existing)
                activeEdgeInteraction = nil
            }
            guard let scrollView else { return }
            let interaction = UIScrollEdgeElementContainerInteraction()
            interaction.scrollView = scrollView
            interaction.edge = .bottom
            addInteraction(interaction)
            activeEdgeInteraction = interaction
        }
        #endif
    }

    func updateSelectedTab(_ index: Int, animated: Bool) {
        guard index >= 0, index < tabButtons.count else { return }
        selectedIndex = index

        let apply = {
            for (idx, button) in self.tabButtons.enumerated() {
                let spec = self.tabSpecs[idx]
                let isSelected = (idx == index)
                var cfg = button.configuration ?? .plain()
                cfg.image = UIImage(
                    systemName: isSelected ? spec.selectedSymbol : spec.symbol,
                    withConfiguration: UIImage.SymbolConfiguration(pointSize: 17, weight: isSelected ? .semibold : .medium)
                )
                cfg.baseForegroundColor = isSelected ? ArcaTheme.sageInk : ArcaTheme.secondaryText
                cfg.background.backgroundColor = isSelected ? ArcaTheme.sageWash : .clear
                cfg.background.cornerRadius = 22
                cfg.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { incoming in
                    var out = incoming
                    out.font = UIFont.systemFont(ofSize: 11, weight: isSelected ? .semibold : .medium)
                    return out
                }
                button.configuration = cfg
                button.isSelected = isSelected
                button.accessibilityTraits = isSelected ? [.button, .selected] : [.button]
            }
        }

        if animated {
            ArcaTheme.animate(apply)
        } else {
            apply()
        }
    }

    private func buildHierarchy() {
        glassContainerView.translatesAutoresizingMaskIntoConstraints = false
        addSubview(glassContainerView)

        rowStack.axis = .horizontal
        rowStack.spacing = 12
        rowStack.alignment = .center
        rowStack.translatesAutoresizingMaskIntoConstraints = false
        glassContainerView.contentView.addSubview(rowStack)

        navPillView.translatesAutoresizingMaskIntoConstraints = false
        tabsStack.axis = .horizontal
        tabsStack.spacing = 2
        tabsStack.distribution = .fillEqually
        tabsStack.alignment = .fill
        tabsStack.isLayoutMarginsRelativeArrangement = true
        tabsStack.directionalLayoutMargins = NSDirectionalEdgeInsets(top: 5, leading: 6, bottom: 5, trailing: 6)
        tabsStack.translatesAutoresizingMaskIntoConstraints = false
        navPillView.contentView.addSubview(tabsStack)

        for (index, spec) in tabSpecs.enumerated() {
            var cfg = UIButton.Configuration.plain()
            cfg.title = spec.title
            cfg.imagePlacement = .top
            cfg.imagePadding = 2
            cfg.contentInsets = NSDirectionalEdgeInsets(top: 6, leading: 8, bottom: 6, trailing: 8)
            let button = UIButton(configuration: cfg, primaryAction: UIAction { [weak self] _ in
                guard let self, self.selectedIndex != index else { return }
                ArcaTheme.selectionHaptic()
                self.updateSelectedTab(index, animated: true)
                self.onSelectTab(index)
            })
            button.titleLabel?.numberOfLines = 1
            button.titleLabel?.adjustsFontSizeToFitWidth = true
            button.titleLabel?.minimumScaleFactor = 0.85
            button.accessibilityIdentifier = "arca.tab.\(spec.id)"
            tabButtons.append(button)
            tabsStack.addArrangedSubview(button)
        }

        addButton.translatesAutoresizingMaskIntoConstraints = false
        rowStack.addArrangedSubview(navPillView)
        rowStack.addArrangedSubview(addButton)

        NSLayoutConstraint.activate([
            glassContainerView.topAnchor.constraint(equalTo: topAnchor),
            glassContainerView.leadingAnchor.constraint(equalTo: leadingAnchor),
            glassContainerView.trailingAnchor.constraint(equalTo: trailingAnchor),
            glassContainerView.bottomAnchor.constraint(equalTo: bottomAnchor),

            rowStack.topAnchor.constraint(equalTo: glassContainerView.contentView.topAnchor),
            rowStack.leadingAnchor.constraint(equalTo: glassContainerView.contentView.leadingAnchor),
            rowStack.trailingAnchor.constraint(equalTo: glassContainerView.contentView.trailingAnchor),
            rowStack.bottomAnchor.constraint(equalTo: glassContainerView.contentView.bottomAnchor),

            tabsStack.topAnchor.constraint(equalTo: navPillView.contentView.topAnchor),
            tabsStack.leadingAnchor.constraint(equalTo: navPillView.contentView.leadingAnchor),
            tabsStack.trailingAnchor.constraint(equalTo: navPillView.contentView.trailingAnchor),
            tabsStack.bottomAnchor.constraint(equalTo: navPillView.contentView.bottomAnchor),

            navPillView.heightAnchor.constraint(equalToConstant: 58),
            addButton.widthAnchor.constraint(equalToConstant: 58),
            addButton.heightAnchor.constraint(equalToConstant: 58),
        ])
    }

    private static func makeAddButton(onImportIPA: @escaping () -> Void) -> UIButton {
        var cfg: UIButton.Configuration
        #if compiler(>=6.2)
        if #available(iOS 26.0, *), !UIAccessibility.isReduceTransparencyEnabled {
            cfg = .glass()
        } else {
            cfg = .filled()
            cfg.baseBackgroundColor = ArcaTheme.surfaceBackground
        }
        #else
        cfg = .filled()
        cfg.baseBackgroundColor = ArcaTheme.surfaceBackground
        #endif

        cfg.image = UIImage(
            systemName: "plus",
            withConfiguration: UIImage.SymbolConfiguration(pointSize: 20, weight: .semibold)
        )
        cfg.baseForegroundColor = ArcaTheme.sageInk
        cfg.cornerStyle = .capsule

        let button = UIButton(configuration: cfg)
        button.accessibilityLabel = "导入与添加"
        button.accessibilityIdentifier = "arca.dock.add"
        button.showsMenuAsPrimaryAction = true
        button.menu = UIMenu(children: [
            UIAction(
                title: "从文件导入 IPA",
                image: UIImage(systemName: "doc.badge.plus")
            ) { _ in
                ArcaTheme.lightImpactHaptic()
                onImportIPA()
            }
        ])
        return button
    }

    private func applySurfaces() {
        let reduceTransparency = UIAccessibility.isReduceTransparencyEnabled
        let scale = max(traitCollection.displayScale, 1.0)

        #if compiler(>=6.2)
        if #available(iOS 26.0, *), !reduceTransparency {
            let container = UIGlassContainerEffect()
            container.spacing = 12
            glassContainerView.effect = container

            let navGlass = UIGlassEffect(style: .regular)
            navGlass.isInteractive = true
            navPillView.effect = navGlass
            navPillView.backgroundColor = nil
            navPillView.layer.borderWidth = 0
            navPillView.cornerConfiguration = .capsule()

            var addCfg = UIButton.Configuration.glass()
            addCfg.image = UIImage(
                systemName: "plus",
                withConfiguration: UIImage.SymbolConfiguration(pointSize: 20, weight: .semibold)
            )
            addCfg.baseForegroundColor = ArcaTheme.sageInk
            addCfg.cornerStyle = .capsule
            addButton.configuration = addCfg
            addButton.layer.borderWidth = 0
            return
        }
        #endif

        // Honest native opaque fallback on iOS 16–25 / Reduce Transparency (zero fake UIBlurEffect)
        glassContainerView.effect = nil
        navPillView.effect = nil
        navPillView.backgroundColor = ArcaTheme.surfaceBackground
        navPillView.layer.cornerCurve = .continuous
        navPillView.layer.cornerRadius = 29
        navPillView.clipsToBounds = true
        navPillView.layer.borderWidth = 1.0 / scale
        navPillView.layer.borderColor = ArcaTheme.separator.resolvedColor(with: traitCollection).cgColor

        var addCfg = UIButton.Configuration.filled()
        addCfg.baseBackgroundColor = ArcaTheme.surfaceBackground
        addCfg.baseForegroundColor = ArcaTheme.sageInk
        addCfg.image = UIImage(
            systemName: "plus",
            withConfiguration: UIImage.SymbolConfiguration(pointSize: 20, weight: .semibold)
        )
        addCfg.cornerStyle = .capsule
        addButton.configuration = addCfg
        addButton.layer.cornerRadius = 29
        addButton.layer.borderWidth = 1.0 / scale
        addButton.layer.borderColor = ArcaTheme.separator.resolvedColor(with: traitCollection).cgColor
    }

    override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        applySurfaces()
    }

    @objc private func handleReduceTransparencyChanged() {
        applySurfaces()
    }
}
