import UIKit

/// Arca Primary Home Screen (资料库):
/// - Large title "Arca"
/// - Top-right native UIBarButtonItem groups:
///   • Shared Liquid Glass capsule: Renew All (`arrow.clockwise`) + Import IPA (`plus` menu), tinted systemBlue.
///   • Standalone circular Liquid Glass Account Avatar (`sharesBackground = false`) opening Settings Sheet.
/// - Compact single-line status strip below header: device state (left) + App IDs quota (right).
/// - Compact grouped "已安装 3/3" list with icon, name, expiry, slim progress bar, and compact blue "续签" button.
@MainActor
final class LibraryViewController: UIViewController {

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

    private var avatarBarItem: UIBarButtonItem!
    private var addBarItem: UIBarButtonItem!
    private var renewAllBarItem: UIBarButtonItem!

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

        configureNavigationBarItems()
        configureCollectionView()
        configureDataSource()
        refreshAll(animating: false)

        observerID = environment.addObserver { [weak self] in
            self?.refreshAll(animating: true)
        }
    }

    // MARK: - Top-Right Native Bar Button Groups

    private func configureNavigationBarItems() {
        let avatar = UIBarButtonItem(
            image: ArcaTheme.makeAccountAvatarImage(account: environment.store.account),
            style: .plain,
            target: self,
            action: #selector(avatarTapped)
        )
        avatar.accessibilityLabel = "账户与设置"
        avatar.accessibilityIdentifier = "arca.library.avatar"

        let importMenu = UIMenu(children: [
            UIAction(
                title: "从文件导入 IPA",
                image: UIImage(systemName: "doc.badge.plus")
            ) { [weak self] _ in
                ArcaTheme.lightImpactHaptic()
                self?.coordinator?.presentIPAImport()
            }
        ])
        let add = UIBarButtonItem(
            title: nil,
            image: UIImage(systemName: "plus"),
            primaryAction: nil,
            menu: importMenu
        )
        add.tintColor = ArcaTheme.accent
        add.accessibilityLabel = "导入 IPA"
        add.accessibilityIdentifier = "arca.library.import"

        let renewAll = UIBarButtonItem(
            image: UIImage(systemName: "arrow.clockwise"),
            style: .plain,
            target: self,
            action: #selector(renewAllTapped)
        )
        renewAll.tintColor = ArcaTheme.accent
        renewAll.accessibilityLabel = "全部续签"
        renewAll.accessibilityIdentifier = "arca.library.renewAll"

        self.avatarBarItem = avatar
        self.addBarItem = add
        self.renewAllBarItem = renewAll

        // Right-to-left order in UIKit: index 0 is rightmost.
        // Visual order left-to-right: [ ↻  + ] (shared glass pill)   ( Avatar ) (standalone glass circle).
        #if compiler(>=6.2)
        if #available(iOS 26.0, *) {
            avatar.sharesBackground = false
            navigationItem.rightBarButtonItems = [avatar, .fixedSpace(), add, renewAll]
        } else {
            navigationItem.rightBarButtonItems = [avatar, add, renewAll]
        }
        #else
        navigationItem.rightBarButtonItems = [avatar, add, renewAll]
        #endif
    }

    @objc private func avatarTapped() {
        ArcaTheme.selectionHaptic()
        coordinator?.presentSettings(from: self)
    }

    @objc private func renewAllTapped() {
        ArcaTheme.lightImpactHaptic()
        environment.store.renewAllApps()
    }

    private func updateNavigationItemsState() {
        avatarBarItem.image = ArcaTheme.makeAccountAvatarImage(account: environment.store.account)
        let hasApps = !environment.store.installedApps.isEmpty
        renewAllBarItem.isEnabled = hasApps && environment.store.canRenew
    }

    // MARK: - Collection View

    private func makeCollectionView() -> UICollectionView {
        let layout = UICollectionViewCompositionalLayout { [weak self] sectionIndex, _ in
            guard let section = Section(rawValue: sectionIndex) else { return nil }
            switch section {
            case .statusStrip:
                let itemSize = NSCollectionLayoutSize(widthDimension: .fractionalWidth(1.0), heightDimension: .estimated(34))
                let item = NSCollectionLayoutItem(layoutSize: itemSize)
                let group = NSCollectionLayoutGroup.vertical(layoutSize: itemSize, subitems: [item])
                let sec = NSCollectionLayoutSection(group: group)
                sec.contentInsets = NSDirectionalEdgeInsets(top: 2, leading: 20, bottom: 14, trailing: 20)
                return sec

            case .installedApps:
                let isEmpty = self?.environment.store.installedApps.isEmpty ?? true
                let estHeight: CGFloat = isEmpty ? 124 : 74
                let itemSize = NSCollectionLayoutSize(widthDimension: .fractionalWidth(1.0), heightDimension: .estimated(estHeight))
                let item = NSCollectionLayoutItem(layoutSize: itemSize)
                let group = NSCollectionLayoutGroup.vertical(layoutSize: itemSize, subitems: [item])
                let sec = NSCollectionLayoutSection(group: group)
                sec.contentInsets = NSDirectionalEdgeInsets(top: 6, leading: 16, bottom: 20, trailing: 16)
                sec.interGroupSpacing = 0

                let headerSize = NSCollectionLayoutSize(widthDimension: .fractionalWidth(1.0), heightDimension: .estimated(32))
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
            guard let self else { return }
            let apps = self.environment.store.installedApps
            guard let app = apps.first(where: { $0.id == appID }) else { return }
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
                    ? "点击右上角「+」导入 IPA，或点击右上角头像进入设置完成 Apple 账户与设备配对。"
                    : "当前列表为空。"
            )
        }

        let headerReg = UICollectionView.SupplementaryRegistration<InstalledSectionHeaderView>(
            elementKind: UICollectionView.elementKindSectionHeader
        ) { [weak self] header, _, _ in
            guard let self else { return }
            header.configure(countText: self.environment.store.activeSlots.inlineCountText)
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
        updateNavigationItemsState()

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

        if let header = collectionView.supplementaryView(
            forElementKind: UICollectionView.elementKindSectionHeader,
            at: IndexPath(item: 0, section: Section.installedApps.rawValue)
        ) as? InstalledSectionHeaderView {
            header.configure(countText: environment.store.activeSlots.inlineCountText)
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
            deviceButton.heightAnchor.constraint(greaterThanOrEqualToConstant: 34),
            appIDsButton.heightAnchor.constraint(greaterThanOrEqualToConstant: 34),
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
            dotView.backgroundColor = ArcaTheme.successStatus
        case .pairedNotConnected:
            dotView.backgroundColor = ArcaTheme.warningStatus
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

// MARK: - Installed Section Header ("已安装 3/3")

@MainActor
private final class InstalledSectionHeaderView: UICollectionReusableView {
    private let titleLabel = ArcaTheme.label("已安装", style: .title3, weight: .semibold, color: ArcaTheme.primaryText, lines: 1)
    private let countLabel = ArcaTheme.label("", style: .subheadline, weight: .medium, color: ArcaTheme.secondaryText, lines: 1)

    override init(frame: CGRect) {
        super.init(frame: frame)
        setup()
    }

    required init?(coder: NSCoder) {
        fatalError("Programmatic UIKit only")
    }

    private func setup() {
        countLabel.font = ArcaTheme.monospacedDigitFont(for: .subheadline, weight: .medium)

        let row = UIStackView(arrangedSubviews: [titleLabel, countLabel, UIView()])
        row.axis = .horizontal
        row.alignment = .firstBaseline
        row.spacing = 7
        row.translatesAutoresizingMaskIntoConstraints = false
        addSubview(row)

        NSLayoutConstraint.activate([
            row.topAnchor.constraint(equalTo: topAnchor, constant: 2),
            row.leadingAnchor.constraint(equalTo: leadingAnchor),
            row.trailingAnchor.constraint(equalTo: trailingAnchor),
            row.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -2),
        ])
    }

    func configure(countText: String?) {
        countLabel.text = countText
        countLabel.isHidden = (countText == nil)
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
