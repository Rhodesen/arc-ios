import UIKit
import UserNotifications

@MainActor
final class AutoRefreshSettingsViewController: UITableViewController {

    private let environment: ArcaEnvironment
    private let manager = ArcaAutoRefreshManager.shared
    private var envObserverID: UUID?
    private var managerObserverID: UUID?

    private enum Page: Equatable {
        case main, timing, history
    }

    private enum Row {
        case timing, scope, wifi, retry, lastRun, test
        case threshold(Int), step(Int), openShortcuts, entry(ArcaRunSummary), empty
    }

    private let page: Page
    private var groups: [[Row]] {
        switch page {
        case .main:
            return [
                [.timing, .scope, .wifi, .retry],
                [.step(0), .step(1), .step(2), .openShortcuts],
                [.lastRun, .test],
            ]
        case .timing:
            return [(1...6).map { .threshold($0) }, [.threshold(0)]]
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
        case .history: title = L("Run History")
        }
        navigationItem.largeTitleDisplayMode = .never

        view.backgroundColor = ArcaTheme.canvasBackground
        tableView.backgroundColor = ArcaTheme.canvasBackground
        tableView.separatorColor = ArcaTheme.separator
        tableView.sectionHeaderTopPadding = 10
        tableView.estimatedRowHeight = 56
        tableView.register(UITableViewCell.self, forCellReuseIdentifier: "AutoRefreshRow")
        tableView.register(UITableViewCell.self, forCellReuseIdentifier: "AutoRefreshSwitch")
        tableView.register(AutoRefreshGuideStepCell.self, forCellReuseIdentifier: AutoRefreshGuideStepCell.reuseID)

        if page == .main {
            envObserverID = environment.addObserver { [weak self] in
                self?.scheduleReload()
            }
        }
        managerObserverID = manager.addObserver { [weak self] in
            self?.scheduleReload()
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

    override func numberOfSections(in tableView: UITableView) -> Int { groups.count }

    override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        groups[section].count
    }

    override func tableView(_ tableView: UITableView, titleForHeaderInSection section: Int) -> String? {
        switch (page, section) {
        case (.main, 0): return L("Refresh Rules")
        case (.main, 1): return L("Shortcuts Automation")
        case (.main, 2): return L("Run History")
        default: return nil
        }
    }

    override func tableView(_ tableView: UITableView, titleForFooterInSection section: Int) -> String? {
        switch (page, section) {
        case (.main, 0):
            return L("Shortcuts triggers the schedule; Arca applies these rules and retries deferred runs once Wi-Fi or unlock is ready.")
        case (.main, 1):
            return L("Optional triggers include joining Wi-Fi or connecting a charger. You only need one daily automation.")
        case (.main, 2):
            if manager.pendingRetry, let reason = manager.pendingRetryReason { return reason }
            return manager.lastRun?.summary
        case (.timing, 0): return L("Shortcuts decides when to check. Arca checks how many days are left.")
        case (.history, 0): return L("Up to 30 recent checks are kept on this iPhone.")
        default: return nil
        }
    }

    override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let row = groups[indexPath.section][indexPath.row]
        switch row {
        case .lastRun, .test: return statusCell(for: indexPath, row: row)
        case .step(let idx): return guideStepCell(for: indexPath, stepIndex: idx)
        case .openShortcuts: return openShortcutsCell(for: indexPath)
        default: break
        }
        let isSwitchRow: Bool
        switch row {
        case .wifi, .retry: isSwitchRow = true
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
        case .timing:
            link(L("Refresh Timing"), settings.timingLabel)
        case .scope:
            let apps = environment.store.installedApps
            let excluded = settings.excludedSet
            let count = apps.filter { !excluded.contains($0.id) }.count
            link(L("Apps to Refresh"), apps.isEmpty ? L("All Apps") :
                (count == apps.count ? L("All (%lld)", count) : "\(count)/\(apps.count)"))
        case .wifi: toggle(L("Wi-Fi Only"), settings.wifiOnly, #selector(wifiOnlyChanged(_:)))
        case .retry: toggle(L("Auto-Retry When Ready"), settings.autoRetryOnFailure, #selector(autoRetryChanged(_:)))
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
            cell.selectionStyle = .default
            cell.accessoryType = .disclosureIndicator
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

        // Test Auto-Refresh Now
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

    private func openShortcutsCell(for indexPath: IndexPath) -> UITableViewCell {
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

    private func guideStepCell(for indexPath: IndexPath, stepIndex: Int) -> UITableViewCell {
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
        let step = steps[stepIndex]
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
        case .lastRun: destination = Self.runHistoryScreen(environment: environment)
        case .openShortcuts:
            if let url = URL(string: "shortcuts://") { UIApplication.shared.open(url) }
            return
        default: return
        }
        navigationController?.pushViewController(destination, animated: !UIAccessibility.isReduceMotionEnabled)
    }

    @objc private func wifiOnlyChanged(_ sender: UISwitch) {
        ArcaTheme.selectionHaptic()
        manager.updateSettings { $0.wifiOnly = sender.isOn }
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
            self?.reloadTableSafelyAfterTransition()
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

        if #available(iOS 17.0, *) {
            registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (self: Self, _) in
                self.updateBorderColor()
            }
        }
    }

    private func updateBorderColor() {
        badgeView.layer.borderColor = ArcaTheme.accent.withAlphaComponent(0.5).cgColor
    }

    @available(iOS, deprecated: 17.0)
    override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        if #unavailable(iOS 17.0), previousTraitCollection?.userInterfaceStyle != traitCollection.userInterfaceStyle {
            updateBorderColor()
        }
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
