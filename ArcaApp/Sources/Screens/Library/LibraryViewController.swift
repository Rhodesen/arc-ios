import UIKit

/// Arca Primary Home Screen (资料库) — Stage 1 Visual Overhaul:
/// - Top-left: "Arca" brand large title + low-contrast "Application Library" subtitle.
/// - Top-right: Refined native circular '+' add button (NO avatar on home; account unified in Settings tab).
/// - Installed Apps section header: Left "已安装应用" + count, Right lightweight systemBlue "全部续签".
/// - Compact app cards with original app icon, title/developer subtitle, and interactive validity pill (zero horizontal progress bar).
/// - In-app floating task status capsule lives strictly in `ArcaTaskCapsuleOverlay` beneath the Dynamic Island (zero list clutter).
@MainActor
final class LibraryViewController: UIViewController {

    private enum Section: Int, Hashable {
        case legacySubtitle
        case installedApps
    }

    private enum Item: Hashable {
        case legacySubtitleRow
        case app(String)
        case emptyState
    }

    private let environment: ArcaEnvironment
    private weak var coordinator: ArcaCoordinator?
    private var observerID: UUID?

    private lazy var collectionView = makeCollectionView()
    private var dataSource: UICollectionViewDiffableDataSource<Section, Item>!

    private var usesNativeLargeSubtitle: Bool {
        #if compiler(>=6.2)
        if #available(iOS 26.0, *) { return true }
        #endif
        return false
    }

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
        navigationItem.title = "Arca"
        navigationItem.largeTitleDisplayMode = .always

        #if compiler(>=6.2)
        if #available(iOS 26.0, *) {
            navigationItem.largeSubtitle = "Application Library"
        }
        #endif

        configureAddBarButton()
        configureCollectionView()
        configureDataSource()
        refreshAll(animating: false)

        observerID = environment.addObserver { [weak self] in
            self?.refreshAll(animating: true)
        }
    }

    // MARK: - Top-Right Refined Circular Add Entry

    private func configureAddBarButton() {
        let importMenu = UIMenu(children: [
            UIAction(
                title: "从文件导入 IPA",
                image: UIImage(systemName: "doc.badge.plus")
            ) { [weak self] _ in
                ArcaTheme.lightImpactHaptic()
                self?.coordinator?.presentIPAImport()
            }
        ])

        let symbolCfg = UIImage.SymbolConfiguration(pointSize: 16, weight: .semibold)
        let plusImage = UIImage(systemName: "plus", withConfiguration: symbolCfg)

        #if compiler(>=6.2)
        if #available(iOS 26.0, *) {
            let addItem = UIBarButtonItem(title: nil, image: plusImage, primaryAction: nil, menu: importMenu)
            addItem.tintColor = ArcaTheme.accent
            addItem.accessibilityLabel = "添加应用"
            addItem.accessibilityIdentifier = "arca.library.add"
            navigationItem.rightBarButtonItem = addItem
            return
        }
        #endif

        var cfg = UIButton.Configuration.tinted()
        cfg.image = plusImage
        cfg.baseBackgroundColor = ArcaTheme.accent
        cfg.baseForegroundColor = ArcaTheme.accent
        cfg.cornerStyle = .capsule
        cfg.contentInsets = NSDirectionalEdgeInsets(top: 7, leading: 7, bottom: 7, trailing: 7)

        let button = UIButton(configuration: cfg)
        button.showsMenuAsPrimaryAction = true
        button.menu = importMenu
        button.accessibilityLabel = "添加应用"
        button.accessibilityIdentifier = "arca.library.add"
        button.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            button.widthAnchor.constraint(equalToConstant: 32),
            button.heightAnchor.constraint(equalToConstant: 32),
        ])
        navigationItem.rightBarButtonItem = UIBarButtonItem(customView: button)
    }

    // MARK: - Collection View Layout

    private func makeCollectionView() -> UICollectionView {
        let layout = UICollectionViewCompositionalLayout { [weak self] sectionIndex, _ in
            guard let self,
                  let section = self.dataSource?.snapshot().sectionIdentifiers[safe: sectionIndex] else {
                return nil
            }
            switch section {
            case .legacySubtitle:
                let itemSize = NSCollectionLayoutSize(widthDimension: .fractionalWidth(1.0), heightDimension: .estimated(22))
                let item = NSCollectionLayoutItem(layoutSize: itemSize)
                let group = NSCollectionLayoutGroup.vertical(layoutSize: itemSize, subitems: [item])
                let sec = NSCollectionLayoutSection(group: group)
                sec.contentInsets = NSDirectionalEdgeInsets(top: 0, leading: 20, bottom: 10, trailing: 20)
                return sec

            case .installedApps:
                let isEmpty = self.environment.store.installedApps.isEmpty
                let estHeight: CGFloat = isEmpty ? 116 : 68
                let itemSize = NSCollectionLayoutSize(widthDimension: .fractionalWidth(1.0), heightDimension: .estimated(estHeight))
                let item = NSCollectionLayoutItem(layoutSize: itemSize)
                let group = NSCollectionLayoutGroup.vertical(layoutSize: itemSize, subitems: [item])
                let sec = NSCollectionLayoutSection(group: group)
                sec.contentInsets = NSDirectionalEdgeInsets(top: 6, leading: 16, bottom: 20, trailing: 16)
                sec.interGroupSpacing = 0

                let headerSize = NSCollectionLayoutSize(widthDimension: .fractionalWidth(1.0), heightDimension: .estimated(36))
                let header = NSCollectionLayoutBoundarySupplementaryItem(
                    layoutSize: headerSize,
                    elementKind: UICollectionView.elementKindSectionHeader,
                    alignment: .top
                )
                header.contentInsets = NSDirectionalEdgeInsets(top: 0, leading: 4, bottom: 4, trailing: 4)
                sec.boundarySupplementaryItems = [header]
                return sec
            }
        }

        let cv = UICollectionView(frame: .zero, collectionViewLayout: layout)
        cv.backgroundColor = ArcaTheme.canvasBackground
        cv.alwaysBounceVertical = true
        cv.translatesAutoresizingMaskIntoConstraints = false
        cv.delegate = self
        return cv
    }

    private func configureCollectionView() {
        view.addSubview(collectionView)
        NSLayoutConstraint.activate([
            collectionView.topAnchor.constraint(equalTo: view.topAnchor),
            collectionView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            collectionView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            collectionView.bottomAnchor.constraint(equalTo: view.bottomAnchor),
        ])
    }

    private func configureDataSource() {
        let subtitleReg = UICollectionView.CellRegistration<LegacySubtitleCell, Void> { cell, _, _ in
            cell.configure(text: "Application Library")
        }

        let appReg = UICollectionView.CellRegistration<LibraryAppCell, String> { [weak self] cell, indexPath, appID in
            guard let self else { return }
            let apps = self.environment.store.installedApps
            guard let app = apps.first(where: { $0.id == appID }) else { return }
            cell.configure(
                with: app,
                canRenew: self.environment.store.canRenew,
                isFirst: indexPath.item == 0,
                isLast: indexPath.item == apps.count - 1,
                onRenew: { [weak self] in
                    self?.environment.store.renewApp(id: app.id)
                }
            )
        }

        let emptyReg = UICollectionView.CellRegistration<LibraryEmptyStateCell, Void> { [weak self] cell, _, _ in
            guard let self else { return }
            let isLive = (self.environment.store.mode == .live)
            cell.configure(
                title: "暂无已安装应用",
                subtitle: isLive
                    ? "点击右上角「+」导入 IPA，或前往「设置」管理 Apple 账户与设备配对。"
                    : "当前列表为空。"
            )
        }

        let headerReg = UICollectionView.SupplementaryRegistration<InstalledAppsHeaderView>(
            elementKind: UICollectionView.elementKindSectionHeader
        ) { [weak self] header, _, _ in
            guard let self else { return }
            self.applyHeaderConfiguration(header)
        }

        dataSource = UICollectionViewDiffableDataSource<Section, Item>(collectionView: collectionView) {
            collectionView, indexPath, item in
            switch item {
            case .legacySubtitleRow:
                return collectionView.dequeueConfiguredReusableCell(using: subtitleReg, for: indexPath, item: ())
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

    private func applyHeaderConfiguration(_ header: InstalledAppsHeaderView) {
        let apps = environment.store.installedApps
        let countText = environment.store.activeSlots.inlineCountText ?? "\(apps.count)"
        let canRenewAll = !apps.isEmpty && environment.store.canRenew
        header.configure(
            countText: countText,
            canRenewAll: canRenewAll,
            onRenewAll: { [weak self] in
                ArcaTheme.lightImpactHaptic()
                self?.environment.store.renewAllApps()
            }
        )
    }

    private func refreshAll(animating: Bool) {
        let existing = dataSource.snapshot()
        var snap = NSDiffableDataSourceSnapshot<Section, Item>()

        if !usesNativeLargeSubtitle {
            snap.appendSections([.legacySubtitle])
            snap.appendItems([.legacySubtitleRow], toSection: .legacySubtitle)
        }

        snap.appendSections([.installedApps])
        let apps = environment.store.installedApps
        if apps.isEmpty {
            snap.appendItems([.emptyState], toSection: .installedApps)
        } else {
            snap.appendItems(apps.map { Item.app($0.id) }, toSection: .installedApps)
        }

        let existingSet = Set(existing.itemIdentifiers)
        let toReconfigure = snap.itemIdentifiers.filter { existingSet.contains($0) }
        if !toReconfigure.isEmpty {
            snap.reconfigureItems(toReconfigure)
        }

        dataSource.apply(snap, animatingDifferences: animating && !UIAccessibility.isReduceMotionEnabled)

        if let installedSectionIdx = snap.indexOfSection(.installedApps),
           let header = collectionView.supplementaryView(
               forElementKind: UICollectionView.elementKindSectionHeader,
               at: IndexPath(item: 0, section: installedSectionIdx)
           ) as? InstalledAppsHeaderView {
            applyHeaderConfiguration(header)
        }
    }
}

extension LibraryViewController: UICollectionViewDelegate {
    func collectionView(_ collectionView: UICollectionView, shouldHighlightItemAt indexPath: IndexPath) -> Bool {
        guard let item = dataSource.itemIdentifier(for: indexPath) else { return false }
        if case .app = item { return true }
        return false
    }

    func collectionView(_ collectionView: UICollectionView, didSelectItemAt indexPath: IndexPath) {
        collectionView.deselectItem(at: indexPath, animated: !UIAccessibility.isReduceMotionEnabled)
        guard let item = dataSource.itemIdentifier(for: indexPath),
              case .app(let appID) = item else { return }
        coordinator?.showAppDetail(appID: appID, from: navigationController)
    }
}

// MARK: - iOS 16–25 Subtitle Fallback Cell

@MainActor
private final class LegacySubtitleCell: UICollectionViewCell {
    private let label = ArcaTheme.label(style: .subheadline, weight: .regular, color: ArcaTheme.tertiaryText, lines: 1)

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundConfiguration = .clear()
        label.translatesAutoresizingMaskIntoConstraints = false
        contentView.addSubview(label)
        NSLayoutConstraint.activate([
            label.topAnchor.constraint(equalTo: contentView.topAnchor),
            label.leadingAnchor.constraint(equalTo: contentView.leadingAnchor),
            label.trailingAnchor.constraint(equalTo: contentView.trailingAnchor),
            label.bottomAnchor.constraint(equalTo: contentView.bottomAnchor),
        ])
    }

    required init?(coder: NSCoder) {
        fatalError("Programmatic UIKit only")
    }

    func configure(text: String) {
        label.text = text
    }
}

// MARK: - Installed Apps Section Header ("已安装应用 3/3" + lightweight "全部续签")

@MainActor
private final class InstalledAppsHeaderView: UICollectionReusableView {
    private let titleLabel = ArcaTheme.label("已安装应用", style: .headline, weight: .semibold, color: ArcaTheme.primaryText, lines: 1)
    private let countLabel = ArcaTheme.label("", style: .subheadline, weight: .medium, color: ArcaTheme.secondaryText, lines: 1)
    private let renewAllButton = UIButton(type: .system)
    private var onRenewAll: (() -> Void)?

    override init(frame: CGRect) {
        super.init(frame: frame)
        setup()
    }

    required init?(coder: NSCoder) {
        fatalError("Programmatic UIKit only")
    }

    private func setup() {
        countLabel.font = ArcaTheme.monospacedDigitFont(for: .subheadline, weight: .medium)

        renewAllButton.addAction(UIAction { [weak self] _ in
            self?.onRenewAll?()
        }, for: .touchUpInside)
        renewAllButton.setContentHuggingPriority(.required, for: .horizontal)
        renewAllButton.setContentCompressionResistancePriority(.required, for: .horizontal)
        renewAllButton.accessibilityIdentifier = "arca.library.renewAll"

        let left = UIStackView(arrangedSubviews: [titleLabel, countLabel])
        left.axis = .horizontal
        left.alignment = .firstBaseline
        left.spacing = 6

        let row = UIStackView(arrangedSubviews: [left, UIView(), renewAllButton])
        row.axis = .horizontal
        row.alignment = .center
        row.translatesAutoresizingMaskIntoConstraints = false
        addSubview(row)

        NSLayoutConstraint.activate([
            renewAllButton.heightAnchor.constraint(greaterThanOrEqualToConstant: 44),
            row.topAnchor.constraint(equalTo: topAnchor),
            row.leadingAnchor.constraint(equalTo: leadingAnchor),
            row.trailingAnchor.constraint(equalTo: trailingAnchor),
            row.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
    }

    func configure(countText: String, canRenewAll: Bool, onRenewAll: @escaping () -> Void) {
        self.onRenewAll = onRenewAll
        countLabel.text = countText

        var cfg = UIButton.Configuration.plain()
        cfg.title = "全部续签"
        cfg.baseForegroundColor = canRenewAll ? ArcaTheme.accent : ArcaTheme.tertiaryText
        cfg.contentInsets = NSDirectionalEdgeInsets(top: 6, leading: 6, bottom: 6, trailing: 2)
        cfg.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { incoming in
            var out = incoming
            out.font = ArcaTheme.font(for: .subheadline, weight: .medium)
            return out
        }
        renewAllButton.configuration = cfg
        renewAllButton.isEnabled = canRenewAll
    }
}

// MARK: - Honest Empty State Cell (Live Mode)

@MainActor
private final class LibraryEmptyStateCell: UICollectionViewCell {
    private let titleLabel = ArcaTheme.label(style: .headline, color: ArcaTheme.primaryText)
    private let subtitleLabel = ArcaTheme.label(style: .subheadline, color: ArcaTheme.secondaryText)

    override init(frame: CGRect) {
        super.init(frame: frame)
        var bg = UIBackgroundConfiguration.clear()
        bg.backgroundColor = ArcaTheme.surfaceBackground
        bg.cornerRadius = ArcaTheme.Radius.card
        backgroundConfiguration = bg

        let stack = UIStackView(arrangedSubviews: [titleLabel, subtitleLabel])
        stack.axis = .vertical
        stack.spacing = 6
        stack.isLayoutMarginsRelativeArrangement = true
        stack.directionalLayoutMargins = NSDirectionalEdgeInsets(top: 18, leading: 16, bottom: 18, trailing: 16)
        stack.translatesAutoresizingMaskIntoConstraints = false
        contentView.addSubview(stack)

        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: contentView.topAnchor),
            stack.leadingAnchor.constraint(equalTo: contentView.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: contentView.trailingAnchor),
            stack.bottomAnchor.constraint(equalTo: contentView.bottomAnchor),
        ])
    }

    required init?(coder: NSCoder) {
        fatalError("Programmatic UIKit only")
    }

    func configure(title: String, subtitle: String) {
        titleLabel.text = title
        subtitleLabel.text = subtitle
    }
}

private extension Array {
    subscript(safe index: Int) -> Element? {
        indices.contains(index) ? self[index] : nil
    }
}
