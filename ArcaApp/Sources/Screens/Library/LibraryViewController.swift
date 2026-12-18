import UIKit

/// Arca Resource Library (`资源库`) — Pure Native UITableViewController.
/// Uses the exact same native `UITableViewController.refreshControl` pipeline as `AppIDsViewController`
/// so pull-to-refresh threshold, rubber-banding, and large-title coordination behave identically to Apple first-party apps.
@MainActor
final class LibraryViewController: UITableViewController {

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

    private var dataSource: UITableViewDiffableDataSource<Section, Item>!
    private let countHeaderView = LibrarySectionCountHeaderView()

    private var refreshBarItem: UIBarButtonItem!
    private var addBarItem: UIBarButtonItem!
    private var areActionButtonsHiddenForCapsule = false
    private var lastRenderedApps: [InstalledAppItem] = []
    private var lastRenderedCanRenew: Bool = false
    private var lastRenderedSignedIn: Bool = false
    private var hasAppliedInitialSnapshot = false
    private var pullRefreshStartedAt: Date?
    private var pendingEndRefreshWork: DispatchWorkItem?
    private var isPresentingSelfResignAlert = false

    init(environment: ArcaEnvironment, coordinator: ArcaCoordinator) {
        self.environment = environment
        self.coordinator = coordinator
        super.init(style: .plain)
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

        configureTableView()
        configureBarButtons()
        configureDataSource()
        refreshAll(animating: false)

        observerID = environment.addObserver { [weak self] in
            self?.refreshAll(animating: true)
        }
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        sizeTableHeaderIfNeeded()
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        pendingEndRefreshWork?.cancel()
        pendingEndRefreshWork = nil
        if refreshControl?.isRefreshing == true {
            refreshControl?.endRefreshing()
        }
    }

    // MARK: - Table View & Native Pull-to-Refresh (Identical Pipeline to AppIDsViewController)

    private func configureTableView() {
        tableView.backgroundColor = ArcaTheme.canvasBackground
        tableView.separatorStyle = .none
        tableView.alwaysBounceVertical = true
        tableView.showsVerticalScrollIndicator = true
        tableView.estimatedRowHeight = 90
        tableView.rowHeight = UITableView.automaticDimension
        tableView.contentInset = UIEdgeInsets(top: 0, left: 0, bottom: 20, right: 0)
        tableView.sectionHeaderTopPadding = 0
        tableView.register(LibraryAppCell.self, forCellReuseIdentifier: LibraryAppCell.reuseID)
        tableView.register(LibraryEmptyStateCell.self, forCellReuseIdentifier: LibraryEmptyStateCell.reuseID)

        countHeaderView.configure(count: environment.store.installedApps.count)
        tableView.tableHeaderView = countHeaderView
        sizeTableHeaderIfNeeded()

        if environment.realEngine != nil {
            let refresh = UIRefreshControl()
            refresh.tintColor = ArcaTheme.accent
            refresh.addTarget(self, action: #selector(pullToRefreshTriggered), for: .valueChanged)
            refreshControl = refresh
        }
    }

    private func sizeTableHeaderIfNeeded() {
        let width = tableView.bounds.width
        guard width > 0 else { return }
        let targetHeight: CGFloat = 34
        if countHeaderView.frame.width != width || countHeaderView.frame.height != targetHeight {
            countHeaderView.frame = CGRect(x: 0, y: 0, width: width, height: targetHeight)
            tableView.tableHeaderView = countHeaderView
        }
    }

    @objc private func pullToRefreshTriggered() {
        guard let engine = environment.realEngine else {
            refreshControl?.endRefreshing()
            return
        }
        pendingEndRefreshWork?.cancel()
        pendingEndRefreshWork = nil
        pullRefreshStartedAt = Date()
        ArcaTheme.lightImpactHaptic()

        if !engine.isListingApps {
            engine.refreshInstalledApps(silent: false)
        }
        if !engine.isListingApps {
            endRefreshControlSmoothly()
        }
    }

    private func endRefreshControlSmoothly() {
        guard let rc = refreshControl, rc.isRefreshing else { return }
        guard environment.realEngine?.isListingApps != true else { return }

        let elapsed = pullRefreshStartedAt.map { Date().timeIntervalSince($0) } ?? 1.0
        let remaining = max(0, 0.32 - elapsed)
        pendingEndRefreshWork?.cancel()
        if remaining > 0.02 {
            let work = DispatchWorkItem { [weak self] in
                guard let self,
                      self.environment.realEngine?.isListingApps != true,
                      let rc = self.refreshControl,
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
        dataSource = UITableViewDiffableDataSource<Section, Item>(tableView: tableView) { [weak self] tableView, indexPath, item in
            guard let self else { return UITableViewCell() }
            switch item {
            case .app(let appID):
                let cell = tableView.dequeueReusableCell(withIdentifier: LibraryAppCell.reuseID, for: indexPath) as! LibraryAppCell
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
                let cell = tableView.dequeueReusableCell(withIdentifier: LibraryEmptyStateCell.reuseID, for: indexPath) as! LibraryEmptyStateCell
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
        dataSource.defaultRowAnimation = .fade
    }

    private func refreshAll(animating: Bool) {
        syncBarButtonsWithCapsule(animated: animating)
        if environment.realEngine?.isListingApps != true {
            endRefreshControlSmoothly()
        }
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

        countHeaderView.configure(count: apps.count)

        let existing = dataSource.snapshot()
        let nextItems: [Item] = apps.isEmpty ? [.emptyState] : apps.map { Item.app($0.id) }
        let isPaid = (environment.store.account.tier == .paidDeveloper)

        // Fast-path in-place update when row identities & ordering are unchanged:
        // avoids `reconfigureItems` layout passes that interrupt 120Hz progress pill animations!
        if existing.sectionIdentifiers == [.apps] && existing.itemIdentifiers == nextItems && !apps.isEmpty {
            let appsByID = Dictionary(uniqueKeysWithValues: apps.map { ($0.id, $0) })
            for indexPath in tableView.indexPathsForVisibleRows ?? [] {
                guard case .app(let id) = dataSource.itemIdentifier(for: indexPath),
                      let app = appsByID[id],
                      let cell = tableView.cellForRow(at: indexPath) as? LibraryAppCell else {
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

    override func tableView(_ tableView: UITableView, shouldHighlightRowAt indexPath: IndexPath) -> Bool {
        false
    }

    override func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        // Strict rule: tapping the app card itself performs no action.
    }

    override func tableView(
        _ tableView: UITableView,
        contextMenuConfigurationForRowAt indexPath: IndexPath,
        point: CGPoint
    ) -> UIContextMenuConfiguration? {
        guard let item = dataSource.itemIdentifier(for: indexPath),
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

    override func tableView(
        _ tableView: UITableView,
        previewForHighlightingContextMenuWithConfiguration configuration: UIContextMenuConfiguration
    ) -> UITargetedPreview? {
        targetedCardPreview(for: configuration)
    }

    override func tableView(
        _ tableView: UITableView,
        previewForDismissingContextMenuWithConfiguration configuration: UIContextMenuConfiguration
    ) -> UITargetedPreview? {
        targetedCardPreview(for: configuration)
    }

    private func targetedCardPreview(for configuration: UIContextMenuConfiguration) -> UITargetedPreview? {
        guard let nsPath = configuration.identifier as? NSIndexPath,
              let cell = tableView.cellForRow(at: nsPath as IndexPath) as? LibraryAppCell else {
            return nil
        }
        let params = UIPreviewParameters()
        params.backgroundColor = .clear
        params.visiblePath = UIBezierPath(roundedRect: cell.cardPreviewView.bounds, cornerRadius: ArcaTheme.Radius.card)
        return UITargetedPreview(view: cell.cardPreviewView, parameters: params)
    }
}

// MARK: - Compact Restrained Section Header ("已安装的应用 [3]")

@MainActor
private final class LibrarySectionCountHeaderView: UIView {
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
private final class LibraryEmptyStateCell: UITableViewCell {
    static let reuseID = "ArcaLibraryEmptyStateCell"

    private let cardView = UIView()
    private let titleLabel = ArcaTheme.label(style: .headline, weight: .semibold, color: ArcaTheme.primaryText)
    private let subtitleLabel = ArcaTheme.label(style: .subheadline, color: ArcaTheme.secondaryText)

    override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
        super.init(style: style, reuseIdentifier: reuseIdentifier)
        selectionStyle = .none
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
    }

    required init?(coder: NSCoder) {
        fatalError("Programmatic UIKit only")
    }

    override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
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
