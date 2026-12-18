import UIKit

/// App IDs quota & registered identifiers management screen (P05 Read-Only Portal Query).
@MainActor
final class AppIDsViewController: UITableViewController {

    private let environment: ArcaEnvironment
    private var observerID: UUID?

    init(environment: ArcaEnvironment) {
        self.environment = environment
        super.init(style: .insetGrouped)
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
        title = L("App IDs")
        navigationItem.largeTitleDisplayMode = .never

        view.backgroundColor = ArcaTheme.canvasBackground
        tableView.backgroundColor = ArcaTheme.canvasBackground
        tableView.separatorColor = ArcaTheme.separator
        tableView.register(UITableViewCell.self, forCellReuseIdentifier: "AppIDRow")

        if environment.realEngine != nil {
            let refresh = UIRefreshControl()
            refresh.tintColor = ArcaTheme.accent
            refresh.addTarget(self, action: #selector(refreshTriggered), for: .valueChanged)
            refreshControl = refresh

            navigationItem.rightBarButtonItem = UIBarButtonItem(
                image: UIImage(systemName: "arrow.clockwise"),
                style: .plain,
                target: self,
                action: #selector(refreshTriggered)
            )
            navigationItem.rightBarButtonItem?.tintColor = ArcaTheme.accent
        }

        observerID = environment.addObserver { [weak self] in
            self?.syncRefreshState()
            self?.reloadTableSafelyAfterTransition()
        }

        // On-demand readonly fetch when signed in and not yet loaded
        if let engine = environment.realEngine,
           environment.store.account.isSignedIn,
           environment.store.appIDQuota.used == nil,
           !engine.isRefreshingResources {
            engine.refreshDeveloperResources()
        }
    }

    @objc private func refreshTriggered() {
        ArcaTheme.lightImpactHaptic()
        environment.realEngine?.refreshDeveloperResources()
    }

    private func syncRefreshState() {
        guard let engine = environment.realEngine else { return }
        if !engine.isRefreshingResources, !tableView.isDragging, !tableView.isTracking {
            refreshControl?.endRefreshing()
        }
        navigationItem.rightBarButtonItem?.isEnabled = !engine.isRefreshingResources
    }

    override func scrollViewDidEndDragging(_ scrollView: UIScrollView, willDecelerate decelerate: Bool) {
        if !decelerate, environment.realEngine?.isRefreshingResources == false {
            refreshControl?.endRefreshing()
        }
    }

    override func scrollViewDidEndDecelerating(_ scrollView: UIScrollView) {
        if environment.realEngine?.isRefreshingResources == false {
            refreshControl?.endRefreshing()
        }
    }

    override func numberOfSections(in tableView: UITableView) -> Int {
        2
    }

    override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        if section == 0 { return 2 }
        let records = environment.store.appIDQuota.records
        return max(records.count, 1)
    }

    override func tableView(_ tableView: UITableView, titleForHeaderInSection section: Int) -> String? {
        section == 0 ? L("Quota Overview") : L("Registered Identifiers")
    }

    override func tableView(_ tableView: UITableView, titleForFooterInSection section: Int) -> String? {
        guard section == 1 else { return nil }
        if let err = environment.realEngine?.lastResourceError {
            return err
        }
        return nil
    }

    override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = tableView.dequeueReusableCell(withIdentifier: "AppIDRow", for: indexPath)
        cell.backgroundColor = ArcaTheme.groupedSurfaceBackground
        cell.selectionStyle = .none
        cell.accessoryType = .none
        cell.accessoryView = nil

        let quota = environment.store.appIDQuota
        if indexPath.section == 0 {
            var cfg = UIListContentConfiguration.valueCell()
            if indexPath.row == 0 {
                cfg.text = L("Current Usage")
                if let used = quota.used, let limit = quota.limit {
                    cfg.secondaryText = "\(used) / \(limit)"
                } else if let used = quota.used {
                    cfg.secondaryText = L("%lld active", used)
                } else if environment.realEngine?.isRefreshingResources == true {
                    cfg.secondaryText = L("Loading…")
                } else {
                    cfg.secondaryText = L("Unavailable")
                }
            } else {
                cfg.text = L("Source")
                if environment.realEngine != nil {
                    cfg.secondaryText = environment.store.account.isSignedIn ? L("Apple Developer Portal") : L("Sign in required")
                } else {
                    cfg.secondaryText = environment.store.mode == .debugPreview ? L("Preview Mode") : L("Unavailable")
                }
            }
            cell.contentConfiguration = cfg
            return cell
        }

        if quota.records.isEmpty {
            var cfg = UIListContentConfiguration.cell()
            if environment.realEngine?.isRefreshingResources == true {
                cfg.text = L("Fetching App IDs from Apple…")
            } else if environment.realEngine != nil && !environment.store.account.isSignedIn {
                cfg.text = L("Sign in to your Apple Account to view App IDs")
            } else {
                cfg.text = L("No App IDs found")
            }
            cfg.textProperties.color = ArcaTheme.secondaryText
            cell.contentConfiguration = cfg
            return cell
        }

        let record = quota.records[indexPath.row]
        var cfg = UIListContentConfiguration.subtitleCell()
        cfg.text = record.name
        cfg.secondaryText = record.identifier
        cfg.secondaryTextProperties.color = ArcaTheme.secondaryText
        cfg.secondaryTextProperties.font = ArcaTheme.font(for: .caption1)

        if let days = record.remainingDays() {
            let badge = ArcaTheme.label(
                days <= 0 ? L("Expired") : L("%lldd", days),
                style: .footnote,
                weight: .medium,
                color: days <= 0 ? ArcaTheme.errorStatus : (days <= 2 ? ArcaTheme.warningStatus : ArcaTheme.secondaryText),
                lines: 1
            )
            badge.sizeToFit()
            cell.accessoryView = badge
        } else {
            cell.accessoryView = nil
        }

        cell.contentConfiguration = cfg
        return cell
    }
}
