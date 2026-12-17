import UIKit

/// Arca Primary Home Screen (资料库):
/// - Large title "Arca" + top-right circular account avatar (opens Settings Sheet).
/// - Single compact status strip below header: Left device pairing/connection state, Right App IDs quota (tappable).
/// - Compact grouped "已安装 3/3" list + right "全部续签" button.
/// - Clean whitespace; zero redundant cards, zero search/sidebar clutter, zero 3-dot menus.
@MainActor
final class LibraryViewController: UIViewController, ArcaScrollEdgeProviding {

    private enum Section: Int, Hashable {
        case statusStrip
        case installedApps
    }

    private enum Item: Hashable {
        case statusRow
        case app(String)
        case emptyState
    }

    private let environment: ArcaEnvironment
    private weak var coordinator: ArcaCoordinator?
    private var observerID: UUID?

    private lazy var collectionView = makeCollectionView()
    private var dataSource: UICollectionViewDiffableDataSource<Section, Item>!

    private let avatarButton = UIButton(type: .system)

    var primaryScrollView: UIScrollView { collectionView }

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

        configureAvatarBarButton()
        configureCollectionView()
        configureDataSource()
        refreshAll(animating: false)

        observerID = environment.addObserver { [weak self] in
            self?.refreshAll(animating: true)
        }
    }

    private func configureAvatarBarButton() {
        avatarButton.frame = CGRect(x: 0, y: 0, width: 34, height: 34)
        avatarButton.layer.cornerCurve = .continuous
        avatarButton.layer.cornerRadius = 17
        avatarButton.clipsToBounds = true
        avatarButton.accessibilityLabel = "账户与设置"
        avatarButton.accessibilityIdentifier = "arca.library.avatar"
        avatarButton.addAction(UIAction { [weak self] _ in
            guard let self else { return }
            ArcaTheme.selectionHaptic()
            self.coordinator?.presentSettings(from: self)
        }, for: .touchUpInside)

        let item = UIBarButtonItem(customView: avatarButton)
        #if compiler(>=6.2)
        if #available(iOS 26.0, *) {
            item.hidesSharedBackground = true
        }
        #endif
        navigationItem.rightBarButtonItem = item
        updateAvatarAppearance()
    }

    private func updateAvatarAppearance() {
        let account = environment.store.account
        if let initial = account.avatarInitial {
            var cfg = UIButton.Configuration.filled()
            cfg.title = initial
            cfg.baseBackgroundColor = ArcaTheme.sageWash
            cfg.baseForegroundColor = ArcaTheme.sageInk
            cfg.cornerStyle = .capsule
            cfg.contentInsets = .zero
            cfg.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { incoming in
                var out = incoming
                out.font = UIFont.systemFont(ofSize: 15, weight: .semibold)
                return out
            }
            avatarButton.configuration = cfg
        } else {
            var cfg = UIButton.Configuration.plain()
            cfg.image = UIImage(
                systemName: "person.crop.circle",
                withConfiguration: UIImage.SymbolConfiguration(pointSize: 22, weight: .regular)
            )
            cfg.baseForegroundColor = ArcaTheme.secondaryText
            cfg.contentInsets = .zero
            avatarButton.configuration = cfg
        }
    }

    private func makeCollectionView() -> UICollectionView {
        let layout = UICollectionViewCompositionalLayout { [weak self] sectionIndex, _ in
            guard let section = Section(rawValue: sectionIndex) else { return nil }
            switch section {
            case .statusStrip:
                let itemSize = NSCollectionLayoutSize(widthDimension: .fractionalWidth(1.0), heightDimension: .estimated(36))
                let item = NSCollectionLayoutItem(layoutSize: itemSize)
                let group = NSCollectionLayoutGroup.vertical(layoutSize: itemSize, subitems: [item])
                let sec = NSCollectionLayoutSection(group: group)
                sec.contentInsets = NSDirectionalEdgeInsets(top: 2, leading: 20, bottom: 18, trailing: 20)
                return sec

            case .installedApps:
                let isEmpty = self?.environment.store.installedApps.isEmpty ?? true
                let estHeight: CGFloat = isEmpty ? 132 : 76
                let itemSize = NSCollectionLayoutSize(widthDimension: .fractionalWidth(1.0), heightDimension: .estimated(estHeight))
                let item = NSCollectionLayoutItem(layoutSize: itemSize)
                let group = NSCollectionLayoutGroup.vertical(layoutSize: itemSize, subitems: [item])
                let sec = NSCollectionLayoutSection(group: group)
                sec.contentInsets = NSDirectionalEdgeInsets(top: 6, leading: 16, bottom: 24, trailing: 16)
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
        let statusReg = UICollectionView.CellRegistration<LibraryStatusStripCell, Void> { [weak self] cell, _, _ in
            guard let self else { return }
            cell.configure(
                deviceState: self.environment.store.deviceState,
                appIDQuota: self.environment.store.appIDQuota,
                onTapDevice: { [weak self] in
                    ArcaTheme.selectionHaptic()
                    self?.coordinator?.showDevicePairing(from: self?.navigationController)
                },
                onTapAppIDs: { [weak self] in
                    ArcaTheme.selectionHaptic()
                    self?.coordinator?.showAppIDs(from: self?.navigationController)
                }
            )
        }

        let appReg = UICollectionView.CellRegistration<LibraryAppCell, String> { [weak self] cell, indexPath, appID in
            guard let self,
                  let apps = self.environment.store.installedApps as [InstalledAppItem]?,
                  let app = apps.first(where: { $0.id == appID }) else { return }
            let isFirst = (indexPath.item == 0)
            let isLast = (indexPath.item == apps.count - 1)
            cell.configure(
                with: app,
                canRenew: self.environment.store.canRenew,
                isFirst: isFirst,
                isLast: isLast,
                onRenew: { [weak self] in
                    self?.environment.store.renewApp(id: app.id)
                }
            )
        }

        let emptyReg = UICollectionView.CellRegistration<LibraryEmptyStateCell, Void> { [weak self] cell, _, _ in
            guard let self else { return }
            let isLive = (self.environment.store.mode == .live)
            cell.configure(
                title: "尚未安装应用",
                subtitle: isLive
                    ? "点击右下角「+」导入 IPA，或进入右上角设置完成 Apple 账户与设备配对。"
                    : "当前列表为空。"
            )
        }

        let headerReg = UICollectionView.SupplementaryRegistration<InstalledSectionHeaderView>(
            elementKind: UICollectionView.elementKindSectionHeader
        ) { [weak self] header, _, _ in
            guard let self else { return }
            let hasApps = !self.environment.store.installedApps.isEmpty
            header.configure(
                countText: self.environment.store.activeSlots.inlineCountText,
                canRenewAll: hasApps && self.environment.store.canRenew,
                onRenewAll: { [weak self] in
                    ArcaTheme.lightImpactHaptic()
                    self?.environment.store.renewAllApps()
                }
            )
        }

        dataSource = UICollectionViewDiffableDataSource<Section, Item>(collectionView: collectionView) {
            collectionView, indexPath, item in
            switch item {
            case .statusRow:
                return collectionView.dequeueConfiguredReusableCell(using: statusReg, for: indexPath, item: ())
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

    private func refreshAll(animating: Bool) {
        updateAvatarAppearance()

        let existing = dataSource.snapshot()
        var snap = NSDiffableDataSourceSnapshot<Section, Item>()
        snap.appendSections([.statusStrip, .installedApps])
        snap.appendItems([.statusRow], toSection: .statusStrip)

        let apps = environment.store.installedApps
        if apps.isEmpty {
            snap.appendItems([.emptyState], toSection: .installedApps)
        } else {
            let appItems = apps.map { Item.app($0.id) }
            snap.appendItems(appItems, toSection: .installedApps)
        }

        let existingSet = Set(existing.itemIdentifiers)
        let toReconfigure = snap.itemIdentifiers.filter { existingSet.contains($0) }
        if !toReconfigure.isEmpty {
            snap.reconfigureItems(toReconfigure)
        }

        dataSource.apply(snap, animatingDifferences: animating && !UIAccessibility.isReduceMotionEnabled)

        // Keep section header synchronized when slots or renewal availability changes
        if let header = collectionView.supplementaryView(
            forElementKind: UICollectionView.elementKindSectionHeader,
            at: IndexPath(item: 0, section: Section.installedApps.rawValue)
        ) as? InstalledSectionHeaderView {
            header.configure(
                countText: environment.store.activeSlots.inlineCountText,
                canRenewAll: !apps.isEmpty && environment.store.canRenew,
                onRenewAll: { [weak self] in
                    ArcaTheme.lightImpactHaptic()
                    self?.environment.store.renewAllApps()
                }
            )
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

// MARK: - Compact Status Strip Cell

@MainActor
private final class LibraryStatusStripCell: UICollectionViewCell {
    private let deviceButton = UIButton(type: .system)
    private let appIDsButton = UIButton(type: .system)
    private let dotView = UIView()

    private var onTapDevice: (() -> Void)?
    private var onTapAppIDs: (() -> Void)?

    override init(frame: CGRect) {
        super.init(frame: frame)
        setup()
    }

    required init?(coder: NSCoder) {
        fatalError("Programmatic UIKit only")
    }

    private func setup() {
        backgroundConfiguration = .clear()

        dotView.layer.cornerRadius = 3.5
        dotView.translatesAutoresizingMaskIntoConstraints = false

        deviceButton.addAction(UIAction { [weak self] _ in self?.onTapDevice?() }, for: .touchUpInside)
        deviceButton.contentHorizontalAlignment = .leading
        deviceButton.titleLabel?.lineBreakMode = .byTruncatingTail
        deviceButton.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        appIDsButton.addAction(UIAction { [weak self] _ in self?.onTapAppIDs?() }, for: .touchUpInside)
        appIDsButton.contentHorizontalAlignment = .trailing
        appIDsButton.setContentHuggingPriority(.required, for: .horizontal)
        appIDsButton.setContentCompressionResistancePriority(.required, for: .horizontal)

        let leftStack = UIStackView(arrangedSubviews: [dotView, deviceButton])
        leftStack.axis = .horizontal
        leftStack.alignment = .center
        leftStack.spacing = 6

        let row = UIStackView(arrangedSubviews: [leftStack, UIView(), appIDsButton])
        row.axis = .horizontal
        row.alignment = .center
        row.spacing = 8
        row.translatesAutoresizingMaskIntoConstraints = false
        contentView.addSubview(row)

        NSLayoutConstraint.activate([
            dotView.widthAnchor.constraint(equalToConstant: 7),
            dotView.heightAnchor.constraint(equalToConstant: 7),
            deviceButton.heightAnchor.constraint(greaterThanOrEqualToConstant: 36),
            appIDsButton.heightAnchor.constraint(greaterThanOrEqualToConstant: 36),
            row.topAnchor.constraint(equalTo: contentView.topAnchor),
            row.leadingAnchor.constraint(equalTo: contentView.leadingAnchor),
            row.trailingAnchor.constraint(equalTo: contentView.trailingAnchor),
            row.bottomAnchor.constraint(equalTo: contentView.bottomAnchor),
        ])
    }

    func configure(
        deviceState: DeviceConnectionState,
        appIDQuota: AppIDQuotaSnapshot,
        onTapDevice: @escaping () -> Void,
        onTapAppIDs: @escaping () -> Void
    ) {
        self.onTapDevice = onTapDevice
        self.onTapAppIDs = onTapAppIDs

        switch deviceState {
        case .connected:
            dotView.backgroundColor = ArcaTheme.sageAccent
        case .pairedNotConnected:
            dotView.backgroundColor = ArcaTheme.expiryWarning
        case .unpaired, .unknown:
            dotView.backgroundColor = ArcaTheme.tertiaryText
        }

        var dCfg = UIButton.Configuration.plain()
        dCfg.title = deviceState.compactStatusText
        dCfg.baseForegroundColor = ArcaTheme.secondaryText
        dCfg.contentInsets = .zero
        dCfg.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { incoming in
            var out = incoming
            out.font = ArcaTheme.font(for: .footnote, weight: .medium)
            return out
        }
        deviceButton.configuration = dCfg

        var qCfg = UIButton.Configuration.plain()
        qCfg.title = appIDQuota.compactDisplayText
        qCfg.image = UIImage(
            systemName: "chevron.right",
            withConfiguration: UIImage.SymbolConfiguration(pointSize: 10, weight: .semibold)
        )
        qCfg.imagePlacement = .trailing
        qCfg.imagePadding = 4
        qCfg.baseForegroundColor = ArcaTheme.secondaryText
        qCfg.contentInsets = .zero
        qCfg.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { incoming in
            var out = incoming
            out.font = ArcaTheme.monospacedDigitFont(for: .footnote, weight: .medium)
            return out
        }
        appIDsButton.configuration = qCfg
    }
}

// MARK: - Installed Section Header ("已安装 3/3" + "全部续签")

@MainActor
private final class InstalledSectionHeaderView: UICollectionReusableView {
    private let titleLabel = ArcaTheme.label("已安装", style: .title3, weight: .semibold, color: ArcaTheme.primaryText, lines: 1)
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
        renewAllButton.addAction(UIAction { [weak self] _ in self?.onRenewAll?() }, for: .touchUpInside)
        renewAllButton.setContentHuggingPriority(.required, for: .horizontal)

        let left = UIStackView(arrangedSubviews: [titleLabel, countLabel])
        left.axis = .horizontal
        left.alignment = .firstBaseline
        left.spacing = 7

        let row = UIStackView(arrangedSubviews: [left, UIView(), renewAllButton])
        row.axis = .horizontal
        row.alignment = .center
        row.translatesAutoresizingMaskIntoConstraints = false
        addSubview(row)

        NSLayoutConstraint.activate([
            renewAllButton.heightAnchor.constraint(greaterThanOrEqualToConstant: 36),
            row.topAnchor.constraint(equalTo: topAnchor),
            row.leadingAnchor.constraint(equalTo: leadingAnchor),
            row.trailingAnchor.constraint(equalTo: trailingAnchor),
            row.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
    }

    func configure(countText: String?, canRenewAll: Bool, onRenewAll: @escaping () -> Void) {
        self.onRenewAll = onRenewAll
        countLabel.text = countText
        countLabel.isHidden = (countText == nil)

        var cfg = UIButton.Configuration.plain()
        cfg.title = "全部续签"
        cfg.baseForegroundColor = canRenewAll ? ArcaTheme.sageInk : ArcaTheme.tertiaryText
        cfg.contentInsets = .zero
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
        stack.directionalLayoutMargins = NSDirectionalEdgeInsets(top: 20, leading: 18, bottom: 20, trailing: 18)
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
