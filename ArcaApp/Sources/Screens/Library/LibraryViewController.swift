import UIKit

/// Arca Resource Library Home Screen (`资源库`) — Dark Liquid Glass · Purple Accent.
/// - Compact, tightly balanced header:
///   • Left: "资源库" + dynamic count badge [N] + "已安装的应用" subtitle (zero brand filler or redundant text).
///   • Right: Two matched circular Liquid Glass buttons with Purple Accent icons:
///     1. Refresh (`arrow.clockwise`) -> Refresh All (`全部续签`)
///     2. Add (`plus`) -> Import IPA menu
/// - Body: Independent floating Liquid Glass app cards with generous, clear spacing (12pt).
/// - Strict interactions:
///   • Tap card body -> no-op (zero navigation)
///   • Long-press card -> native UIKit context menu (Renew / Details / Copy Bundle ID)
///   • Tap card "续签" -> renew that single app
@MainActor
final class LibraryViewController: UIViewController {

    private enum Section: Int, Hashable {
        case apps
    }

    private enum Item: Hashable {
        case app(String)
        case emptyState
    }

    private let environment: ArcaEnvironment
    private weak var coordinator: ArcaCoordinator?
    private var observerID: UUID?

    private let backdropView = ArcaAmbientBackdropView()
    private lazy var collectionView = makeCollectionView()
    private var dataSource: UICollectionViewDiffableDataSource<Section, Item>!

    init(environment: ArcaEnvironment, coordinator: ArcaCoordinator) {
        self.environment = environment
        self.coordinator = coordinator
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) {
        fatalError("Programmatic UIKit only")
    }

    deinit {
        if let observerID {
            let env = environment
            Task { @MainActor in
                env.removeObserver(observerID)
            }
        }
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = ArcaTheme.canvasBackground
        navigationItem.title = "资源库"

        configureBackdropAndCollectionView()
        configureDataSource()
        refreshAll(animating: false)

        observerID = environment.addObserver { [weak self] in
            self?.refreshAll(animating: true)
        }
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        navigationController?.setNavigationBarHidden(true, animated: animated)
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        // Restore native navigation bar automatically when pushing secondary views (e.g. App Detail)
        if navigationController?.topViewController !== self {
            navigationController?.setNavigationBarHidden(false, animated: animated)
        }
    }

    // MARK: - Layout & Setup

    private func configureBackdropAndCollectionView() {
        backdropView.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(backdropView)
        view.addSubview(collectionView)

        NSLayoutConstraint.activate([
            backdropView.topAnchor.constraint(equalTo: view.topAnchor),
            backdropView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            backdropView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            backdropView.bottomAnchor.constraint(equalTo: view.bottomAnchor),

            collectionView.topAnchor.constraint(equalTo: view.topAnchor),
            collectionView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            collectionView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            collectionView.bottomAnchor.constraint(equalTo: view.bottomAnchor),
        ])
    }

    private func makeCollectionView() -> UICollectionView {
        let layout = UICollectionViewCompositionalLayout { [weak self] _, _ in
            let isEmpty = self?.environment.store.installedApps.isEmpty ?? true
            let estHeight: CGFloat = isEmpty ? 124 : 84
            let itemSize = NSCollectionLayoutSize(widthDimension: .fractionalWidth(1.0), heightDimension: .estimated(estHeight))
            let item = NSCollectionLayoutItem(layoutSize: itemSize)
            let group = NSCollectionLayoutGroup.vertical(layoutSize: itemSize, subitems: [item])

            let section = NSCollectionLayoutSection(group: group)
            section.interGroupSpacing = 12
            section.contentInsets = NSDirectionalEdgeInsets(top: 14, leading: 16, bottom: 24, trailing: 16)

            let headerSize = NSCollectionLayoutSize(widthDimension: .fractionalWidth(1.0), heightDimension: .estimated(74))
            let header = NSCollectionLayoutBoundarySupplementaryItem(
                layoutSize: headerSize,
                elementKind: UICollectionView.elementKindSectionHeader,
                alignment: .top
            )
            section.boundarySupplementaryItems = [header]
            return section
        }

        let cv = UICollectionView(frame: .zero, collectionViewLayout: layout)
        cv.backgroundColor = .clear
        cv.alwaysBounceVertical = true
        cv.showsVerticalScrollIndicator = false
        cv.translatesAutoresizingMaskIntoConstraints = false
        cv.delegate = self
        return cv
    }

    private func configureDataSource() {
        let appReg = UICollectionView.CellRegistration<LibraryAppCell, String> { [weak self] cell, _, appID in
            guard let self,
                  let app = self.environment.store.installedApps.first(where: { $0.id == appID }) else { return }
            cell.configure(
                with: app,
                canRenew: self.environment.store.canRenew,
                onRenew: { [weak self] in
                    self?.environment.store.renewApp(id: app.id)
                }
            )
        }

        let emptyReg = UICollectionView.CellRegistration<LibraryGlassEmptyStateCell, Void> { [weak self] cell, _, _ in
            guard let self else { return }
            let isLive = (self.environment.store.mode == .live)
            cell.configure(
                title: "暂无已安装的应用",
                subtitle: isLive
                    ? "点击右上角「+」导入 IPA，或前往「设置」管理账户与设备配对。"
                    : "当前列表为空。"
            )
        }

        let headerReg = UICollectionView.SupplementaryRegistration<LibraryGlassHeaderView>(
            elementKind: UICollectionView.elementKindSectionHeader
        ) { [weak self] header, _, _ in
            guard let self else { return }
            self.applyHeader(header)
        }

        dataSource = UICollectionViewDiffableDataSource<Section, Item>(collectionView: collectionView) {
            collectionView, indexPath, item in
            switch item {
            case .app(let id):
                return collectionView.dequeueConfiguredReusableCell(using: appReg, for: indexPath, item: id)
            case .emptyState:
                return collectionView.dequeueConfiguredReusableCell(using: emptyReg, for: indexPath, item: ())
            }
        }

        dataSource.supplementaryViewProvider = { collectionView, _, indexPath in
            collectionView.dequeueConfiguredReusableSupplementary(using: headerReg, for: indexPath)
        }
    }

    private func applyHeader(_ header: LibraryGlassHeaderView) {
        let apps = environment.store.installedApps
        header.configure(
            appCount: apps.count,
            canRefreshAll: !apps.isEmpty && environment.store.canRenew,
            onRefreshAll: { [weak self] in
                ArcaTheme.mediumImpactHaptic()
                self?.environment.store.renewAllApps()
            },
            onImportIPA: { [weak self] in
                ArcaTheme.lightImpactHaptic()
                self?.coordinator?.presentIPAImport()
            }
        )
    }

    private func refreshAll(animating: Bool) {
        let existing = dataSource.snapshot()
        var snap = NSDiffableDataSourceSnapshot<Section, Item>()
        snap.appendSections([.apps])

        let apps = environment.store.installedApps
        if apps.isEmpty {
            snap.appendItems([.emptyState], toSection: .apps)
        } else {
            snap.appendItems(apps.map { Item.app($0.id) }, toSection: .apps)
        }

        let existingSet = Set(existing.itemIdentifiers)
        let toReconfigure = snap.itemIdentifiers.filter { existingSet.contains($0) }
        if !toReconfigure.isEmpty {
            snap.reconfigureItems(toReconfigure)
        }

        dataSource.apply(snap, animatingDifferences: animating && !UIAccessibility.isReduceMotionEnabled)

        if let header = collectionView.supplementaryView(
            forElementKind: UICollectionView.elementKindSectionHeader,
            at: IndexPath(item: 0, section: 0)
        ) as? LibraryGlassHeaderView {
            applyHeader(header)
        }
    }
}

// MARK: - Strict Interaction Rules (No tap navigation; Long-press context menu only)

extension LibraryViewController: UICollectionViewDelegate {
    func collectionView(_ collectionView: UICollectionView, shouldHighlightItemAt indexPath: IndexPath) -> Bool {
        false
    }

    func collectionView(_ collectionView: UICollectionView, didSelectItemAt indexPath: IndexPath) {
        // Strict rule: tapping the app card itself performs no action.
    }

    func collectionView(
        _ collectionView: UICollectionView,
        contextMenuConfigurationForItemsAt indexPaths: [IndexPath],
        point: CGPoint
    ) -> UIContextMenuConfiguration? {
        guard let indexPath = indexPaths.first,
              let item = dataSource.itemIdentifier(for: indexPath),
              case .app(let appID) = item,
              let app = environment.store.installedApps.first(where: { $0.id == appID }) else {
            return nil
        }

        let canRenew = environment.store.canRenew
        return UIContextMenuConfiguration(identifier: indexPath as NSIndexPath, previewProvider: nil) { [weak self] _ in
            let renewAction = UIAction(
                title: "续签应用",
                image: UIImage(systemName: "arrow.clockwise"),
                attributes: canRenew ? [] : [.disabled]
            ) { _ in
                ArcaTheme.mediumImpactHaptic()
                self?.environment.store.renewApp(id: app.id)
            }

            let detailAction = UIAction(
                title: "应用详情",
                image: UIImage(systemName: "info.circle")
            ) { _ in
                self?.coordinator?.showAppDetail(appID: app.id, from: self?.navigationController)
            }

            let copyIDAction = UIAction(
                title: "复制 Bundle ID",
                image: UIImage(systemName: "doc.on.doc")
            ) { _ in
                UIPasteboard.general.string = app.bundleIdentifier
                ArcaTheme.lightImpactHaptic()
            }

            return UIMenu(title: app.name, children: [renewAction, detailAction, copyIDAction])
        }
    }

    func collectionView(
        _ collectionView: UICollectionView,
        contextMenuConfiguration configuration: UIContextMenuConfiguration,
        highlightPreviewForItemAt indexPath: IndexPath
    ) -> UITargetedPreview? {
        guard let cell = collectionView.cellForItem(at: indexPath) as? LibraryAppCell else { return nil }
        let params = UIPreviewParameters()
        params.backgroundColor = .clear
        params.visiblePath = UIBezierPath(roundedRect: cell.cardPreviewView.bounds, cornerRadius: ArcaTheme.Radius.card)
        return UITargetedPreview(view: cell.cardPreviewView, parameters: params)
    }

    func collectionView(
        _ collectionView: UICollectionView,
        contextMenuConfiguration configuration: UIContextMenuConfiguration,
        dismissalPreviewForItemAt indexPath: IndexPath
    ) -> UITargetedPreview? {
        guard let cell = collectionView.cellForItem(at: indexPath) as? LibraryAppCell else { return nil }
        let params = UIPreviewParameters()
        params.backgroundColor = .clear
        params.visiblePath = UIBezierPath(roundedRect: cell.cardPreviewView.bounds, cornerRadius: ArcaTheme.Radius.card)
        return UITargetedPreview(view: cell.cardPreviewView, parameters: params)
    }
}

// MARK: - Compact Resource Library Header ("资源库 [N]" + "已安装的应用" + [↻] [+])

@MainActor
private final class LibraryGlassHeaderView: UICollectionReusableView {

    private let titleLabel = ArcaTheme.label("资源库", style: .largeTitle, weight: .bold, color: ArcaTheme.primaryText, lines: 1)
    private let countBadgeContainer = UIView()
    private let countBadgeLabel = ArcaTheme.label("0", style: .subheadline, weight: .semibold, color: ArcaTheme.accentHighlight, lines: 1)
    private let subtitleLabel = ArcaTheme.label("已安装的应用", style: .subheadline, weight: .regular, color: ArcaTheme.secondaryText, lines: 1)

    private let glassButtonsContainer = UIVisualEffectView(effect: nil)
    private let refreshButton = CircularLiquidGlassIconButton(symbol: "arrow.clockwise", accessibilityLabel: "全部续签")
    private let addButton = CircularLiquidGlassIconButton(symbol: "plus", accessibilityLabel: "添加应用")

    private var onRefreshAll: (() -> Void)?
    private var onImportIPA: (() -> Void)?

    override init(frame: CGRect) {
        super.init(frame: frame)
        setup()
        applyGlassContainer()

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

    override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        applyGlassContainer()
        updateCountBadgeAppearance()
    }

    @objc private func handleReduceTransparencyChanged() {
        applyGlassContainer()
        refreshButton.refreshSurface()
        addButton.refreshSurface()
    }

    private func setup() {
        countBadgeLabel.font = ArcaTheme.monospacedDigitFont(for: .subheadline, weight: .semibold)
        countBadgeLabel.textAlignment = .center
        countBadgeLabel.translatesAutoresizingMaskIntoConstraints = false

        countBadgeContainer.translatesAutoresizingMaskIntoConstraints = false
        countBadgeContainer.layer.cornerCurve = .continuous
        countBadgeContainer.layer.cornerRadius = 11
        countBadgeContainer.addSubview(countBadgeLabel)
        updateCountBadgeAppearance()

        let titleRow = UIStackView(arrangedSubviews: [titleLabel, countBadgeContainer])
        titleRow.axis = .horizontal
        titleRow.alignment = .center
        titleRow.spacing = 9

        let leftStack = UIStackView(arrangedSubviews: [titleRow, subtitleLabel])
        leftStack.axis = .vertical
        leftStack.alignment = .leading
        leftStack.spacing = 4
        leftStack.translatesAutoresizingMaskIntoConstraints = false

        refreshButton.accessibilityIdentifier = "arca.library.refreshAll"
        refreshButton.addAction(UIAction { [weak self] _ in
            self?.onRefreshAll?()
        }, for: .touchUpInside)

        addButton.accessibilityIdentifier = "arca.library.add"
        addButton.showsMenuAsPrimaryAction = true
        addButton.menu = UIMenu(children: [
            UIAction(
                title: "从文件导入 IPA",
                image: UIImage(systemName: "doc.badge.plus")
            ) { [weak self] _ in
                self?.onImportIPA?()
            }
        ])

        let buttonsStack = UIStackView(arrangedSubviews: [refreshButton, addButton])
        buttonsStack.axis = .horizontal
        buttonsStack.alignment = .center
        buttonsStack.spacing = 10
        buttonsStack.translatesAutoresizingMaskIntoConstraints = false

        glassButtonsContainer.translatesAutoresizingMaskIntoConstraints = false
        glassButtonsContainer.contentView.addSubview(buttonsStack)

        addSubview(leftStack)
        addSubview(glassButtonsContainer)

        NSLayoutConstraint.activate([
            countBadgeContainer.heightAnchor.constraint(equalToConstant: 22),
            countBadgeContainer.widthAnchor.constraint(greaterThanOrEqualToConstant: 30),
            countBadgeLabel.topAnchor.constraint(equalTo: countBadgeContainer.topAnchor, constant: 1),
            countBadgeLabel.bottomAnchor.constraint(equalTo: countBadgeContainer.bottomAnchor, constant: -1),
            countBadgeLabel.leadingAnchor.constraint(equalTo: countBadgeContainer.leadingAnchor, constant: 9),
            countBadgeLabel.trailingAnchor.constraint(equalTo: countBadgeContainer.trailingAnchor, constant: -9),

            leftStack.topAnchor.constraint(equalTo: topAnchor, constant: 10),
            leftStack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 4),
            leftStack.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -4),
            leftStack.trailingAnchor.constraint(lessThanOrEqualTo: glassButtonsContainer.leadingAnchor, constant: -12),

            buttonsStack.topAnchor.constraint(equalTo: glassButtonsContainer.contentView.topAnchor),
            buttonsStack.leadingAnchor.constraint(equalTo: glassButtonsContainer.contentView.leadingAnchor),
            buttonsStack.trailingAnchor.constraint(equalTo: glassButtonsContainer.contentView.trailingAnchor),
            buttonsStack.bottomAnchor.constraint(equalTo: glassButtonsContainer.contentView.bottomAnchor),

            glassButtonsContainer.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -2),
            glassButtonsContainer.centerYAnchor.constraint(equalTo: titleRow.centerYAnchor),
        ])
    }

    private func updateCountBadgeAppearance() {
        let scale = max(traitCollection.displayScale, 2.0)
        countBadgeContainer.backgroundColor = ArcaTheme.accentTintFill
        countBadgeContainer.layer.borderWidth = 1.0 / scale
        countBadgeContainer.layer.borderColor = ArcaTheme.accentGlassBorder.resolvedColor(with: traitCollection).cgColor
    }

    private func applyGlassContainer() {
        #if compiler(>=6.2)
        if #available(iOS 26.0, *), !UIAccessibility.isReduceTransparencyEnabled {
            let container = UIGlassContainerEffect()
            container.spacing = 10
            glassButtonsContainer.effect = container
            return
        }
        #endif
        glassButtonsContainer.effect = nil
    }

    func configure(
        appCount: Int,
        canRefreshAll: Bool,
        onRefreshAll: @escaping () -> Void,
        onImportIPA: @escaping () -> Void
    ) {
        self.onRefreshAll = onRefreshAll
        self.onImportIPA = onImportIPA
        countBadgeLabel.text = "\(appCount)"
        countBadgeContainer.accessibilityLabel = "共 \(appCount) 个已安装应用"
        refreshButton.isEnabled = canRefreshAll
        refreshButton.alpha = canRefreshAll ? 1.0 : 0.45
    }
}

// MARK: - Circular Liquid Glass Header Icon Button

@MainActor
private final class CircularLiquidGlassIconButton: UIButton {
    private let symbolName: String
    private let blurBackdrop = UIVisualEffectView(effect: nil)
    private let rimView = GlassSpecularRimView(cornerRadius: 21)

    init(symbol: String, accessibilityLabel: String) {
        self.symbolName = symbol
        super.init(frame: .zero)
        self.accessibilityLabel = accessibilityLabel
        setup()
        refreshSurface()
    }

    required init?(coder: NSCoder) {
        fatalError("Programmatic UIKit only")
    }

    private func setup() {
        translatesAutoresizingMaskIntoConstraints = false

        blurBackdrop.isUserInteractionEnabled = false
        blurBackdrop.clipsToBounds = true
        blurBackdrop.layer.cornerCurve = .continuous
        blurBackdrop.translatesAutoresizingMaskIntoConstraints = false
        insertSubview(blurBackdrop, at: 0)

        rimView.translatesAutoresizingMaskIntoConstraints = false
        rimView.isUserInteractionEnabled = false
        blurBackdrop.contentView.addSubview(rimView)

        NSLayoutConstraint.activate([
            widthAnchor.constraint(equalToConstant: 42),
            heightAnchor.constraint(equalToConstant: 42),

            blurBackdrop.topAnchor.constraint(equalTo: topAnchor),
            blurBackdrop.leadingAnchor.constraint(equalTo: leadingAnchor),
            blurBackdrop.trailingAnchor.constraint(equalTo: trailingAnchor),
            blurBackdrop.bottomAnchor.constraint(equalTo: bottomAnchor),

            rimView.topAnchor.constraint(equalTo: blurBackdrop.contentView.topAnchor),
            rimView.leadingAnchor.constraint(equalTo: blurBackdrop.contentView.leadingAnchor),
            rimView.trailingAnchor.constraint(equalTo: blurBackdrop.contentView.trailingAnchor),
            rimView.bottomAnchor.constraint(equalTo: blurBackdrop.contentView.bottomAnchor),
        ])
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        blurBackdrop.layer.cornerRadius = bounds.height / 2
    }

    override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
        bounds.insetBy(dx: -2, dy: -2).contains(point)
    }

    override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        refreshSurface()
    }

    func refreshSurface() {
        let icon = UIImage(
            systemName: symbolName,
            withConfiguration: UIImage.SymbolConfiguration(pointSize: 17, weight: .semibold)
        )
        let reduceTransparency = UIAccessibility.isReduceTransparencyEnabled
        let isDark = (traitCollection.userInterfaceStyle == .dark)

        #if compiler(>=6.2)
        if #available(iOS 26.0, *), !reduceTransparency {
            blurBackdrop.isHidden = true
            blurBackdrop.effect = nil

            var cfg = UIButton.Configuration.glass()
            cfg.image = icon
            cfg.baseForegroundColor = ArcaTheme.accentHighlight
            cfg.baseBackgroundColor = ArcaTheme.nativeGlassCardTint
            cfg.cornerStyle = .capsule
            cfg.contentInsets = .zero
            configuration = cfg
            return
        }
        #endif

        blurBackdrop.isHidden = reduceTransparency
        blurBackdrop.effect = reduceTransparency
            ? nil
            : UIBlurEffect(style: isDark ? .systemUltraThinMaterialDark : .systemUltraThinMaterialLight)
        blurBackdrop.contentView.backgroundColor = ArcaTheme.glassCardTint

        var cfg = UIButton.Configuration.plain()
        cfg.image = icon
        cfg.baseForegroundColor = ArcaTheme.accentHighlight
        cfg.cornerStyle = .capsule
        cfg.contentInsets = .zero
        if reduceTransparency {
            cfg.background.backgroundColor = ArcaTheme.surfaceBackground
            cfg.background.strokeColor = ArcaTheme.accentGlassBorder
            cfg.background.strokeWidth = 1.0 / max(traitCollection.displayScale, 2.0)
        }
        configuration = cfg
    }
}

// MARK: - Glass Empty State Cell (Honest Live Mode)

@MainActor
private final class LibraryGlassEmptyStateCell: UICollectionViewCell {
    private let glassView = UIVisualEffectView(effect: nil)
    private let rimView = GlassSpecularRimView(cornerRadius: ArcaTheme.Radius.card)
    private let titleLabel = ArcaTheme.label(style: .headline, weight: .semibold, color: ArcaTheme.primaryText)
    private let subtitleLabel = ArcaTheme.label(style: .subheadline, color: ArcaTheme.secondaryText)

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundConfiguration = .clear()
        contentView.backgroundColor = .clear

        glassView.translatesAutoresizingMaskIntoConstraints = false
        glassView.clipsToBounds = true
        glassView.layer.cornerCurve = .continuous
        contentView.addSubview(glassView)

        rimView.translatesAutoresizingMaskIntoConstraints = false
        glassView.contentView.addSubview(rimView)

        let stack = UIStackView(arrangedSubviews: [titleLabel, subtitleLabel])
        stack.axis = .vertical
        stack.spacing = 6
        stack.isLayoutMarginsRelativeArrangement = true
        stack.directionalLayoutMargins = NSDirectionalEdgeInsets(top: 22, leading: 18, bottom: 22, trailing: 18)
        stack.translatesAutoresizingMaskIntoConstraints = false
        glassView.contentView.addSubview(stack)

        NSLayoutConstraint.activate([
            glassView.topAnchor.constraint(equalTo: contentView.topAnchor),
            glassView.leadingAnchor.constraint(equalTo: contentView.leadingAnchor),
            glassView.trailingAnchor.constraint(equalTo: contentView.trailingAnchor),
            glassView.bottomAnchor.constraint(equalTo: contentView.bottomAnchor),

            rimView.topAnchor.constraint(equalTo: glassView.contentView.topAnchor),
            rimView.leadingAnchor.constraint(equalTo: glassView.contentView.leadingAnchor),
            rimView.trailingAnchor.constraint(equalTo: glassView.contentView.trailingAnchor),
            rimView.bottomAnchor.constraint(equalTo: glassView.contentView.bottomAnchor),

            stack.topAnchor.constraint(equalTo: glassView.contentView.topAnchor),
            stack.leadingAnchor.constraint(equalTo: glassView.contentView.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: glassView.contentView.trailingAnchor),
            stack.bottomAnchor.constraint(equalTo: glassView.contentView.bottomAnchor),
        ])
        applySurface()
    }

    required init?(coder: NSCoder) {
        fatalError("Programmatic UIKit only")
    }

    override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        applySurface()
    }

    private func applySurface() {
        let isDark = (traitCollection.userInterfaceStyle == .dark)
        let reduceTransparency = UIAccessibility.isReduceTransparencyEnabled
        #if compiler(>=6.2)
        if #available(iOS 26.0, *), !reduceTransparency {
            let glass = UIGlassEffect(style: .regular)
            glass.tintColor = ArcaTheme.nativeGlassCardTint
            glassView.effect = glass
            glassView.backgroundColor = nil
            glassView.cornerConfiguration = .uniformCorners(radius: .fixed(Double(ArcaTheme.Radius.card)))
            return
        }
        #endif
        glassView.layer.cornerRadius = ArcaTheme.Radius.card
        if !reduceTransparency {
            glassView.effect = UIBlurEffect(style: isDark ? .systemUltraThinMaterialDark : .systemUltraThinMaterialLight)
            glassView.contentView.backgroundColor = ArcaTheme.glassCardTint
        } else {
            glassView.effect = nil
            glassView.backgroundColor = ArcaTheme.surfaceBackground
        }
    }

    func configure(title: String, subtitle: String) {
        titleLabel.text = title
        subtitleLabel.text = subtitle
    }
}
