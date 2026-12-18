import UIKit
import UserNotifications

/// Native Graphite & Glacier Blue Auto-Refresh configuration screen.
/// - Live status & forecast card (Last Run + shortest expiry + Test Now button).
/// - Frequency presets (Every Time / Once a Day / Every 3 Days / Custom 1-6 days stepper).
/// - Per-App inclusion scope, Wi-Fi Only, Charging Only, Auto-Retry When Ready, and 3-tier Notifications.
/// - Clean numbered Shortcuts Automation setup guide (works with LocalDevVPN / StosVPN / Surge / Clash Mi).
@MainActor
final class AutoRefreshSettingsViewController: UITableViewController {

    private let environment: ArcaEnvironment
    private let manager = ArcaAutoRefreshManager.shared
    private var envObserverID: UUID?
    private var managerObserverID: UUID?

    private enum Section: Int, CaseIterable {
        case status
        case frequency
        case conditions
        case guide
    }

    private static let relativeFormatter: RelativeDateTimeFormatter = {
        let f = RelativeDateTimeFormatter()
        f.unitsStyle = .short
        return f
    }()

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
        title = L("Auto-Refresh")
        navigationItem.largeTitleDisplayMode = .never

        view.backgroundColor = ArcaTheme.canvasBackground
        tableView.backgroundColor = ArcaTheme.canvasBackground
        tableView.separatorColor = ArcaTheme.separator
        tableView.sectionHeaderTopPadding = 10
        tableView.register(UITableViewCell.self, forCellReuseIdentifier: "AutoRefreshRow")
        tableView.register(AutoRefreshGuideStepCell.self, forCellReuseIdentifier: AutoRefreshGuideStepCell.reuseID)

        manager.refreshNotificationAuthorizationStatus()

        envObserverID = environment.addObserver { [weak self] in
            self?.tableView.reloadData()
        }
        managerObserverID = manager.addObserver { [weak self] in
            self?.tableView.reloadData()
        }
    }

    // MARK: - UITableViewDataSource

    override func numberOfSections(in tableView: UITableView) -> Int {
        Section.allCases.count
    }

    override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        guard let sec = Section(rawValue: section) else { return 0 }
        switch sec {
        case .status:
            return 3
        case .frequency:
            let base = ArcaAutoRefreshFrequency.allCases.count
            return manager.settings.frequency == .custom ? base + 1 : base
        case .conditions:
            return 5
        case .guide:
            return 4
        }
    }

    override func tableView(_ tableView: UITableView, titleForHeaderInSection section: Int) -> String? {
        guard let sec = Section(rawValue: section) else { return nil }
        switch sec {
        case .status: return nil
        case .frequency: return L("Frequency")
        case .conditions: return L("Conditions & Retry")
        case .guide: return L("How to Set Up")
        }
    }

    override func tableView(_ tableView: UITableView, titleForFooterInSection section: Int) -> String? {
        guard let sec = Section(rawValue: section) else { return nil }
        switch sec {
        case .status:
            if manager.pendingRetry, let reason = manager.pendingRetryReason {
                return reason
            }
            return manager.lastRun?.summary

        case .frequency:
            let s = manager.settings
            if let days = s.effectiveThresholdDays {
                let cycle = max(1, 7 - days)
                return L("Apps with more than %lld days remaining are skipped. On a free 7-day Apple Account, this refreshes roughly every %lld day(s).", days, cycle)
            }
            return L("Refreshes all eligible apps every time the automation runs.")

        case .conditions:
            return L("If skipped due to Wi-Fi, battery, lock screen, or VPN, Arca keeps a pending retry and resumes automatically once conditions are met.")

        case .guide:
            return nil
        }
    }

    override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        guard let sec = Section(rawValue: indexPath.section) else { return UITableViewCell() }
        switch sec {
        case .status:
            return statusCell(for: indexPath)
        case .frequency:
            return frequencyCell(for: indexPath)
        case .conditions:
            return conditionCell(for: indexPath)
        case .guide:
            return guideCell(for: indexPath)
        }
    }

    // MARK: - Section 0: Live Status & Forecast

    private func statusCell(for indexPath: IndexPath) -> UITableViewCell {
        let cell = tableView.dequeueReusableCell(withIdentifier: "AutoRefreshRow", for: indexPath)
        cell.backgroundColor = ArcaTheme.groupedSurfaceBackground
        cell.accessoryType = .none
        cell.accessoryView = nil

        if indexPath.row == 0 {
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

        if indexPath.row == 1 {
            cell.selectionStyle = .none
            var cfg = UIListContentConfiguration.valueCell()
            cfg.text = L("Current Status")
            cfg.textProperties.color = ArcaTheme.primaryText
            let apps = environment.store.installedApps
            if manager.pendingRetry {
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

    // MARK: - Section 1: Frequency + Custom Stepper

    private func frequencyCell(for indexPath: IndexPath) -> UITableViewCell {
        let cell = tableView.dequeueReusableCell(withIdentifier: "AutoRefreshRow", for: indexPath)
        cell.backgroundColor = ArcaTheme.groupedSurfaceBackground
        cell.tintColor = ArcaTheme.accent
        cell.accessoryView = nil

        let freqs = ArcaAutoRefreshFrequency.allCases
        if indexPath.row < freqs.count {
            let freq = freqs[indexPath.row]
            cell.selectionStyle = .default
            cell.accessoryType = (manager.settings.frequency == freq) ? .checkmark : .none
            var cfg = UIListContentConfiguration.valueCell()
            cfg.text = freq.localizedTitle
            cfg.textProperties.color = ArcaTheme.primaryText
            switch freq {
            case .daily:
                cfg.secondaryText = L("≤ 6d")
            case .everyThreeDays:
                cfg.secondaryText = L("≤ 4d")
            case .custom:
                cfg.secondaryText = L("≤ %lldd", manager.settings.customThresholdDays)
            case .always:
                cfg.secondaryText = nil
            }
            cfg.secondaryTextProperties.color = ArcaTheme.secondaryText
            cell.contentConfiguration = cfg
            return cell
        }

        // Inline custom threshold stepper row
        cell.selectionStyle = .none
        cell.accessoryType = .none
        var cfg = UIListContentConfiguration.cell()
        cfg.text = L("Refresh when ≤ %lld day(s) left", manager.settings.customThresholdDays)
        cfg.textProperties.color = ArcaTheme.primaryText
        cell.contentConfiguration = cfg

        let stepper = UIStepper()
        stepper.minimumValue = 1
        stepper.maximumValue = 6
        stepper.stepValue = 1
        stepper.value = Double(manager.settings.customThresholdDays)
        stepper.addTarget(self, action: #selector(customDaysStepperChanged(_:)), for: .valueChanged)
        cell.accessoryView = stepper
        return cell
    }

    // MARK: - Section 2: Scope, Conditions, Retry & Notifications

    private func conditionCell(for indexPath: IndexPath) -> UITableViewCell {
        let cell = tableView.dequeueReusableCell(withIdentifier: "AutoRefreshRow", for: indexPath)
        cell.backgroundColor = ArcaTheme.groupedSurfaceBackground
        cell.accessoryView = nil
        cell.accessoryType = .none
        let s = manager.settings

        switch indexPath.row {
        case 0: // Apps to Refresh scope
            cell.selectionStyle = .default
            cell.accessoryType = .disclosureIndicator
            var cfg = UIListContentConfiguration.valueCell()
            cfg.text = L("Apps to Refresh")
            cfg.textProperties.color = ArcaTheme.primaryText
            let apps = environment.store.installedApps
            let excluded = s.excludedSet
            let includedCount = apps.filter { !excluded.contains($0.id) }.count
            if excluded.isEmpty {
                cfg.secondaryText = apps.isEmpty ? L("All Apps") : L("All (%lld)", apps.count)
            } else {
                cfg.secondaryText = "\(includedCount)/\(apps.count)"
            }
            cfg.secondaryTextProperties.color = ArcaTheme.secondaryText
            cell.contentConfiguration = cfg
            return cell

        case 1: // Wi-Fi Only
            cell.selectionStyle = .none
            var cfg = UIListContentConfiguration.cell()
            cfg.text = L("Wi-Fi Only")
            cfg.textProperties.color = ArcaTheme.primaryText
            cell.contentConfiguration = cfg
            let toggle = UISwitch()
            toggle.onTintColor = ArcaTheme.accent
            toggle.isOn = s.wifiOnly
            toggle.addTarget(self, action: #selector(wifiOnlyChanged(_:)), for: .valueChanged)
            cell.accessoryView = toggle
            return cell

        case 2: // Charging Only
            cell.selectionStyle = .none
            var cfg = UIListContentConfiguration.cell()
            cfg.text = L("While Charging Only")
            cfg.textProperties.color = ArcaTheme.primaryText
            cell.contentConfiguration = cfg
            let toggle = UISwitch()
            toggle.onTintColor = ArcaTheme.accent
            toggle.isOn = s.chargingOnly
            toggle.addTarget(self, action: #selector(chargingOnlyChanged(_:)), for: .valueChanged)
            cell.accessoryView = toggle
            return cell

        case 3: // Auto-Retry When Ready
            cell.selectionStyle = .none
            var cfg = UIListContentConfiguration.cell()
            cfg.text = L("Auto-Retry When Ready")
            cfg.textProperties.color = ArcaTheme.primaryText
            cell.contentConfiguration = cfg
            let toggle = UISwitch()
            toggle.onTintColor = ArcaTheme.accent
            toggle.isOn = s.autoRetryOnFailure
            toggle.addTarget(self, action: #selector(autoRetryChanged(_:)), for: .valueChanged)
            cell.accessoryView = toggle
            return cell

        default: // Notification Policy
            cell.selectionStyle = .default
            cell.accessoryType = .disclosureIndicator
            var cfg = UIListContentConfiguration.valueCell()
            cfg.text = L("Notifications")
            cfg.textProperties.color = ArcaTheme.primaryText
            if manager.notificationAuthStatus == .denied && s.notificationPolicy != .off {
                cfg.secondaryText = L("System Disabled")
                cfg.secondaryTextProperties.color = ArcaTheme.warningStatus
            } else {
                cfg.secondaryText = s.notificationPolicy.localizedTitle
                cfg.secondaryTextProperties.color = ArcaTheme.secondaryText
            }
            cell.contentConfiguration = cfg
            return cell
        }
    }

    // MARK: - Section 3: Clean Numbered Automation Setup Guide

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
                L("Add Personal Automations"),
                L("In Shortcuts → Automation, create triggers for Charger Connected (or Daily Time) and optionally Join Wi-Fi for instant retry, set to Run Immediately.")
            ),
            (
                "2",
                L("Ensure Loopback VPN Is Active"),
                L("Add your loopback VPN action (LocalDevVPN, StosVPN, Surge, or Clash Mi) first if it is not always running in the background.")
            ),
            (
                "3",
                L("Add \"Refresh All Apps\""),
                L("Add Arca's \"Refresh All Apps\" action using Auto-Refresh Rules. Valid apps skip instantly; deferred runs retry automatically on Wi-Fi or next trigger.")
            ),
        ]
        let step = steps[indexPath.row]
        cell.configure(number: step.0, title: step.1, detail: step.2)
        return cell
    }

    // MARK: - UITableViewDelegate

    override func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        guard let sec = Section(rawValue: indexPath.section) else { return }

        switch sec {
        case .status:
            if indexPath.row == 2, !manager.isRunning {
                ArcaTheme.mediumImpactHaptic()
                Task { @MainActor in
                    _ = await self.manager.runAutoRefresh(trigger: .manualTest, forceAll: false)
                }
            }

        case .frequency:
            let freqs = ArcaAutoRefreshFrequency.allCases
            guard indexPath.row < freqs.count else { return }
            ArcaTheme.selectionHaptic()
            manager.updateSettings {
                $0.isEnabled = true
                $0.frequency = freqs[indexPath.row]
            }

        case .conditions:
            if indexPath.row == 0 {
                let vc = AutoRefreshAppScopeViewController(environment: environment)
                vc.hidesBottomBarWhenPushed = true
                navigationController?.pushViewController(vc, animated: !UIAccessibility.isReduceMotionEnabled)
            } else if indexPath.row == 4 {
                let vc = AutoRefreshNotificationPolicyViewController()
                vc.hidesBottomBarWhenPushed = true
                navigationController?.pushViewController(vc, animated: !UIAccessibility.isReduceMotionEnabled)
            }

        case .guide:
            if indexPath.row == 3, let url = URL(string: "shortcuts://") {
                ArcaTheme.lightImpactHaptic()
                UIApplication.shared.open(url)
            }
        }
    }

    // MARK: - Control Targets

    @objc private func customDaysStepperChanged(_ sender: UIStepper) {
        ArcaTheme.selectionHaptic()
        let val = Int(sender.value.rounded())
        manager.updateSettings { $0.customThresholdDays = val }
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

// MARK: - Notification Policy Picker (On-Demand Permission)

@MainActor
private final class AutoRefreshNotificationPolicyViewController: UITableViewController {
    private let manager = ArcaAutoRefreshManager.shared
    private var observerID: UUID?

    init() {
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
        title = L("Notifications")
        navigationItem.largeTitleDisplayMode = .never
        view.backgroundColor = ArcaTheme.canvasBackground
        tableView.backgroundColor = ArcaTheme.canvasBackground
        tableView.separatorColor = ArcaTheme.separator
        tableView.register(UITableViewCell.self, forCellReuseIdentifier: "NotifRow")

        manager.refreshNotificationAuthorizationStatus()
        observerID = manager.addObserver { [weak self] in
            self?.tableView.reloadData()
        }
    }

    override func numberOfSections(in tableView: UITableView) -> Int {
        manager.notificationAuthStatus == .denied ? 2 : 1
    }

    override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        section == 0 ? ArcaAutoRefreshNotificationPolicy.allCases.count : 1
    }

    override func tableView(_ tableView: UITableView, titleForFooterInSection section: Int) -> String? {
        if section == 0 {
            return L("\"Failures & Expiring Only\" stays completely silent during normal renewals and alerts you immediately if an error occurs or an app has ≤ 2 days left.")
        }
        return L("Notifications for Arca are currently disabled in iOS Settings.")
    }

    override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = tableView.dequeueReusableCell(withIdentifier: "NotifRow", for: indexPath)
        cell.backgroundColor = ArcaTheme.groupedSurfaceBackground
        cell.tintColor = ArcaTheme.accent

        if indexPath.section == 1 {
            cell.selectionStyle = .default
            cell.accessoryType = .disclosureIndicator
            var cfg = UIListContentConfiguration.cell()
            cfg.text = L("Open iOS Notification Settings")
            cfg.textProperties.color = ArcaTheme.accent
            cell.contentConfiguration = cfg
            return cell
        }

        let policy = ArcaAutoRefreshNotificationPolicy.allCases[indexPath.row]
        cell.selectionStyle = .default
        cell.accessoryType = (manager.settings.notificationPolicy == policy) ? .checkmark : .none
        var cfg = UIListContentConfiguration.cell()
        cfg.text = policy.localizedTitle
        cfg.textProperties.color = ArcaTheme.primaryText
        cell.contentConfiguration = cfg
        return cell
    }

    override func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        if indexPath.section == 1 {
            if let url = URL(string: UIApplication.openSettingsURLString) {
                UIApplication.shared.open(url)
            }
            return
        }
        let policy = ArcaAutoRefreshNotificationPolicy.allCases[indexPath.row]
        ArcaTheme.selectionHaptic()
        manager.updateSettings { $0.notificationPolicy = policy }
        if policy != .off {
            manager.requestNotificationPermissionIfNeeded()
        }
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
