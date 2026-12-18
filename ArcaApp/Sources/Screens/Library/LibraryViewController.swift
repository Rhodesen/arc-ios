import UIKit

/// Arca Resource Library (`资源库`) — Unified Graphite & Glacier Blue Design System.
/// - Native UIKit large title (`资源库`) with native Safe Area handling and zero excessive top whitespace.
/// - Top-right native Liquid Glass bar buttons: Refresh (Refresh All) + Add (Import IPA), tinted Glacier Blue (#8BBCEB).
/// - Naturally fades out Refresh & Add whenever the top Status Capsule is visible, and restores them on dismissal,
///   with zero vertical jump of the title or app list.
/// - Independent Graphite Glass app cards with 12pt spacing; tap card body -> no-op; long-press -> native context menu.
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

    private lazy var collectionView = makeCollectionView()
    private var dataSource: UICollectionViewDiffableDataSource<Section, Item>!

    private var refreshBarItem: UIBarButtonItem!
    private var addBarItem: UIBarButtonItem!
    private var areActionButtonsHiddenForCapsule = false
    private var lastRenderedApps: [InstalledAppItem] = []
    private var lastRenderedCanRenew: Bool = false
    private var lastRenderedSignedIn: Bool = false
    private var hasAppliedInitialSnapshot = false
    private var pendingPullRefresh = false
    private var shouldEndRefreshAfterDrag = false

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
        navigationItem.largeTitleDisplayMode = .always

        configureBarButtons()
        configureCollectionView()
        configureDataSource()
        refreshAll(animating: false)

        observerID = environment.addObserver { [weak self] in
            self?.refreshAll(animating: true)
        }
    }

    // MARK: - Native Glass Top Bar Buttons (Refresh All + Add)

    private func configureBarButtons() {
        let symbolCfg = UIImage.SymbolConfiguration(pointSize: 16, weight: .semibold)

        let refresh = UIBarButtonItem(
            image: UIImage(systemName: "arrow.clockwise", withConfiguration: symbolCfg),
            style: .plain,
            target: self,
            action: #selector(refreshAllTapped)
        )
        refresh.tintColor = ArcaTheme.accent
        refresh.accessibilityLabel = "刷新全部应用"
        refresh.accessibilityIdentifier = "arca.library.refreshAll"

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
            image: UIImage(systemName: "plus", withConfiguration: symbolCfg),
            primaryAction: nil,
            menu: importMenu
        )
        add.tintColor = ArcaTheme.accent
        add.accessibilityLabel = "添加应用"
        add.accessibilityIdentifier = "arca.library.add"

        self.refreshBarItem = refresh
        self.addBarItem = add

        // Visual order left-to-right: [ ↻  + ] in unified native Liquid Glass container
        navigationItem.rightBarButtonItems = [add, refresh]
    }

    @objc private func refreshAllTapped() {
        ArcaTheme.mediumImpactHaptic()
        environment.store.refreshAllApps()
    }

    private func syncBarButtonsWithCapsule(animated: Bool) {
        let apps = environment.store.installedApps
        refreshBarItem.isEnabled = (environment.realEngine != nil) || (!apps.isEmpty && environment.store.canRenew)

        let capsuleVisible = (environment.store.statusCapsule != nil)
        guard capsuleVisible != areActionButtonsHiddenForCapsule else { return }
        areActionButtonsHiddenForCapsule = capsuleVisible

        let shouldAnimate = animated && !UIAccessibility.isReduceMotionEnabled
        navigationItem.setRightBarButtonItems(
            capsuleVisible ? [] : [addBarItem, refreshBarItem],
            animated: shouldAnimate
        )
    }

    // MARK: - Collection View

    private func configureCollectionView() {
        view.addSubview(collectionView)
        NSLayoutConstraint.activate([
            collectionView.topAnchor.constraint(equalTo: view.topAnchor),
            collectionView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            collectionView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            collectionView.bottomAnchor.constraint(equalTo: view.bottomAnchor),
        ])
    }

    private func makeCollectionView() -> UICollectionView {
        let layout = UICollectionViewCompositionalLayout { [weak self] _, _ in
            let isEmpty = self?.environment.store.installedApps.isEmpty ?? true
            let estHeight: CGFloat = isEmpty ? 112 : 78
            let itemSize = NSCollectionLayoutSize(widthDimension: .fractionalWidth(1.0), heightDimension: .estimated(estHeight))
            let item = NSCollectionLayoutItem(layoutSize: itemSize)
            let group = NSCollectionLayoutGroup.vertical(layoutSize: itemSize, subitems: [item])

            let section = NSCollectionLayoutSection(group: group)
            section.interGroupSpacing = 12
            section.contentInsets = NSDirectionalEdgeInsets(top: 6, leading: 16, bottom: 20, trailing: 16)

            let headerSize = NSCollectionLayoutSize(widthDimension: .fractionalWidth(1.0), heightDimension: .estimated(28))
            let header = NSCollectionLayoutBoundarySupplementaryItem(
                layoutSize: headerSize,
                elementKind: UICollectionView.elementKindSectionHeader,
                alignment: .top
            )
            header.contentInsets = NSDirectionalEdgeInsets(top: 0, leading: 4, bottom: 4, trailing: 4)
            section.boundarySupplementaryItems = [header]
            return section
        }

        let cv = UICollectionView(frame: .zero, collectionViewLayout: layout)
        cv.backgroundColor = ArcaTheme.canvasBackground
        cv.alwaysBounceVertical = true
        cv.translatesAutoresizingMaskIntoConstraints = false
        cv.delegate = self
        if environment.realEngine != nil {
            let refresh = UIRefreshControl()
            refresh.tintColor = ArcaTheme.accent
            refresh.addTarget(self, action: #selector(pullToRefreshTriggered), for: .primaryActionTriggered)
            cv.refreshControl = refresh
        }
        return cv
    }

    @objc private func pullToRefreshTriggered() {
        // Wait for user to release finger at full pull threshold (prevents hair-trigger refresh & UIRefreshControl wedging).
        if collectionView.isDragging {
            pendingPullRefresh = true
            return
        }
        executePullRefreshIfReady()
    }

    private func executePullRefreshIfReady() {
        pendingPullRefresh = false
        guard let engine = environment.realEngine else {
            endRefreshControlSafely()
            return
        }
        ArcaTheme.lightImpactHaptic()
        engine.refreshInstalledApps(silent: false)
        if !engine.isListingApps {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in
                self?.endRefreshControlSafely()
            }
        }
    }

    private func endRefreshControlSafely() {
        guard let rc = collectionView.refreshControl, rc.isRefreshing else {
            shouldEndRefreshAfterDrag = false
            return
        }
        // Never call endRefreshing() while user's finger is still dragging — that wedges UIRefreshControl on iOS!
        if collectionView.isDragging {
            shouldEndRefreshAfterDrag = true
            return
        }
        shouldEndRefreshAfterDrag = false
        rc.endRefreshing()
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

        let emptyReg = UICollectionView.CellRegistration<LibraryEmptyStateCell, Void> { [weak self] cell, _, _ in
            guard let self else { return }
            let isLive = (self.environment.store.mode == .live)
            let isRealEngine = (self.environment.realEngine != nil)
            let isSignedIn = self.environment.store.account.isSignedIn
            cell.configure(
                title: isSignedIn ? "当前账户暂无已装应用" : "暂无已安装的应用",
                subtitle: isRealEngine
                    ? (isSignedIn
                        ? "仅展示当前 Apple 账户签名的应用；下拉刷新同步，或点击右上角「+」导入 IPA 安装。"
                        : "请先前往「设置」登录 Apple 账户，仅展示当前账户下的自签应用。")
                    : (isLive
                        ? "点击右上角「+」导入 IPA，或前往「设置」管理账户与设备配对。"
                        : "当前列表为空。")
            )
        }

        let headerReg = UICollectionView.SupplementaryRegistration<LibrarySectionCountHeaderView>(
            elementKind: UICollectionView.elementKindSectionHeader
        ) { [weak self] header, _, _ in
            guard let self else { return }
            header.configure(count: self.environment.store.installedApps.count)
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

    private func refreshAll(animating: Bool) {
        syncBarButtonsWithCapsule(animated: animating)
        if !pendingPullRefresh,
           environment.realEngine?.isListingApps != true {
            endRefreshControlSafely()
        }

        let apps = environment.store.installedApps
        let canRenew = environment.store.canRenew
        let isSignedIn = environment.store.account.isSignedIn
        if hasAppliedInitialSnapshot,
           apps == lastRenderedApps,
           canRenew == lastRenderedCanRenew,
           isSignedIn == lastRenderedSignedIn {
            return
        }
        hasAppliedInitialSnapshot = true
        lastRenderedApps = apps
        lastRenderedCanRenew = canRenew
        lastRenderedSignedIn = isSignedIn

        let existing = dataSource.snapshot()
        var snap = NSDiffableDataSourceSnapshot<Section, Item>()
        snap.appendSections([.apps])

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
        ) as? LibrarySectionCountHeaderView {
            header.configure(count: apps.count)
        }
    }
}

// MARK: - Strict Interaction Rules (No tap navigation; Long-press context menu only)

extension LibraryViewController: UICollectionViewDelegate {
    func scrollViewDidEndDragging(_ scrollView: UIScrollView, willDecelerate decelerate: Bool) {
        if pendingPullRefresh {
            let pullDistance = -(scrollView.contentOffset.y + scrollView.adjustedContentInset.top)
            if pullDistance >= 68 {
                executePullRefreshIfReady()
            } else {
                // User slid back up without committing to an intentional pull -> cancel cleanly
                pendingPullRefresh = false
                collectionView.refreshControl?.endRefreshing()
            }
            return
        }
        if shouldEndRefreshAfterDrag {
            endRefreshControlSafely()
        }
    }

    func scrollViewDidEndDecelerating(_ scrollView: UIScrollView) {
        if shouldEndRefreshAfterDrag {
            endRefreshControlSafely()
        }
    }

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

            var actions: [UIMenuElement] = [renewAction, detailAction, copyIDAction]
            if let engine = self?.environment.realEngine {
                let uninstallAction = UIAction(
                    title: "卸载应用",
                    image: UIImage(systemName: "trash"),
                    attributes: .destructive
                ) { [weak self] _ in
                    guard let self else { return }
                    let alert = UIAlertController(
                        title: "卸载「\(app.name)」？",
                        message: "将从本机移除该应用并清理本地续签存档（应用沙盒数据也将一并删除）。",
                        preferredStyle: .alert
                    )
                    alert.addAction(UIAlertAction(title: "取消", style: .cancel))
                    alert.addAction(UIAlertAction(title: "卸载", style: .destructive) { _ in
                        engine.uninstallInstalledApp(bundleID: app.id)
                    })
                    self.present(alert, animated: !UIAccessibility.isReduceMotionEnabled)
                }
                actions.append(uninstallAction)
            }

            return UIMenu(title: app.name, children: actions)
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

// MARK: - Compact Restrained Section Header ("已安装的应用 [3]")

@MainActor
private final class LibrarySectionCountHeaderView: UICollectionReusableView {
    private let subtitleLabel = ArcaTheme.label("已安装的应用", style: .footnote, weight: .medium, color: ArcaTheme.secondaryText, lines: 1)
    private let badgeView = UIView()
    private let badgeLabel = ArcaTheme.label("0", style: .caption1, weight: .semibold, color: ArcaTheme.secondaryText, lines: 1)

    override init(frame: CGRect) {
        super.init(frame: frame)
        badgeLabel.font = ArcaTheme.monospacedDigitFont(for: .caption1, weight: .semibold)
        badgeLabel.textAlignment = .center
        badgeLabel.translatesAutoresizingMaskIntoConstraints = false

        badgeView.translatesAutoresizingMaskIntoConstraints = false
        badgeView.backgroundColor = ArcaTheme.subtleFill
        badgeView.layer.cornerCurve = .continuous
        badgeView.layer.cornerRadius = ArcaTheme.Radius.badge
        badgeView.addSubview(badgeLabel)

        let row = UIStackView(arrangedSubviews: [subtitleLabel, badgeView, UIView()])
        row.axis = .horizontal
        row.alignment = .center
        row.spacing = 7
        row.translatesAutoresizingMaskIntoConstraints = false
        addSubview(row)

        NSLayoutConstraint.activate([
            badgeView.heightAnchor.constraint(equalToConstant: 20),
            badgeView.widthAnchor.constraint(greaterThanOrEqualToConstant: 24),
            badgeLabel.topAnchor.constraint(equalTo: badgeView.topAnchor, constant: 1),
            badgeLabel.bottomAnchor.constraint(equalTo: badgeView.bottomAnchor, constant: -1),
            badgeLabel.leadingAnchor.constraint(equalTo: badgeView.leadingAnchor, constant: 7),
            badgeLabel.trailingAnchor.constraint(equalTo: badgeView.trailingAnchor, constant: -7),

            row.topAnchor.constraint(equalTo: topAnchor),
            row.leadingAnchor.constraint(equalTo: leadingAnchor),
            row.trailingAnchor.constraint(equalTo: trailingAnchor),
            row.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -2),
        ])
    }

    required init?(coder: NSCoder) {
        fatalError("Programmatic UIKit only")
    }

    func configure(count: Int) {
        badgeLabel.text = "\(count)"
        badgeView.accessibilityLabel = "已安装 \(count) 个应用"
    }
}

// MARK: - Graphite Glass Empty State Cell (Honest Live Mode)

@MainActor
private final class LibraryEmptyStateCell: UICollectionViewCell {
    private let glassView = UIVisualEffectView(effect: nil)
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

        let stack = UIStackView(arrangedSubviews: [titleLabel, subtitleLabel])
        stack.axis = .vertical
        stack.spacing = 6
        stack.isLayoutMarginsRelativeArrangement = true
        stack.directionalLayoutMargins = NSDirectionalEdgeInsets(top: 18, leading: 16, bottom: 18, trailing: 16)
        stack.translatesAutoresizingMaskIntoConstraints = false
        glassView.contentView.addSubview(stack)

        NSLayoutConstraint.activate([
            glassView.topAnchor.constraint(equalTo: contentView.topAnchor),
            glassView.leadingAnchor.constraint(equalTo: contentView.leadingAnchor),
            glassView.trailingAnchor.constraint(equalTo: contentView.trailingAnchor),
            glassView.bottomAnchor.constraint(equalTo: contentView.bottomAnchor),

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
        let reduceTransparency = UIAccessibility.isReduceTransparencyEnabled
        let scale = max(traitCollection.displayScale, 2.0)

        #if compiler(>=6.2)
        if #available(iOS 26.0, *), !reduceTransparency {
            let glass = UIGlassEffect(style: .regular)
            glass.tintColor = ArcaTheme.nativeGlassTint
            glassView.effect = glass
            glassView.backgroundColor = nil
            glassView.cornerConfiguration = .uniformCorners(radius: .fixed(Double(ArcaTheme.Radius.card)))
            glassView.layer.borderWidth = 0
            return
        }
        #endif

        glassView.effect = nil
        glassView.backgroundColor = ArcaTheme.surfaceBackground
        glassView.layer.cornerRadius = ArcaTheme.Radius.card
        glassView.layer.borderWidth = 1.0 / scale
        glassView.layer.borderColor = ArcaTheme.hairlineBorder.resolvedColor(with: traitCollection).cgColor
    }

    func configure(title: String, subtitle: String) {
        titleLabel.text = title
        subtitleLabel.text = subtitle
    }
}
