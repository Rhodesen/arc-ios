import UIKit
import UserNotifications

/// Dedicated Notifications management screen (distinct from Auto-Refresh).
/// - System permission status & on-demand authorization (never prompts unasked).
/// - Real local expiry reminders (`UNCalendarNotificationTrigger`) scheduled from each app's
///   actual `.mobileprovision` expiration timestamp (2 days / 1 day / 6 hours before expiry).
/// - Auto-Refresh result notification policy (Failures & Expiring / Every Run / Off).
@MainActor
final class NotificationsSettingsViewController: UITableViewController {

    private let environment: ArcaEnvironment
    private let manager = ArcaAutoRefreshManager.shared
    private var envObserverID: UUID?
    private var managerObserverID: UUID?

    private enum Section: Int, CaseIterable {
        case permission
        case expiryReminders
        case autoRefreshAlerts
    }

    private let leadHourOptions: [(hours: Int, titleKey: String)] = [
        (48, "2 Days Before"),
        (24, "1 Day Before"),
        (6, "6 Hours Before"),
    ]

    init(environment: ArcaEnvironment) {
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
        title = L("Notifications")
        navigationItem.largeTitleDisplayMode = .never

        view.backgroundColor = ArcaTheme.canvasBackground
        tableView.backgroundColor = ArcaTheme.canvasBackground
        tableView.separatorColor = ArcaTheme.separator
        tableView.sectionHeaderTopPadding = 10
        tableView.register(UITableViewCell.self, forCellReuseIdentifier: "NotifRow")
        tableView.register(UITableViewCell.self, forCellReuseIdentifier: "NotifSwitch")

        manager.refreshNotificationAuthorizationStatus()
        if manager.settings.expiryReminderEnabled {
            manager.rescheduleExpiryReminders(for: environment.store.installedApps)
        }

        envObserverID = environment.addObserver { [weak self] in
            self?.reloadTableSafelyAfterTransition()
        }
        managerObserverID = manager.addObserver { [weak self] in
            self?.reloadTableSafelyAfterTransition()
        }
    }

    // MARK: - UITableViewDataSource

    override func numberOfSections(in tableView: UITableView) -> Int {
        Section.allCases.count
    }

    override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        guard let sec = Section(rawValue: section) else { return 0 }
        switch sec {
        case .permission:
            return (manager.notificationAuthStatus == .authorized || manager.notificationAuthStatus == .provisional) ? 1 : 2
        case .expiryReminders:
            return manager.settings.expiryReminderEnabled ? (1 + leadHourOptions.count) : 1
        case .autoRefreshAlerts:
            return ArcaAutoRefreshNotificationPolicy.allCases.count
        }
    }

    override func tableView(_ tableView: UITableView, titleForHeaderInSection section: Int) -> String? {
        guard let sec = Section(rawValue: section) else { return nil }
        switch sec {
        case .permission: return L("Permission")
        case .expiryReminders: return L("Expiry Reminders")
        case .autoRefreshAlerts: return L("Auto-Refresh Alerts")
        }
    }

    override func tableView(_ tableView: UITableView, titleForFooterInSection section: Int) -> String? {
        guard let sec = Section(rawValue: section) else { return nil }
        switch sec {
        case .permission:
            return nil
        case .expiryReminders:
            if manager.settings.expiryReminderEnabled {
                let count = manager.scheduledExpiryReminderCount
                return count > 0
                    ? L("Scheduled local reminders for %lld app(s) based on real provisioning profile expiry.", count)
                    : L("Reminders will be scheduled automatically once installed apps with valid expiration dates are detected.")
            }
            return L("Schedules local reminders before your sideloaded apps expire. Uses zero background battery.")
        case .autoRefreshAlerts:
            return L("\"Failures & Expiring Only\" stays completely silent during normal renewals and alerts you immediately if an error occurs or an app has ≤ 2 days left.")
        }
    }

    override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        guard let sec = Section(rawValue: indexPath.section) else { return UITableViewCell() }
        let isSwitchRow = (sec == .expiryReminders && indexPath.row == 0)
        let cell = tableView.dequeueReusableCell(withIdentifier: isSwitchRow ? "NotifSwitch" : "NotifRow", for: indexPath)
        cell.backgroundColor = ArcaTheme.groupedSurfaceBackground
        cell.tintColor = ArcaTheme.accent
        if !isSwitchRow {
            cell.accessoryView = nil
        }
        cell.accessoryType = .none

        switch sec {
        case .permission:
            if indexPath.row == 0 {
                cell.selectionStyle = .none
                var cfg = UIListContentConfiguration.valueCell()
                cfg.text = L("System Notifications")
                cfg.textProperties.color = ArcaTheme.primaryText
                switch manager.notificationAuthStatus {
                case .authorized, .provisional, .ephemeral:
                    cfg.secondaryText = L("Allowed")
                    cfg.secondaryTextProperties.color = ArcaTheme.successStatus
                case .denied:
                    cfg.secondaryText = L("System Disabled")
                    cfg.secondaryTextProperties.color = ArcaTheme.warningStatus
                case .notDetermined:
                    cfg.secondaryText = L("Not Requested")
                    cfg.secondaryTextProperties.color = ArcaTheme.secondaryText
                @unknown default:
                    cfg.secondaryText = L("Unknown")
                    cfg.secondaryTextProperties.color = ArcaTheme.secondaryText
                }
                cell.contentConfiguration = cfg
                return cell
            }
            cell.selectionStyle = .default
            cell.accessoryType = .disclosureIndicator
            var cfg = UIListContentConfiguration.cell()
            cfg.text = (manager.notificationAuthStatus == .denied)
                ? L("Open iOS Notification Settings")
                : L("Allow Notifications")
            cfg.textProperties.color = ArcaTheme.accent
            cfg.textProperties.font = ArcaTheme.font(for: .body, weight: .medium)
            cell.contentConfiguration = cfg
            return cell

        case .expiryReminders:
            if indexPath.row == 0 {
                cell.selectionStyle = .none
                var cfg = UIListContentConfiguration.cell()
                cfg.text = L("Remind Before Expiry")
                cfg.textProperties.color = ArcaTheme.primaryText
                cell.contentConfiguration = cfg
                let toggle = ArcaTheme.reusableSwitch(in: cell)
                toggle.isOn = manager.settings.expiryReminderEnabled
                toggle.addTarget(self, action: #selector(expiryReminderToggled(_:)), for: .valueChanged)
                return cell
            }
            let option = leadHourOptions[indexPath.row - 1]
            cell.selectionStyle = .default
            cell.accessoryType = (manager.settings.expiryReminderLeadHours == option.hours) ? .checkmark : .none
            var cfg = UIListContentConfiguration.cell()
            cfg.text = L(option.titleKey)
            cfg.textProperties.color = ArcaTheme.primaryText
            cell.contentConfiguration = cfg
            return cell

        case .autoRefreshAlerts:
            let policy = ArcaAutoRefreshNotificationPolicy.allCases[indexPath.row]
            cell.selectionStyle = .default
            cell.accessoryType = (manager.settings.notificationPolicy == policy) ? .checkmark : .none
            var cfg = UIListContentConfiguration.cell()
            cfg.text = policy.localizedTitle
            cfg.textProperties.color = ArcaTheme.primaryText
            cell.contentConfiguration = cfg
            return cell
        }
    }

    // MARK: - UITableViewDelegate

    override func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        guard let sec = Section(rawValue: indexPath.section) else { return }

        switch sec {
        case .permission:
            guard indexPath.row == 1 else { return }
            ArcaTheme.lightImpactHaptic()
            if manager.notificationAuthStatus == .denied {
                if let url = URL(string: UIApplication.openSettingsURLString) {
                    UIApplication.shared.open(url)
                }
            } else {
                manager.requestNotificationPermissionIfNeeded()
            }

        case .expiryReminders:
            guard indexPath.row > 0 else { return }
            let option = leadHourOptions[indexPath.row - 1]
            ArcaTheme.selectionHaptic()
            manager.updateSettings { $0.expiryReminderLeadHours = option.hours }
            manager.rescheduleExpiryReminders(for: environment.store.installedApps)

        case .autoRefreshAlerts:
            let policy = ArcaAutoRefreshNotificationPolicy.allCases[indexPath.row]
            ArcaTheme.selectionHaptic()
            manager.updateSettings { $0.notificationPolicy = policy }
            if policy != .off {
                manager.requestNotificationPermissionIfNeeded()
            }
        }
    }

    @objc private func expiryReminderToggled(_ sender: UISwitch) {
        ArcaTheme.selectionHaptic()
        let enabled = sender.isOn
        manager.updateSettings { $0.expiryReminderEnabled = enabled }
        if enabled {
            manager.requestNotificationPermissionIfNeeded { [weak self] _ in
                guard let self else { return }
                self.manager.rescheduleExpiryReminders(for: self.environment.store.installedApps)
            }
        } else {
            manager.rescheduleExpiryReminders(for: environment.store.installedApps)
        }
    }
}
