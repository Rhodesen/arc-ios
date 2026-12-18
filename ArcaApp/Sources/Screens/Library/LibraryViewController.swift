import UIKit

/// Arca Resource Library (`资源库`) — Pure Native UICollectionViewController + Compositional Layout.
/// Aligned 1:1 with Apple's modern UIKit list architecture and SideStore's `MyAppsViewController`:
/// - Official standard Large Title (`prefersLargeTitles = true` + `largeTitleDisplayMode = .always`).
/// - Standard Section Header (`elementKindSectionHeader`) instead of `UITableView.tableHeaderView`.
/// - `collectionView.refreshControl` driven by `.primaryActionTriggered` with per-pull completion
///   and drag-safe `endRefreshing()` (never calls `endRefreshing()` while dragging or in `viewWillDisappear`).
@MainActor
final class LibraryViewController: UICollectionViewController {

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

    private var dataSource: UICollectionViewDiffableDataSource<Section, Item>!

    private var refreshBarItem: UIBarButtonItem!
    private var addBarItem: UIBarButtonItem!
    private var areActionButtonsHiddenForCapsule = false
    private var lastRenderedApps: [InstalledAppItem] = []
    private var lastRenderedCanRenew: Bool = false
    private var lastRenderedSignedIn: Bool = false
    private var hasAppliedInitialSnapshot = false

    private var activePullRefreshToken: UUID?
    private var pullRefreshStartedAt: Date?
    private var pendingEndRefreshWork: DispatchWorkItem?
    private var pendingEndRefreshAfterDrag = false
    private var isPresentingSelfResignAlert = false

    init(environment: ArcaEnvironment, coordinator: ArcaCoordinator) {
        self.environment = environment
        self.coordinator = coordinator
        super.init(collectionViewLayout: Self.makeLayout())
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

    private static func makeLayout() -> UICollectionViewCompositionalLayout {
        let itemSize = NSCollectionLayoutSize(
            widthDimension: .fractionalWidth(1.0),
            heightDimension: .estimated(90)
        )
        let item = NSCollectionLayoutItem(layoutSize: itemSize)
        let group = NSCollectionLayoutGroup.vertical(layoutSize: itemSize, subitems: [item])
        let section = NSCollectionLayoutSection(group: group)
        section.contentInsets = NSDirectionalEdgeInsets(top: 0, leading: 0, bottom: 20, trailing: 0)

        let headerSize = NSCollectionLayoutSize(
            widthDimension: .fractionalWidth(1.0),
            heightDimension: .estimated(34)
        )
        let header = NSCollectionLayoutBoundarySupplementaryItem(
            layoutSize: headerSize,
            elementKind: UICollectionView.elementKindSectionHeader,
            alignment: .top
        )
        section.boundarySupplementaryItems = [header]

        return UICollectionViewCompositionalLayout(section: section)
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = ArcaTheme.canvasBackground
        navigationItem.title = L("Library")
        navigationItem.largeTitleDisplayMode = .always

        configureCollectionView()
        configureBarButtons()
        configureDataSource()
        refreshAll(animating: false)

        observerID = environment.addObserver { [weak self] in
            self?.refreshAll(animating: true)
        }
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        // Safety recovery only: if an earlier pull finished while off-screen and the spinner lingered,
        // settle it cleanly now that the view is visible and idle.
        if activePullRefreshToken == nil,
           let rc = collectionView.refreshControl,
           rc.isRefreshing,
           !collectionView.isDragging,
           !collectionView.isTracking {
            pendingEndRefreshAfterDrag = false
            rc.endRefreshing()
        }
    }

    // MARK: - Collection View & SideStore-Aligned Native Pull-to-Refresh

    private func configureCollectionView() {
        collectionView.backgroundColor = ArcaTheme.canvasBackground
        collectionView.alwaysBounceVertical = true
        collectionView.showsVerticalScrollIndicator = true
        collectionView.register(LibraryAppCell.self, forCellWithReuseIdentifier: LibraryAppCell.reuseID)
        collectionView.register(LibraryEmptyStateCell.self, forCellWithReuseIdentifier: LibraryEmptyStateCell.reuseID)
        collectionView.register(
            LibrarySectionCountHeaderView.self,
            forSupplementaryViewOfKind: UICollectionView.elementKindSectionHeader,
            withReuseIdentifier: LibrarySectionCountHeaderView.reuseID
        )

        if environment.realEngine != nil {
            let refresh = UIRefreshControl()
            refresh.tintColor = ArcaTheme.accent
            refresh.addTarget(self, action: #selector(pullToRefreshTriggered(_:)), for: .primaryActionTriggered)
            collectionView.refreshControl = refresh
        }
    }

    @objc private func pullToRefreshTriggered(_ sender: UIRefreshControl) {
        ArcaTheme.lightImpactHaptic()
        guard let engine = environment.realEngine else {
            finishPullRefresh(sender)
            return
        }
        pendingEndRefreshWork?.cancel()
        pendingEndRefreshWork = nil
        let token = UUID()
        activePullRefreshToken = token
        pullRefreshStartedAt = Date()
        pendingEndRefreshAfterDrag = false

        engine.refreshInstalledApps(silent: false) { [weak self, weak sender] in
            guard let self, let sender, self.activePullRefreshToken == token else { return }
            self.activePullRefreshToken = nil
            self.finishPullRefresh(sender)
        }
    }

    private func finishPullRefresh(_ sender: UIRefreshControl) {
        guard sender.isRefreshing else { return }
        if collectionView.isDragging || collectionView.isTracking {
            pendingEndRefreshAfterDrag = true
            return
        }
        let elapsed = pullRefreshStartedAt.map { Date().timeIntervalSince($0) } ?? 1.0
        let remaining = max(0, 0.45 - elapsed)
        pendingEndRefreshWork?.cancel()
        if remaining > 0.02 {
            let work = DispatchWorkItem { [weak self, weak sender] in
                guard let self, let sender, sender.isRefreshing else { return }
                if self.collectionView.isDragging || self.collectionView.isTracking {
                    self.pendingEndRefreshAfterDrag = true
                    return
                }
                self.pendingEndRefreshAfterDrag = false
                self.pullRefreshStartedAt = nil
                sender.endRefreshing()
            }
            pendingEndRefreshWork = work
            DispatchQueue.main.asyncAfter(deadline: .now() + remaining, execute: work)
        } else {
            pendingEndRefreshAfterDrag = false
            pullRefreshStartedAt = nil
            sender.endRefreshing()
        }
    }

    override func scrollViewDidEndDragging(_ scrollView: UIScrollView, willDecelerate decelerate: Bool) {
        if pendingEndRefreshAfterDrag, !decelerate {
            settleDeferredPullRefresh()
        }
    }

    override func scrollViewDidEndDecelerating(_ scrollView: UIScrollView) {
        if pendingEndRefreshAfterDrag {
            settleDeferredPullRefresh()
        }
    }

    private func settleDeferredPullRefresh() {
        guard pendingEndRefreshAfterDrag,
              !collectionView.isDragging,
              !collectionView.isTracking else { return }
        if let rc = collectionView.refreshControl, rc.isRefreshing {
            finishPullRefresh(rc)
        } else {
            pendingEndRefreshAfterDrag = false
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
        refresh.accessibilityLabel = L("Refresh All Apps")
        refresh.accessibilityIdentifier = "arca.library.refreshAll"

        let importMenu = UIMenu(children: [
            UIAction(
                title: L("Import IPA from Files"),
                image: UIImage(systemName: "doc.badge.plus")
            ) { [weak self] _ in
                ArcaTheme.lightImpactHaptic()
                self?.coordinator?.presentIPAImport()
            },
            UIAction(
                title: L("Import IPA from URL"),
                image: UIImage(systemName: "link.badge.plus")
            ) { [weak self] _ in
                ArcaTheme.lightImpactHaptic()
                self?.coordinator?.presentIPAImportFromURL()
            },
        ])
        let add = UIBarButtonItem(
            title: nil,
            image: UIImage(systemName: "plus", withConfiguration: symbolCfg),
            primaryAction: nil,
            menu: importMenu
        )
        add.tintColor = ArcaTheme.accent
        add.accessibilityLabel = L("Add App")
        add.accessibilityIdentifier = "arca.library.add"

        self.refreshBarItem = refresh
        self.addBarItem = add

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

    // MARK: - Diffable Data Source

    private func configureDataSource() {
        dataSource = UICollectionViewDiffableDataSource<Section, Item>(collectionView: collectionView) { [weak self] collectionView, indexPath, item in
            guard let self else { return UICollectionViewCell() }
            switch item {
            case .app(let appID):
                let cell = collectionView.dequeueReusableCell(withReuseIdentifier: LibraryAppCell.reuseID, for: indexPath) as! LibraryAppCell
                if let app = self.environment.store.installedApps.first(where: { $0.id == appID }) {
                    cell.configure(
                        with: app,
                        canRenew: self.environment.store.canRenew,
                        isPaidAccount: self.environment.store.account.tier == .paidDeveloper,
                        onRenew: { [weak self] in
                            self?.environment.store.renewApp(id: app.id)
                        },
                        onCancelRenew: { [weak self] in
                            self?.environment.store.cancelSubTask(id: app.id)
                        }
                    )
                }
                return cell

            case .emptyState:
                let cell = collectionView.dequeueReusableCell(withReuseIdentifier: LibraryEmptyStateCell.reuseID, for: indexPath) as! LibraryEmptyStateCell
                let isLive = (self.environment.store.mode == .live)
                let isRealEngine = (self.environment.realEngine != nil)
                let isSignedIn = self.environment.store.account.isSignedIn
                cell.configure(
                    title: isSignedIn ? L("No Apps for This Account") : L("No Installed Apps"),
                    subtitle: isRealEngine
                        ? (isSignedIn
                            ? L("Only apps signed by your current Apple Account appear here. Pull to refresh or tap + to import an IPA.")
                            : L("Sign in to your Apple Account in Settings to view and refresh your sideloaded apps."))
                        : (isLive
                            ? L("Tap + to import an IPA, or open Settings to manage your account and pairing.")
                            : L("The list is empty."))
                )
                return cell
            }
        }

        dataSource.supplementaryViewProvider = { [weak self] collectionView, kind, indexPath in
            guard kind == UICollectionView.elementKindSectionHeader else { return nil }
            let header = collectionView.dequeueReusableSupplementaryView(
                ofKind: kind,
                withReuseIdentifier: LibrarySectionCountHeaderView.reuseID,
                for: indexPath
            ) as! LibrarySectionCountHeaderView
            header.configure(count: self?.environment.store.installedApps.count ?? 0)
            return header
        }
    }

    private func updateVisibleSectionHeader(count: Int) {
        if let header = collectionView.supplementaryView(
            forElementKind: UICollectionView.elementKindSectionHeader,
            at: IndexPath(item: 0, section: 0)
        ) as? LibrarySectionCountHeaderView {
            header.configure(count: count)
        }
    }

    private func refreshAll(animating: Bool) {
        syncBarButtonsWithCapsule(animated: animating)
        presentSelfResignAlertIfNeeded()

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

        updateVisibleSectionHeader(count: apps.count)

        let existing = dataSource.snapshot()
        let nextItems: [Item] = apps.isEmpty ? [.emptyState] : apps.map { Item.app($0.id) }
        let isPaid = (environment.store.account.tier == .paidDeveloper)

        // Fast-path in-place update when item identities & ordering are unchanged:
        // avoids layout passes that interrupt 120Hz progress pill animations.
        if existing.sectionIdentifiers == [.apps] && existing.itemIdentifiers == nextItems && !apps.isEmpty {
            let appsByID = Dictionary(uniqueKeysWithValues: apps.map { ($0.id, $0) })
            for indexPath in collectionView.indexPathsForVisibleItems {
                guard case .app(let id) = dataSource.itemIdentifier(for: indexPath),
                      let app = appsByID[id],
                      let cell = collectionView.cellForItem(at: indexPath) as? LibraryAppCell else {
                    continue
                }
                cell.configure(
                    with: app,
                    canRenew: canRenew,
                    isPaidAccount: isPaid,
                    onRenew: { [weak self] in
                        self?.environment.store.renewApp(id: app.id)
                    },
                    onCancelRenew: { [weak self] in
                        self?.environment.store.cancelSubTask(id: app.id)
                    }
                )
            }
        } else {
            var snap = NSDiffableDataSourceSnapshot<Section, Item>()
            snap.appendSections([.apps])
            snap.appendItems(nextItems, toSection: .apps)

            let existingSet = Set(existing.itemIdentifiers)
            let toReconfigure = snap.itemIdentifiers.filter { existingSet.contains($0) }
            if !toReconfigure.isEmpty {
                snap.reconfigureItems(toReconfigure)
            }

            dataSource.apply(snap, animatingDifferences: animating && !UIAccessibility.isReduceMotionEnabled)
        }
    }

    private func presentSelfResignAlertIfNeeded() {
        guard !isPresentingSelfResignAlert,
              viewIfLoaded?.window != nil,
              presentedViewController == nil,
              let engine = environment.realEngine,
              let reason = engine.selfResignWarningReason,
              !reason.isEmpty else {
            return
        }
        isPresentingSelfResignAlert = true
        let alert = UIAlertController(
            title: L("Resign Arca"),
            message: L("To keep Arca working, it should be reinstalled using your active signing certificate. Arca will briefly close during the final step.\n\nReason: %@", reason),
            preferredStyle: .alert
        )
        alert.addAction(UIAlertAction(title: L("Resign Later"), style: .cancel) { [weak self] _ in
            self?.isPresentingSelfResignAlert = false
            self?.environment.realEngine?.dismissSelfResignWarning()
        })
        alert.addAction(UIAlertAction(title: L("Resign Now"), style: .default) { [weak self] _ in
            self?.isPresentingSelfResignAlert = false
            ArcaTheme.mediumImpactHaptic()
            self?.environment.realEngine?.resignSelfAppNow()
        })
        present(alert, animated: !UIAccessibility.isReduceMotionEnabled)
    }

    // MARK: - Strict Interaction Rules (No tap navigation; Long-press context menu only)

    override func collectionView(_ collectionView: UICollectionView, shouldHighlightItemAt indexPath: IndexPath) -> Bool {
        false
    }

    override func collectionView(_ collectionView: UICollectionView, shouldSelectItemAt indexPath: IndexPath) -> Bool {
        false
    }

    override func collectionView(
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
                title: L("Refresh App"),
                image: UIImage(systemName: "arrow.clockwise"),
                attributes: canRenew ? [] : [.disabled]
            ) { _ in
                ArcaTheme.mediumImpactHaptic()
                self?.environment.store.renewApp(id: app.id)
            }

            let detailAction = UIAction(
                title: L("App Details"),
                image: UIImage(systemName: "info.circle")
            ) { _ in
                self?.coordinator?.showAppDetail(appID: app.id, from: self?.navigationController)
            }

            let copyIDAction = UIAction(
                title: L("Copy Bundle ID"),
                image: UIImage(systemName: "doc.on.doc")
            ) { _ in
                UIPasteboard.general.string = app.bundleIdentifier
                ArcaTheme.lightImpactHaptic()
            }

            var actions: [UIMenuElement] = [renewAction, detailAction, copyIDAction]
            if let engine = self?.environment.realEngine {
                let uninstallAction = UIAction(
                    title: L("Uninstall App"),
                    image: UIImage(systemName: "trash"),
                    attributes: .destructive
                ) { [weak self] _ in
                    guard let self else { return }
                    let alert = UIAlertController(
                        title: L("Uninstall \"%@\"?", app.name),
                        message: L("This removes the app, its sandbox data, and its cached renewal archive from this iPhone."),
                        preferredStyle: .alert
                    )
                    alert.addAction(UIAlertAction(title: L("Cancel"), style: .cancel))
                    alert.addAction(UIAlertAction(title: L("Uninstall"), style: .destructive) { _ in
                        engine.uninstallInstalledApp(bundleID: app.id)
                    })
                    self.present(alert, animated: !UIAccessibility.isReduceMotionEnabled)
                }
                actions.append(uninstallAction)
            }

            return UIMenu(title: app.name, children: actions)
        }
    }

    override func collectionView(
        _ collectionView: UICollectionView,
        contextMenuConfiguration configuration: UIContextMenuConfiguration,
        highlightPreviewForItemAt indexPath: IndexPath
    ) -> UITargetedPreview? {
        targetedCardPreview(at: indexPath)
    }

    override func collectionView(
        _ collectionView: UICollectionView,
        contextMenuConfiguration configuration: UIContextMenuConfiguration,
        dismissalPreviewForItemAt indexPath: IndexPath
    ) -> UITargetedPreview? {
        targetedCardPreview(at: indexPath)
    }

    private func targetedCardPreview(at indexPath: IndexPath) -> UITargetedPreview? {
        guard let cell = collectionView.cellForItem(at: indexPath) as? LibraryAppCell else {
            return nil
        }
        let params = UIPreviewParameters()
        params.backgroundColor = .clear
        params.visiblePath = UIBezierPath(roundedRect: cell.cardPreviewView.bounds, cornerRadius: ArcaTheme.Radius.card)
        return UITargetedPreview(view: cell.cardPreviewView, parameters: params)
    }
}

// MARK: - Native Section Header ("已安装的应用 [3]")

@MainActor
private final class LibrarySectionCountHeaderView: UICollectionReusableView {
    static let reuseID = "ArcaLibrarySectionCountHeader"

    private let subtitleLabel = ArcaTheme.label(L("Installed Apps"), style: .footnote, weight: .medium, color: ArcaTheme.secondaryText, lines: 1)
    private let badgeView = UIView()
    private let badgeLabel = ArcaTheme.label("0", style: .caption1, weight: .semibold, color: ArcaTheme.secondaryText, lines: 1)

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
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

            row.topAnchor.constraint(equalTo: topAnchor, constant: 6),
            row.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 20),
            row.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -20),
            row.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -4),
        ])
    }

    required init?(coder: NSCoder) {
        fatalError("Programmatic UIKit only")
    }

    func configure(count: Int) {
        badgeLabel.text = "\(count)"
        badgeView.accessibilityLabel = L("%lld installed apps", count)
    }
}

// MARK: - Clean Native Empty State Cell (Honest Live Mode)

@MainActor
private final class LibraryEmptyStateCell: UICollectionViewCell {
    static let reuseID = "ArcaLibraryEmptyStateCell"

    private let cardView = UIView()
    private let titleLabel = ArcaTheme.label(style: .headline, weight: .semibold, color: ArcaTheme.primaryText)
    private let subtitleLabel = ArcaTheme.label(style: .subheadline, color: ArcaTheme.secondaryText)

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        backgroundConfiguration = .clear()
        contentView.backgroundColor = .clear

        cardView.translatesAutoresizingMaskIntoConstraints = false
        cardView.clipsToBounds = true
        cardView.layer.cornerCurve = .continuous
        cardView.layer.cornerRadius = ArcaTheme.Radius.card
        contentView.addSubview(cardView)

        let stack = UIStackView(arrangedSubviews: [titleLabel, subtitleLabel])
        stack.axis = .vertical
        stack.spacing = 6
        stack.isLayoutMarginsRelativeArrangement = true
        stack.directionalLayoutMargins = NSDirectionalEdgeInsets(top: 18, leading: 16, bottom: 18, trailing: 16)
        stack.translatesAutoresizingMaskIntoConstraints = false
        cardView.addSubview(stack)

        NSLayoutConstraint.activate([
            cardView.topAnchor.constraint(equalTo: contentView.topAnchor, constant: 6),
            cardView.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: 16),
            cardView.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -16),
            cardView.bottomAnchor.constraint(equalTo: contentView.bottomAnchor, constant: -6),

            stack.topAnchor.constraint(equalTo: cardView.topAnchor),
            stack.leadingAnchor.constraint(equalTo: cardView.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: cardView.trailingAnchor),
            stack.bottomAnchor.constraint(equalTo: cardView.bottomAnchor),
        ])
        applySurface()
        if #available(iOS 17.0, *) {
            registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (self: Self, _) in
                self.applySurface()
            }
        }
    }

    required init?(coder: NSCoder) {
        fatalError("Programmatic UIKit only")
    }

    override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        if #available(iOS 17.0, *) { return }
        guard traitCollection.hasDifferentColorAppearance(comparedTo: previousTraitCollection) else { return }
        applySurface()
    }

    private func applySurface() {
        let scale = max(traitCollection.displayScale, 2.0)
        cardView.backgroundColor = ArcaTheme.surfaceBackground
        cardView.layer.borderWidth = 1.0 / scale
        cardView.layer.borderColor = ArcaTheme.hairlineBorder.resolvedColor(with: traitCollection).cgColor
    }

    func configure(title: String, subtitle: String) {
        titleLabel.text = title
        subtitleLabel.text = subtitle
    }
}
