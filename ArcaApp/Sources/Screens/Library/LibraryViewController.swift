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
    private var pullRefreshStartedAt: Date?
    private var pendingEndRefreshWork: DispatchWorkItem?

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
        navigationItem.title = L("Library")
        navigationItem.largeTitleDisplayMode = .always

        configureBarButtons()
        configureCollectionView()
        configureDataSource()
        refreshAll(animating: false)

        observerID = environment.addObserver { [weak self] in
            self?.refreshAll(animating: true)
        }
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        pendingEndRefreshWork?.cancel()
        pendingEndRefreshWork = nil
        if collectionView.refreshControl?.isRefreshing == true {
            collectionView.refreshControl?.endRefreshing()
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
            refresh.addTarget(self, action: #selector(pullToRefreshTriggered), for: .valueChanged)
            cv.refreshControl = refresh
        }
        return cv
    }

    @objc private func pullToRefreshTriggered() {
        guard let engine = environment.realEngine else {
            collectionView.refreshControl?.endRefreshing()
            return
        }
        pendingEndRefreshWork?.cancel()
        pendingEndRefreshWork = nil
        pullRefreshStartedAt = Date()
        ArcaTheme.lightImpactHaptic()

        if !engine.isListingApps {
            engine.refreshInstalledApps(silent: false)
        }
        // If listing finished synchronously (e.g., unpaired) or did not enter loading state, end cleanly.
        if !engine.isListingApps {
            endRefreshControlSmoothly()
        }
    }

    private func endRefreshControlSmoothly() {
        guard let rc = collectionView.refreshControl, rc.isRefreshing else { return }
        guard environment.realEngine?.isListingApps != true else { return }

        let elapsed = pullRefreshStartedAt.map { Date().timeIntervalSince($0) } ?? 1.0
        let remaining = max(0, 0.32 - elapsed)
        pendingEndRefreshWork?.cancel()
        if remaining > 0.02 {
            let work = DispatchWorkItem { [weak self] in
                guard let self,
                      self.environment.realEngine?.isListingApps != true,
                      let rc = self.collectionView.refreshControl,
                      rc.isRefreshing else { return }
                self.pullRefreshStartedAt = nil
                rc.endRefreshing()
            }
            pendingEndRefreshWork = work
            DispatchQueue.main.asyncAfter(deadline: .now() + remaining, execute: work)
        } else {
            pullRefreshStartedAt = nil
            rc.endRefreshing()
        }
    }

    private func configureDataSource() {
        let appReg = UICollectionView.CellRegistration<LibraryAppCell, String> { [weak self] cell, _, appID in
            guard let self,
                  let app = self.environment.store.installedApps.first(where: { $0.id == appID }) else { return }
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

        let emptyReg = UICollectionView.CellRegistration<LibraryEmptyStateCell, Void> { [weak self] cell, _, _ in
            guard let self else { return }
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
        if environment.realEngine?.isListingApps != true {
            endRefreshControlSmoothly()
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
        let nextItems: [Item] = apps.isEmpty ? [.emptyState] : apps.map { Item.app($0.id) }
        let isPaid = (environment.store.account.tier == .paidDeveloper)

        // Fast-path in-place update when row identities & ordering are unchanged:
        // avoids `reconfigureItems` layout passes that interrupt 120Hz progress pill animations!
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
                if engine.hasArchivedIPA(forBundleID: app.id) {
                    let fullResignAction = UIAction(
                        title: L("Force Full Re-sign"),
                        image: UIImage(systemName: "arrow.triangle.2.circlepath.circle"),
                        attributes: canRenew ? [] : [.disabled]
                    ) { _ in
                        ArcaTheme.mediumImpactHaptic()
                        engine.forceFullResignApp(id: app.id)
                    }
                    actions.insert(fullResignAction, at: 1)
                }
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
    private let subtitleLabel = ArcaTheme.label(L("Installed Apps"), style: .footnote, weight: .medium, color: ArcaTheme.secondaryText, lines: 1)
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
        badgeView.accessibilityLabel = L("%lld installed apps", count)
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
