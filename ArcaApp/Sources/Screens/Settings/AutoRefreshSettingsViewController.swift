import UIKit
import UserNotifications

@MainActor
final class AutoRefreshSettingsViewController: UITableViewController {

    private let environment: ArcaEnvironment
    private let manager = ArcaAutoRefreshManager.shared
    private var envObserverID: UUID?
    private var managerObserverID: UUID?

    private enum Page: Equatable {
        case main, timing, advanced, guide, history
    }

    private enum Row {
        case enabled, timing, scope, guide, advanced, lastRun, forecast, history, test
        case wifi, charging, retry, notifications, expiry
        case threshold(Int), step, openShortcuts, entry(ArcaRunSummary), empty
    }

    private let page: Page
    private var groups: [[Row]] {
        switch page {
        case .main:
            return [[.enabled, .timing, .scope], [.guide, .advanced], [.lastRun, .forecast, .history], [.test]]
        case .timing:
            return [(1...6).map { .threshold($0) }, [.threshold(0)]]
        case .advanced:
            return [[.wifi, .charging, .retry], [.notifications, .expiry]]
        case .guide:
            return [[.step, .step, .step, .openShortcuts]]
        case .history:
            return [manager.runHistory.isEmpty ? [.empty] : manager.runHistory.map { .entry($0) }]
        }
    }

    private static let relativeFormatter: RelativeDateTimeFormatter = {
        let f = RelativeDateTimeFormatter()
        f.unitsStyle = .short
        return f
    }()

    static func runHistoryScreen(environment: ArcaEnvironment) -> AutoRefreshSettingsViewController {
        AutoRefreshSettingsViewController(environment: environment, page: .history)
    }

    convenience init(environment: ArcaEnvironment) {
        self.init(environment: environment, page: .main)
    }

    private init(environment: ArcaEnvironment, page: Page) {
        self.page = page
        self.environment = environment
        super.init(style: .insetGrouped)
    }

    required init?(coder: NSCoder) {
        fatalError("Programmatic UIKit only")
    }

    deinit {
        if let id = envObserverID {
            let env = environment
            Task { @MainActor in env.removeObserver(id) }
        }
        if let id = managerObserverID {
            let mgr = manager
            Task { @MainActor in mgr.removeObserver(id) }
        }
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        switch page {
        case .main: title = L("Auto-Refresh")
        case .timing: title = L("Refresh Timing")
        case .advanced: title = L("Advanced Options")
        case .guide: title = L("Shortcuts Automation")
        case .history: title = L("Run History")
        }
        navigationItem.largeTitleDisplayMode = .never

        view.backgroundColor = ArcaTheme.canvasBackground
        tableView.backgroundColor = ArcaTheme.canvasBackground
        tableView.separatorColor = ArcaTheme.separator
        tableView.sectionHeaderTopPadding = 10
        tableView.register(UITableViewCell.self, forCellReuseIdentifier: "AutoRefreshRow")
        tableView.register(UITableViewCell.self, forCellReuseIdentifier: "AutoRefreshSwitch")
        tableView.register(AutoRefreshGuideStepCell.self, forCellReuseIdentifier: AutoRefreshGuideStepCell.reuseID)

        if page == .main {
            envObserverID = environment.addObserver { [weak self] in
                self?.scheduleReload()
            }
        }
        if page != .guide {
            managerObserverID = manager.addObserver { [weak self] in
                self?.scheduleReload()
            }
        }
    }

    private var reloadQueued = false

    private func scheduleReload() {
        guard !reloadQueued else { return }
        reloadQueued = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.reloadQueued = false
            self.reloadTableSafelyAfterTransition()
        }
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        if page == .advanced { manager.refreshNotificationAuthorizationStatus() }
        // Never reloadData() inside a cancelled interactive swipe-back transition.
        if let tc = transitionCoordinator {
            tc.animate(alongsideTransition: nil) { [weak self] ctx in
                guard let self, !ctx.isCancelled, self.viewIfLoaded?.window != nil else { return }
                self.reloadTableSafelyAfterTransition()
            }
        }
    }

    override func numberOfSections(in tableView: UITableView) -> Int { groups.count }

    override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        groups[section].count
    }

    override func tableView(_ tableView: UITableView, titleForHeaderInSection section: Int) -> String? {
        switch (page, section) {
        case (.main, 2): return L("Run History")
        case (.advanced, 0): return L("Conditions & Retry")
        case (.advanced, 1): return L("Notifications")
        case (.guide, 0): return L("Daily Check (Recommended)")
        default: return nil
        }
    }

    override func tableView(_ tableView: UITableView, titleForFooterInSection section: Int) -> String? {
        let settings = manager.settings
        switch (page, section) {
        case (.main, 0):
            if !settings.isEnabled { return L("Automatic checks are off. Your rules are saved.") }
            var notes = [settings.effectiveThresholdDays == nil
                ? L("Refreshes all eligible apps every time the automation runs.")
                : L("Apps above the selected threshold are skipped.")]
            if settings.wifiOnly { notes.append(L("Wi-Fi Only")) }
            if settings.chargingOnly { notes.append(L("While Charging Only")) }
            return notes.joined(separator: " · ")
        case (.main, 2):
            if manager.pendingRetry, let reason = manager.pendingRetryReason { return reason }
            return manager.lastRun?.summary
        case (.main, 3): return L("This runs a real refresh using your timing and app selection.")
        case (.timing, 0): return L("Shortcuts decides when to check. Arca checks how many days are left.")
        case (.advanced, 0): return L("With retry enabled, Arca can retry deferred checks when conditions allow and iOS lets it run.")
        case (.advanced, 1):
            switch manager.notificationAuthStatus {
            case .denied: return L("Notifications are blocked in iOS Settings.")
            case .notDetermined: return L("Open Auto-Refresh Alerts to allow notifications on this iPhone.")
            default: return nil
            }
        case (.guide, 0): return L("Optional triggers include joining Wi-Fi or connecting a charger. You only need one daily automation.")
        case (.history, 0): return L("Up to 30 recent checks are kept on this iPhone.")
        default: return nil
        }
    }

    override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let row = groups[indexPath.section][indexPath.row]
        switch row {
        case .lastRun, .forecast, .test: return statusCell(for: indexPath, row: row)
        case .step, .openShortcuts: return guideCell(for: indexPath)
        default: break
        }
        let isSwitchRow: Bool
        switch row {
        case .enabled, .wifi, .charging, .retry, .expiry: isSwitchRow = true
        default: isSwitchRow = false
        }
        let cell = tableView.dequeueReusableCell(withIdentifier: isSwitchRow ? "AutoRefreshSwitch" : "AutoRefreshRow", for: indexPath)
        cell.backgroundColor = ArcaTheme.groupedSurfaceBackground
        cell.tintColor = ArcaTheme.accent
        if !isSwitchRow {
            cell.accessoryView = nil
        }
        cell.accessoryType = .none
        cell.selectionStyle = .none
        var cfg = UIListContentConfiguration.valueCell()
        cfg.textProperties.color = ArcaTheme.primaryText
        cfg.secondaryTextProperties.color = ArcaTheme.secondaryText
        cfg.textProperties.numberOfLines = 0
        let settings = manager.settings
        func link(_ title: String, _ detail: String? = nil) {
            cfg.text = title
            cfg.secondaryText = detail
            cell.accessoryType = .disclosureIndicator
            cell.selectionStyle = .default
        }
        func toggle(_ title: String, _ value: Bool, _ action: Selector) {
            cfg.text = title
            let control = ArcaTheme.reusableSwitch(in: cell)
            control.accessibilityLabel = title
            control.isOn = value
            control.addTarget(self, action: action, for: .valueChanged)
        }
        switch row {
        case .enabled: toggle(L("Auto-Refresh"), settings.isEnabled, #selector(enabledChanged(_:)))
        case .timing:
            link(L("Refresh Timing"), settings.timingLabel)
        case .scope:
            let apps = environment.store.installedApps
            let excluded = settings.excludedSet
            let count = apps.filter { !excluded.contains($0.id) }.count
            link(L("Apps to Refresh"), apps.isEmpty ? L("All Apps") :
                (count == apps.count ? L("All (%lld)", count) : "\(count)/\(apps.count)"))
        case .guide: link(L("Shortcuts Automation"))
        case .advanced: link(L("Advanced Options"))
        case .history: link(L("View History"))
        case .wifi: toggle(L("Wi-Fi Only"), settings.wifiOnly, #selector(wifiOnlyChanged(_:)))
        case .charging: toggle(L("While Charging Only"), settings.chargingOnly, #selector(chargingOnlyChanged(_:)))
        case .retry: toggle(L("Auto-Retry When Ready"), settings.autoRetryOnFailure, #selector(autoRetryChanged(_:)))
        case .notifications: link(L("Auto-Refresh Alerts"), settings.notificationPolicy.localizedTitle)
        case .expiry: toggle(L("Expiry Reminders"), settings.expiryReminderEnabled, #selector(expiryChanged(_:)))
        case .threshold(let days):
            cfg.text = days == 0 ? L("Every Time") : L("Refresh when ≤ %lld day(s) left", days)
            cell.selectionStyle = .default
            if (settings.effectiveThresholdDays ?? 0) == days { cell.accessoryType = .checkmark }
        case .entry(let entry):
            cfg = UIListContentConfiguration.subtitleCell()
            cfg.text = DateFormatter.localizedString(from: entry.timestamp, dateStyle: .medium, timeStyle: .medium)
            cfg.secondaryTextProperties.numberOfLines = 0
            switch entry.status {
            case .deferredWaitingWiFi: cfg.secondaryText = L("Deferred until Wi-Fi is available")
            case .deferredWaitingCharger: cfg.secondaryText = L("Deferred until charging")
            case .deferredDeviceLocked: cfg.secondaryText = L("Deferred while locked")
            case .skippedFresh: cfg.secondaryText = L("No apps needed a refresh")
            case .failed:
                cfg.secondaryText = L("Refresh failed")
                if entry.refreshed > 0 { cfg.secondaryText = L("Refreshed %lld, failed %lld", entry.refreshed, entry.failed) }
                cfg.secondaryTextProperties.color = ArcaTheme.errorStatus
            case .succeeded:
                cfg.secondaryText = L("Refreshed %lld, skipped %lld", entry.refreshed, entry.skipped)
            }
        case .empty: cfg.text = L("No checks yet")
        default: break
        }
        cell.contentConfiguration = cfg
        return cell
    }

    private func statusCell(for indexPath: IndexPath, row: Row) -> UITableViewCell {
        let cell = tableView.dequeueReusableCell(withIdentifier: "AutoRefreshRow", for: indexPath)
        cell.backgroundColor = ArcaTheme.groupedSurfaceBackground
        cell.accessoryType = .none
        cell.accessoryView = nil

        if case .lastRun = row {
            cell.selectionStyle = .none
            var cfg = UIListContentConfiguration.valueCell()
            cfg.text = L("Last Run")
            cfg.textProperties.color = ArcaTheme.primaryText
            if let run = manager.lastRun {
                cfg.secondaryText = Self.relativeFormatter.localizedString(for: run.timestamp, relativeTo: Date())
                switch run.status {
                case .succeeded:
                    cfg.image = UIImage(systemName: "checkmark.circle.fill")
                    cfg.imageProperties.tintColor = ArcaTheme.successStatus
                case .skippedFresh:
                    cfg.image = UIImage(systemName: "clock.badge.checkmark")
                    cfg.imageProperties.tintColor = ArcaTheme.accent
                case .deferredWaitingWiFi, .deferredWaitingCharger, .deferredDeviceLocked:
                    cfg.image = UIImage(systemName: "wifi.exclamationmark")
                    cfg.imageProperties.tintColor = ArcaTheme.warningStatus
                case .failed:
                    cfg.image = UIImage(systemName: "exclamationmark.circle.fill")
                    cfg.imageProperties.tintColor = ArcaTheme.errorStatus
                }
            } else {
                cfg.secondaryText = L("Never")
                cfg.image = UIImage(systemName: "clock")
                cfg.imageProperties.tintColor = ArcaTheme.secondaryText
            }
            cfg.secondaryTextProperties.color = ArcaTheme.secondaryText
            cell.contentConfiguration = cfg
            return cell
        }

        if case .forecast = row {
            cell.selectionStyle = .none
            var cfg = UIListContentConfiguration.valueCell()
            cfg.text = L("Current Status")
            cfg.textProperties.color = ArcaTheme.primaryText
            let apps = environment.store.installedApps
            if !manager.settings.isEnabled {
                cfg.secondaryText = L("Off")
            } else if manager.pendingRetry {
                cfg.secondaryText = L("Retry Pending")
                cfg.secondaryTextProperties.color = ArcaTheme.warningStatus
            } else if apps.isEmpty {
                cfg.secondaryText = L("No Apps")
                cfg.secondaryTextProperties.color = ArcaTheme.secondaryText
            } else {
                let due = manager.dueAppCount(in: apps)
                if due > 0 {
                    cfg.secondaryText = L("%lld app(s) due", due)
                    cfg.secondaryTextProperties.color = ArcaTheme.accent
                } else if let shortest = manager.shortestRemainingApp(in: apps) {
                    cfg.secondaryText = L("Shortest: %lldd left", shortest.days)
                    cfg.secondaryTextProperties.color = ArcaTheme.successStatus
                } else {
                    cfg.secondaryText = L("Up to Date")
                    cfg.secondaryTextProperties.color = ArcaTheme.successStatus
                }
            }
            cell.contentConfiguration = cfg
            return cell
        }

        // Row 2: Test Auto-Refresh Now
        cell.selectionStyle = manager.isRunning ? .none : .default
        var cfg = UIListContentConfiguration.cell()
        cfg.text = manager.isRunning ? L("Running Auto-Refresh…") : L("Test Auto-Refresh Now")
        cfg.textProperties.color = ArcaTheme.accent
        cfg.textProperties.font = ArcaTheme.font(for: .body, weight: .medium)
        cfg.image = UIImage(systemName: "play.circle.fill")
        cfg.imageProperties.tintColor = ArcaTheme.accent
        cell.contentConfiguration = cfg
        if manager.isRunning {
            let spinner = UIActivityIndicatorView(style: .medium)
            spinner.color = ArcaTheme.accent
            spinner.startAnimating()
            cell.accessoryView = spinner
        }
        return cell
    }

    private func guideCell(for indexPath: IndexPath) -> UITableViewCell {
        if indexPath.row == 3 {
            let cell = tableView.dequeueReusableCell(withIdentifier: "AutoRefreshRow", for: indexPath)
            cell.backgroundColor = ArcaTheme.groupedSurfaceBackground
            cell.selectionStyle = .default
            cell.accessoryType = .disclosureIndicator
            cell.accessoryView = nil
            var cfg = UIListContentConfiguration.cell()
            cfg.text = L("Open Shortcuts App")
            cfg.textProperties.color = ArcaTheme.accent
            cfg.textProperties.font = ArcaTheme.font(for: .body, weight: .medium)
            cfg.image = UIImage(systemName: "arrow.up.forward.app")
            cfg.imageProperties.tintColor = ArcaTheme.accent
            cell.contentConfiguration = cfg
            return cell
        }

        let cell = tableView.dequeueReusableCell(withIdentifier: AutoRefreshGuideStepCell.reuseID, for: indexPath) as! AutoRefreshGuideStepCell
        let steps: [(String, String, String)] = [
            (
                "1",
                L("Choose a daily time"),
                L("In Shortcuts, open Automation and choose Time of Day. Select Daily and Run Immediately.")
            ),
            (
                "2",
                L("Ensure Loopback VPN Is Active"),
                L("Add your loopback VPN action (LocalDevVPN, StosVPN, Surge, or Clash Mi) first if it is not always running in the background.")
            ),
            (
                "3",
                L("Add \"Refresh All Apps\""),
                L("Choose Auto-Refresh Rules. Arca checks expiry and app selection, so no extra filters are needed.")
            ),
        ]
        let step = steps[indexPath.row]
        cell.configure(number: step.0, title: step.1, detail: step.2)
        return cell
    }

    // MARK: - UITableViewDelegate

    override func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        let destination: UIViewController
        switch groups[indexPath.section][indexPath.row] {
        case .test:
            guard !manager.isRunning else { return }
            ArcaTheme.mediumImpactHaptic()
            Task { @MainActor in
                _ = await self.manager.runAutoRefresh(trigger: .manualTest, forceAll: false)
            }
            return
        case .threshold(let days):
            ArcaTheme.selectionHaptic()
            manager.updateSettings {
                $0.frequency = days == 0 ? .always : .custom
                if days > 0 { $0.customThresholdDays = days }
            }
            navigationController?.popViewController(animated: !UIAccessibility.isReduceMotionEnabled)
            return
        case .scope: destination = AutoRefreshAppScopeViewController(environment: environment)
        case .timing: destination = AutoRefreshSettingsViewController(environment: environment, page: .timing)
        case .advanced: destination = AutoRefreshSettingsViewController(environment: environment, page: .advanced)
        case .guide: destination = AutoRefreshSettingsViewController(environment: environment, page: .guide)
        case .history: destination = Self.runHistoryScreen(environment: environment)
        case .notifications: destination = NotificationsSettingsViewController(environment: environment)
        case .openShortcuts:
            if let url = URL(string: "shortcuts://") { UIApplication.shared.open(url) }
            return
        default: return
        }
        destination.hidesBottomBarWhenPushed = true
        navigationController?.pushViewController(destination, animated: !UIAccessibility.isReduceMotionEnabled)
    }

    @objc private func enabledChanged(_ sender: UISwitch) {
        manager.updateSettings { $0.isEnabled = sender.isOn }
    }

    @objc private func expiryChanged(_ sender: UISwitch) {
        manager.updateSettings { $0.expiryReminderEnabled = sender.isOn }
        if sender.isOn {
            manager.requestNotificationPermissionIfNeeded { [weak self] _ in
                guard let self else { return }
                self.manager.rescheduleExpiryReminders(for: self.environment.store.installedApps)
            }
        } else {
            manager.rescheduleExpiryReminders(for: environment.store.installedApps)
        }
    }

    @objc private func wifiOnlyChanged(_ sender: UISwitch) {
        ArcaTheme.selectionHaptic()
        manager.updateSettings { $0.wifiOnly = sender.isOn }
    }

    @objc private func chargingOnlyChanged(_ sender: UISwitch) {
        ArcaTheme.selectionHaptic()
        manager.updateSettings { $0.chargingOnly = sender.isOn }
    }

    @objc private func autoRetryChanged(_ sender: UISwitch) {
        ArcaTheme.selectionHaptic()
        manager.updateSettings { $0.autoRetryOnFailure = sender.isOn }
    }
}

// MARK: - Per-App Auto-Refresh Scope Picker

@MainActor
private final class AutoRefreshAppScopeViewController: UITableViewController {
    private let environment: ArcaEnvironment
    private let manager = ArcaAutoRefreshManager.shared
    private var observerID: UUID?

    init(environment: ArcaEnvironment) {
        self.environment = environment
        super.init(style: .insetGrouped)
    }

    required init?(coder: NSCoder) {
        fatalError("Programmatic UIKit only")
    }

    deinit {
        if let id = observerID {
            let mgr = manager
            Task { @MainActor in mgr.removeObserver(id) }
        }
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        title = L("Apps to Refresh")
        navigationItem.largeTitleDisplayMode = .never
        view.backgroundColor = ArcaTheme.canvasBackground
        tableView.backgroundColor = ArcaTheme.canvasBackground
        tableView.separatorColor = ArcaTheme.separator
        tableView.register(UITableViewCell.self, forCellReuseIdentifier: "ScopeRow")

        navigationItem.rightBarButtonItem = UIBarButtonItem(
            title: L("Select All"),
            style: .plain,
            target: self,
            action: #selector(selectAllTapped)
        )
        navigationItem.rightBarButtonItem?.tintColor = ArcaTheme.accent

        observerID = manager.addObserver { [weak self] in
            self?.tableView.reloadData()
        }
    }

    @objc private func selectAllTapped() {
        ArcaTheme.selectionHaptic()
        manager.includeAllApps()
    }

    override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        max(environment.store.installedApps.count, 1)
    }

    override func tableView(_ tableView: UITableView, titleForFooterInSection section: Int) -> String? {
        L("Newly installed apps are included automatically.")
    }

    override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = tableView.dequeueReusableCell(withIdentifier: "ScopeRow", for: indexPath)
        cell.backgroundColor = ArcaTheme.groupedSurfaceBackground
        cell.tintColor = ArcaTheme.accent

        let apps = environment.store.installedApps
        if apps.isEmpty {
            cell.selectionStyle = .none
            cell.accessoryType = .none
            var cfg = UIListContentConfiguration.cell()
            cfg.text = L("No Installed Apps")
            cfg.textProperties.color = ArcaTheme.secondaryText
            cell.contentConfiguration = cfg
            return cell
        }

        let app = apps[indexPath.row]
        let isIncluded = !manager.settings.excludedSet.contains(app.id)
        cell.selectionStyle = .default
        cell.accessoryType = isIncluded ? .checkmark : .none

        var cfg = UIListContentConfiguration.subtitleCell()
        cfg.text = app.name
        cfg.textProperties.color = ArcaTheme.primaryText
        cfg.secondaryText = app.validityStatus().detailText
        cfg.secondaryTextProperties.color = ArcaTheme.secondaryText
        cfg.image = ArcaTheme.resolveAppIcon(app.icon, size: 32)
        cfg.imageProperties.maximumSize = CGSize(width: 32, height: 32)
        cfg.imageProperties.cornerRadius = 7
        cell.contentConfiguration = cfg
        return cell
    }

    override func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        let apps = environment.store.installedApps
        guard apps.indices.contains(indexPath.row) else { return }
        ArcaTheme.selectionHaptic()
        manager.toggleAppIncluded(bundleID: apps[indexPath.row].id)
    }
}

// MARK: - Numbered Step Guide Cell (Graphite & Glacier Blue)

@MainActor
private final class AutoRefreshGuideStepCell: UITableViewCell {
    static let reuseID = "AutoRefreshGuideStepCell"

    private let badgeView = UIView()
    private let badgeLabel = ArcaTheme.label(style: .subheadline, weight: .bold, color: ArcaTheme.accent, lines: 1)
    private let titleLabel = ArcaTheme.label(style: .body, weight: .semibold, color: ArcaTheme.primaryText, lines: 0)
    private let detailLabel = ArcaTheme.label(style: .footnote, color: ArcaTheme.secondaryText, lines: 0)

    override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
        super.init(style: style, reuseIdentifier: reuseIdentifier)
        selectionStyle = .none
        backgroundColor = ArcaTheme.groupedSurfaceBackground

        badgeView.translatesAutoresizingMaskIntoConstraints = false
        badgeView.backgroundColor = ArcaTheme.accentTintFill
        badgeView.layer.cornerRadius = 15
        badgeView.layer.borderWidth = 1.2
        badgeView.layer.borderColor = ArcaTheme.accent.withAlphaComponent(0.5).cgColor

        badgeLabel.translatesAutoresizingMaskIntoConstraints = false
        badgeLabel.textAlignment = .center
        badgeView.addSubview(badgeLabel)

        let textStack = UIStackView(arrangedSubviews: [titleLabel, detailLabel])
        textStack.translatesAutoresizingMaskIntoConstraints = false
        textStack.axis = .vertical
        textStack.spacing = 4

        contentView.addSubview(badgeView)
        contentView.addSubview(textStack)

        NSLayoutConstraint.activate([
            badgeView.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: 16),
            badgeView.topAnchor.constraint(equalTo: contentView.topAnchor, constant: 14),
            badgeView.widthAnchor.constraint(equalToConstant: 30),
            badgeView.heightAnchor.constraint(equalToConstant: 30),

            badgeLabel.centerXAnchor.constraint(equalTo: badgeView.centerXAnchor),
            badgeLabel.centerYAnchor.constraint(equalTo: badgeView.centerYAnchor),

            textStack.leadingAnchor.constraint(equalTo: badgeView.trailingAnchor, constant: 14),
            textStack.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -16),
            textStack.topAnchor.constraint(equalTo: contentView.topAnchor, constant: 13),
            textStack.bottomAnchor.constraint(equalTo: contentView.bottomAnchor, constant: -13),
        ])
    }

    required init?(coder: NSCoder) {
        fatalError("Programmatic UIKit only")
    }

    func configure(number: String, title: String, detail: String) {
        badgeLabel.text = number
        titleLabel.text = title
        detailLabel.text = detail
    }
}
