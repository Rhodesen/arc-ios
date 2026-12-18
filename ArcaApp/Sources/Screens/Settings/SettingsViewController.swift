import UIKit

/// Native Settings Sheet presented from the top-right account avatar on the Library screen.
/// Follows Apple first-party inset-grouped Settings ergonomics without a bottom search bar.
@MainActor
final class SettingsViewController: UITableViewController {

    private let environment: ArcaEnvironment
    private weak var coordinator: ArcaCoordinator?
    private var observerID: UUID?
    private var autoRefreshObserverID: UUID?
    private var rowGroups: [[RowSpec]] = []
    private var displayedAccount: AccountSnapshot = .signedOut
    private var needsUpdate = false

    private enum Section: Int, CaseIterable {
        case account
        case deviceAndSigning
        case preferences
        case securityAndOther

        var headerTitle: String? {
            switch self {
            case .account: return nil
            case .deviceAndSigning: return L("Device & Signing")
            case .preferences: return L("App Settings")
            case .securityAndOther: return L("Other")
            }
        }
    }

    private struct RowSpec {
        let title: String
        let detail: String?
        let symbol: String
        let iconColor: UIColor
        let action: () -> Void
    }

    init(environment: ArcaEnvironment, coordinator: ArcaCoordinator) {
        self.environment = environment
        self.coordinator = coordinator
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
        if let autoRefreshObserverID {
            Task { @MainActor in
                ArcaAutoRefreshManager.shared.removeObserver(autoRefreshObserverID)
            }
        }
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        title = L("Settings")
        navigationItem.largeTitleDisplayMode = .always
        if presentingViewController != nil {
            navigationItem.rightBarButtonItem = UIBarButtonItem(
                barButtonSystemItem: .close,
                target: self,
                action: #selector(closeTapped)
            )
        }

        view.backgroundColor = ArcaTheme.canvasBackground
        tableView.backgroundColor = ArcaTheme.canvasBackground
        tableView.separatorColor = ArcaTheme.separator
        tableView.separatorInsetReference = .fromAutomaticInsets
        tableView.sectionHeaderTopPadding = 10
        tableView.sectionFooterHeight = 6
        tableView.estimatedRowHeight = 56
        tableView.register(SettingsAccountCardCell.self, forCellReuseIdentifier: SettingsAccountCardCell.reuseID)
        tableView.register(UITableViewCell.self, forCellReuseIdentifier: "SettingsNativeRow")

        displayedAccount = environment.store.account
        rowGroups = Section.allCases.map { rows(for: $0) }
        observerID = environment.addObserver { [weak self] in
            self?.scheduleUpdate()
        }
        autoRefreshObserverID = ArcaAutoRefreshManager.shared.addObserver { [weak self] in
            self?.scheduleUpdate()
        }
    }

    // Coalesce progress notifications. Keep the table stable throughout a gesture.
    private func scheduleUpdate() {
        guard !needsUpdate else { return }
        needsUpdate = true
        flushAfterScroll()
    }

    private func flushAfterScroll() {
        guard needsUpdate else { return }
        DispatchQueue.main.async { [weak self] in
            guard let self, self.viewIfLoaded?.window != nil else { return }
            self.applyPendingUpdate()
        }
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        if let tc = transitionCoordinator {
            tc.animate(alongsideTransition: nil) { [weak self] _ in
                self?.applyPendingUpdate()
            }
        } else {
            applyPendingUpdate()
        }
    }

    override func scrollViewDidEndDragging(_ scrollView: UIScrollView, willDecelerate decelerate: Bool) {
        if !decelerate { flushAfterScroll() }
    }

    override func scrollViewDidEndDecelerating(_ scrollView: UIScrollView) {
        flushAfterScroll()
    }

    private func applyPendingUpdate() {
        guard needsUpdate, !tableView.isDragging, !tableView.isDecelerating else { return }
        needsUpdate = false
        let previous = rowGroups
        let previousAccount = displayedAccount
        displayedAccount = environment.store.account
        rowGroups = Section.allCases.map { rows(for: $0) }
        // Switching data providers can insert or remove the server row.
        guard previous.map(\.count) == rowGroups.map(\.count) else {
            tableView.reloadData()
            return
        }
        let changed = (tableView.indexPathsForVisibleRows ?? []).filter { path in
            if path.section == Section.account.rawValue { return previousAccount != displayedAccount }
            let old = previous[path.section][path.row]
            let new = rowGroups[path.section][path.row]
            return old.detail != new.detail || old.title != new.title
        }
        if !changed.isEmpty { tableView.reconfigureRows(at: changed) }
    }

    @objc private func closeTapped() {
        dismiss(animated: !UIAccessibility.isReduceMotionEnabled)
    }

    // MARK: - Section Rows

    private func rows(for section: Section) -> [RowSpec] {
        let store = environment.store
        switch section {
        case .account:
            return []

        case .deviceAndSigning:
            let quotaText: String
            if let used = store.appIDQuota.used, let limit = store.appIDQuota.limit {
                quotaText = "\(used)/\(limit)"
            } else if let used = store.appIDQuota.used {
                quotaText = "\(used)"
            } else {
                quotaText = L("Unavailable")
            }
            let certText = store.certificates.isEmpty ? L("Unavailable") : "\(store.certificates.count)"
            return [
                RowSpec(
                    title: L("Device Pairing"),
                    detail: store.deviceState.compactStatusText,
                    symbol: "iphone.gen3",
                    iconColor: .systemBlue,
                    action: { [weak self] in
                        guard let self else { return }
                        self.coordinator?.showDevicePairing(from: self.navigationController)
                    }
                ),
                RowSpec(
                    title: L("App IDs"),
                    detail: quotaText,
                    symbol: "app.badge.fill",
                    iconColor: .systemIndigo,
                    action: { [weak self] in
                        guard let self else { return }
                        self.coordinator?.showAppIDs(from: self.navigationController)
                    }
                ),
                RowSpec(
                    title: L("Certificates & Signing"),
                    detail: certText,
                    symbol: "checkmark.seal.fill",
                    iconColor: .systemOrange,
                    action: { [weak self] in
                        self?.pushCertificatesScreen()
                    }
                ),
                RowSpec(
                    title: L("Auto-Refresh"),
                    detail: ArcaAutoRefreshManager.shared.settingsBadgeText,
                    symbol: "arrow.triangle.2.circlepath",
                    iconColor: .systemGreen,
                    action: { [weak self] in
                        self?.pushAutoRefreshScreen()
                    }
                ),
            ]

        case .preferences:
            return [
                RowSpec(
                    title: L("General"),
                    detail: nil,
                    symbol: "gearshape.fill",
                    iconColor: .systemGray,
                    action: { [weak self] in
                        guard let self else { return }
                        self.pushUtility(GeneralSettingsViewController(environment: self.environment, coordinator: self.coordinator))
                    }
                ),
                RowSpec(
                    title: L("Appearance"),
                    detail: environment.appearancePreference.title,
                    symbol: "circle.lefthalf.filled",
                    iconColor: .systemPurple,
                    action: { [weak self] in
                        self?.pushAppearanceScreen()
                    }
                ),
                RowSpec(
                    title: L("Notifications"),
                    detail: ArcaAutoRefreshManager.shared.notificationsBadgeText,
                    symbol: "bell.fill",
                    iconColor: .systemRed,
                    action: { [weak self] in
                        self?.pushNotificationsScreen()
                    }
                ),
                RowSpec(
                    title: L("Plugins"),
                    detail: L("Coming Soon"),
                    symbol: "puzzlepiece.extension.fill",
                    iconColor: .systemTeal,
                    action: { [weak self] in
                        self?.pushInfoScreen(
                            title: L("Plugins"),
                            rows: [
                                (L("Plugin Support"), L("Coming in a future update")),
                                (L("Planned Formats"), "dylib / framework"),
                            ],
                            footer: L("Plugin injection will be added in a future release.")
                        )
                    }
                ),
            ]

        case .securityAndOther:
            return [
                RowSpec(
                    title: L("Diagnostics & Logs"),
                    detail: nil,
                    symbol: "waveform.path.ecg",
                    iconColor: .systemBlue,
                    action: { [weak self] in
                        guard let self else { return }
                        self.pushUtility(SettingsDiagnosticsViewController(environment: self.environment))
                    }
                ),
                RowSpec(
                    title: L("About Arca"),
                    detail: Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String,
                    symbol: "info.circle.fill",
                    iconColor: .systemGray,
                    action: { [weak self] in
                        self?.pushUtility(SettingsAboutViewController(style: .insetGrouped))
                    }
                ),
            ]
        }
    }

    // MARK: - Sub-Screens

    private func pushAppearanceScreen() {
        let vc = SettingsAppearanceViewController(environment: environment)
        vc.hidesBottomBarWhenPushed = true
        navigationController?.pushViewController(vc, animated: !UIAccessibility.isReduceMotionEnabled)
    }

    private func pushAutoRefreshScreen() {
        let vc = AutoRefreshSettingsViewController(environment: environment)
        vc.hidesBottomBarWhenPushed = true
        navigationController?.pushViewController(vc, animated: !UIAccessibility.isReduceMotionEnabled)
    }

    private func pushNotificationsScreen() {
        let vc = NotificationsSettingsViewController(environment: environment)
        vc.hidesBottomBarWhenPushed = true
        navigationController?.pushViewController(vc, animated: !UIAccessibility.isReduceMotionEnabled)
    }

    private func pushCertificatesScreen() {
        let vc = SettingsCertificatesViewController(environment: environment)
        vc.hidesBottomBarWhenPushed = true
        navigationController?.pushViewController(vc, animated: !UIAccessibility.isReduceMotionEnabled)
    }

    private func pushUtility(_ vc: UIViewController) {
        vc.hidesBottomBarWhenPushed = true
        navigationController?.pushViewController(vc, animated: !UIAccessibility.isReduceMotionEnabled)
    }

    private func pushInfoScreen(title: String, rows: [(String, String)], footer: String) {
        let vc = SettingsDetailInfoViewController(title: title, rows: rows, footer: footer)
        vc.hidesBottomBarWhenPushed = true
        navigationController?.pushViewController(vc, animated: !UIAccessibility.isReduceMotionEnabled)
    }

    // MARK: - UITableViewDataSource

    override func numberOfSections(in tableView: UITableView) -> Int {
        Section.allCases.count
    }

    override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        guard let sec = Section(rawValue: section) else { return 0 }
        if sec == .account { return 1 }
        return rowGroups[sec.rawValue].count
    }

    override func tableView(_ tableView: UITableView, titleForHeaderInSection section: Int) -> String? {
        Section(rawValue: section)?.headerTitle
    }

    override func tableView(_ tableView: UITableView, heightForFooterInSection section: Int) -> CGFloat {
        6
    }

    override func tableView(_ tableView: UITableView, viewForFooterInSection section: Int) -> UIView? {
        UIView()
    }

    override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        guard let sec = Section(rawValue: indexPath.section) else { return UITableViewCell() }
        if sec == .account {
            let cell = tableView.dequeueReusableCell(withIdentifier: SettingsAccountCardCell.reuseID, for: indexPath) as! SettingsAccountCardCell
            cell.configure(account: displayedAccount)
            return cell
        }

        let spec = rowGroups[sec.rawValue][indexPath.row]
        let cell = tableView.dequeueReusableCell(withIdentifier: "SettingsNativeRow", for: indexPath)
        var cfg = UIListContentConfiguration.valueCell()
        cfg.text = spec.title
        cfg.textProperties.color = ArcaTheme.primaryText
        cfg.textProperties.font = ArcaTheme.font(for: .body, weight: .regular)
        cfg.secondaryText = spec.detail
        cfg.secondaryTextProperties.color = ArcaTheme.secondaryText
        cfg.secondaryTextProperties.font = ArcaTheme.font(for: .subheadline, weight: .regular)

        cfg.image = Self.makeSettingsSquircleIcon(
            symbol: spec.symbol,
            color: spec.iconColor,
            traits: traitCollection
        )
        cfg.imageProperties.reservedLayoutSize = CGSize(width: 29, height: 29)
        cfg.imageToTextPadding = 14
        cfg.directionalLayoutMargins = NSDirectionalEdgeInsets(top: 12, leading: 16, bottom: 12, trailing: 12)

        cell.contentConfiguration = cfg
        var bg = cell.defaultBackgroundConfiguration()
        bg.backgroundColor = ArcaTheme.groupedSurfaceBackground
        cell.backgroundConfiguration = bg
        cell.accessoryType = .disclosureIndicator
        return cell
    }

    private static var iconCache: [String: UIImage] = [:]

    /// Apple iOS 26 first-party Settings squircle icon:
    /// crisp dynamic system color + subtle top specular glaze + continuous squircle geometry.
    private static func makeSettingsSquircleIcon(symbol: String, color: UIColor, traits: UITraitCollection) -> UIImage {
        let styleKey = traits.userInterfaceStyle == .dark ? "d" : "l"
        let resolved = color.resolvedColor(with: traits)
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        resolved.getRed(&r, green: &g, blue: &b, alpha: &a)
        let key = "\(symbol)-\(styleKey)-\(Int(r * 255))-\(Int(g * 255))-\(Int(b * 255))"
        if let cached = iconCache[key] { return cached }

        let size: CGFloat = 29
        let format = UIGraphicsImageRendererFormat()
        format.scale = max(traits.displayScale, 3.0)
        format.opaque = false
        let renderer = UIGraphicsImageRenderer(size: CGSize(width: size, height: size), format: format)
        let img = renderer.image { ctx in
            let rect = CGRect(origin: .zero, size: CGSize(width: size, height: size))
            let cgPath = CGPath(roundedRect: rect, cornerWidth: 7.5, cornerHeight: 7.5, transform: nil)
            ctx.cgContext.addPath(cgPath)
            ctx.cgContext.clip()

            resolved.setFill()
            ctx.fill(rect)

            // Whisper-light top-down glass sheen matching iOS 26 system Settings badges
            let sheenColors = [
                UIColor.white.withAlphaComponent(0.22).cgColor,
                UIColor.white.withAlphaComponent(0.0).cgColor,
                UIColor.black.withAlphaComponent(0.08).cgColor,
            ] as CFArray
            if let gradient = CGGradient(
                colorsSpace: CGColorSpaceCreateDeviceRGB(),
                colors: sheenColors,
                locations: [0.0, 0.55, 1.0]
            ) {
                ctx.cgContext.drawLinearGradient(
                    gradient,
                    start: CGPoint(x: size / 2, y: 0),
                    end: CGPoint(x: size / 2, y: size),
                    options: []
                )
            }

            let symCfg = UIImage.SymbolConfiguration(pointSize: 14, weight: .semibold)
            if let sym = UIImage(systemName: symbol, withConfiguration: symCfg)?
                .withTintColor(.white, renderingMode: .alwaysOriginal) {
                let s = sym.size
                sym.draw(at: CGPoint(x: (size - s.width) / 2, y: (size - s.height) / 2))
            }
        }.withRenderingMode(.alwaysOriginal)

        iconCache[key] = img
        return img
    }

    // MARK: - UITableViewDelegate

    override func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        guard let sec = Section(rawValue: indexPath.section) else { return }
        if sec == .account {
            coordinator?.showAccountLogin(from: navigationController)
            return
        }
        rowGroups[sec.rawValue][indexPath.row].action()
    }
}

// MARK: - Account Card Cell

@MainActor
private final class SettingsAccountCardCell: UITableViewCell {
    static let reuseID = "SettingsAccountCardCell"

    private let avatarContainer = UIView()
    private let avatarImageView = UIImageView()
    private let avatarInitialLabel = UILabel()
    private let titleLabel = ArcaTheme.label(style: .headline, weight: .semibold, color: ArcaTheme.primaryText, lines: 1)
    private let subtitleLabel = ArcaTheme.label(style: .subheadline, color: ArcaTheme.secondaryText, lines: 2)
    private let statusLabel = ArcaTheme.label(style: .caption1, color: ArcaTheme.tertiaryText, lines: 1)

    override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
        super.init(style: style, reuseIdentifier: reuseIdentifier)
        accessoryType = .disclosureIndicator
        var bg = defaultBackgroundConfiguration()
        bg.backgroundColor = ArcaTheme.groupedSurfaceBackground
        backgroundConfiguration = bg

        avatarContainer.translatesAutoresizingMaskIntoConstraints = false
        avatarContainer.layer.cornerRadius = 26
        avatarContainer.clipsToBounds = true

        avatarImageView.translatesAutoresizingMaskIntoConstraints = false
        avatarImageView.contentMode = .scaleAspectFit
        avatarImageView.tintColor = ArcaTheme.secondaryText

        avatarInitialLabel.translatesAutoresizingMaskIntoConstraints = false
        avatarInitialLabel.font = ArcaTheme.font(for: .title3, weight: .semibold)
        avatarInitialLabel.textAlignment = .center
        avatarInitialLabel.textColor = .white
        avatarInitialLabel.adjustsFontForContentSizeCategory = true

        avatarContainer.addSubview(avatarImageView)
        avatarContainer.addSubview(avatarInitialLabel)

        let textStack = UIStackView(arrangedSubviews: [titleLabel, subtitleLabel, statusLabel])
        textStack.translatesAutoresizingMaskIntoConstraints = false
        textStack.axis = .vertical
        textStack.spacing = 2

        contentView.addSubview(avatarContainer)
        contentView.addSubview(textStack)

        NSLayoutConstraint.activate([
            avatarContainer.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: 16),
            avatarContainer.centerYAnchor.constraint(equalTo: contentView.centerYAnchor),
            avatarContainer.widthAnchor.constraint(equalToConstant: 48),
            avatarContainer.heightAnchor.constraint(equalToConstant: 48),

            avatarImageView.centerXAnchor.constraint(equalTo: avatarContainer.centerXAnchor),
            avatarImageView.centerYAnchor.constraint(equalTo: avatarContainer.centerYAnchor),
            avatarImageView.widthAnchor.constraint(equalToConstant: 24),
            avatarImageView.heightAnchor.constraint(equalToConstant: 24),

            avatarInitialLabel.centerXAnchor.constraint(equalTo: avatarContainer.centerXAnchor),
            avatarInitialLabel.centerYAnchor.constraint(equalTo: avatarContainer.centerYAnchor),

            textStack.leadingAnchor.constraint(equalTo: avatarContainer.trailingAnchor, constant: 14),
            textStack.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -10),
            textStack.topAnchor.constraint(equalTo: contentView.topAnchor, constant: 14),
            textStack.bottomAnchor.constraint(equalTo: contentView.bottomAnchor, constant: -14),
        ])
    }

    required init?(coder: NSCoder) {
        fatalError("Programmatic UIKit only")
    }

    func configure(account: AccountSnapshot) {
        avatarContainer.layer.cornerRadius = 24
        titleLabel.numberOfLines = 1
        subtitleLabel.numberOfLines = 1
        statusLabel.isHidden = true

        if account.isSignedIn {
            avatarContainer.backgroundColor = ArcaTheme.accentTintFill
            avatarImageView.isHidden = true
            avatarInitialLabel.isHidden = false
            avatarInitialLabel.textColor = ArcaTheme.accent
            avatarInitialLabel.text = account.avatarMonogram ?? account.avatarInitial ?? "A"

            titleLabel.text = account.teamName ?? account.displayName ?? L("Apple Account")
            if let email = account.email, !email.isEmpty {
                subtitleLabel.text = email
            } else if let tid = account.teamID, !tid.isEmpty {
                subtitleLabel.text = "\(account.tier.shortLabel) · \(tid)"
            } else {
                subtitleLabel.text = account.tier.shortLabel
            }
        } else {
            avatarContainer.backgroundColor = ArcaTheme.subtleFill
            avatarInitialLabel.isHidden = true
            avatarImageView.isHidden = false
            avatarImageView.tintColor = ArcaTheme.secondaryText
            avatarImageView.image = UIImage(systemName: "person.fill")

            titleLabel.text = L("Sign In to Apple Account")
            subtitleLabel.text = L("Sign and refresh apps on this iPhone")
        }
    }
}

// MARK: - Appearance Picker

@MainActor
private final class SettingsAppearanceViewController: UITableViewController {
    private let environment: ArcaEnvironment

    init(environment: ArcaEnvironment) {
        self.environment = environment
        super.init(style: .insetGrouped)
    }

    required init?(coder: NSCoder) {
        fatalError("Programmatic UIKit only")
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        title = L("Appearance")
        navigationItem.largeTitleDisplayMode = .never
        view.backgroundColor = ArcaTheme.canvasBackground
        tableView.backgroundColor = ArcaTheme.canvasBackground
        tableView.register(UITableViewCell.self, forCellReuseIdentifier: "OptionCell")
    }

    override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        ArcaAppearancePreference.allCases.count
    }

    override func tableView(_ tableView: UITableView, titleForFooterInSection section: Int) -> String? {
        nil
    }

    override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = tableView.dequeueReusableCell(withIdentifier: "OptionCell", for: indexPath)
        let option = ArcaAppearancePreference.allCases[indexPath.row]
        var cfg = UIListContentConfiguration.cell()
        cfg.text = option.title
        cell.contentConfiguration = cfg
        cell.backgroundColor = ArcaTheme.groupedSurfaceBackground
        cell.tintColor = ArcaTheme.accent
        cell.accessoryType = (environment.appearancePreference == option) ? .checkmark : .none
        return cell
    }

    override func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        let option = ArcaAppearancePreference.allCases[indexPath.row]
        ArcaTheme.selectionHaptic()
        environment.setAppearance(option, in: view.window)
        tableView.reloadData()
    }
}

// MARK: - Professional Diagnostics & Real Runtime Logs Screen

@MainActor
private final class SettingsDiagnosticsViewController: UITableViewController {
    private let environment: ArcaEnvironment
    private var envObserverID: UUID?
    private var logObserverID: UUID?
    private var logs: [ArcaDiagnosticLogEntry] = []

    private static let timeFormatter: DateFormatter = {
        let df = DateFormatter()
        df.dateFormat = "HH:mm:ss"
        return df
    }()

    init(environment: ArcaEnvironment) {
        self.environment = environment
        super.init(style: .insetGrouped)
    }

    required init?(coder: NSCoder) {
        fatalError("Programmatic UIKit only")
    }

    deinit {
        if let envObserverID {
            let env = environment
            Task { @MainActor in env.removeObserver(envObserverID) }
        }
        if let logObserverID {
            Task { @MainActor in ArcaDiagnosticLogStore.shared.removeObserver(logObserverID) }
        }
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        title = L("Diagnostics & Logs")
        navigationItem.largeTitleDisplayMode = .never
        view.backgroundColor = ArcaTheme.canvasBackground
        tableView.backgroundColor = ArcaTheme.canvasBackground
        tableView.separatorColor = ArcaTheme.separator
        tableView.register(UITableViewCell.self, forCellReuseIdentifier: "DiagCell")

        navigationItem.rightBarButtonItem = UIBarButtonItem(
            image: UIImage(systemName: "square.and.arrow.up"),
            style: .plain,
            target: self,
            action: #selector(exportDiagnosticsTapped)
        )
        navigationItem.rightBarButtonItem?.accessibilityLabel = L("Export Diagnostics")

        logs = ArcaDiagnosticLogStore.shared.entries
        envObserverID = environment.addObserver { [weak self] in
            self?.reloadTableSafelyAfterTransition()
        }
        logObserverID = ArcaDiagnosticLogStore.shared.addObserver { [weak self] in
            guard let self else { return }
            self.logs = ArcaDiagnosticLogStore.shared.entries
            self.reloadTableSafelyAfterTransition()
        }
    }

    private enum Section: Int, CaseIterable {
        case health
        case actions
        case recentLogs
        case history
    }

    private var healthRows: [(title: String, detail: String, color: UIColor)] {
        let store = environment.store
        let deviceText = store.deviceState.compactStatusText
        let deviceColor: UIColor = store.deviceState.isConnected
            ? ArcaTheme.successStatus
            : (store.deviceState.hasSavedPairing ? ArcaTheme.warningStatus : ArcaTheme.secondaryText)

        guard let detail = environment.realEngine?.authDetail else {
            return [
                (L("Loopback Connection"), deviceText, deviceColor),
                (L("Apple Account"), store.account.isSignedIn ? (store.account.displayName ?? L("Signed In")) : L("Not Signed In"), store.account.isSignedIn ? ArcaTheme.successStatus : ArcaTheme.secondaryText),
            ]
        }

        let accountColor: UIColor = detail.hasSavedSession
            ? (detail.isVerifiedOnline ? ArcaTheme.successStatus : ArcaTheme.accent)
            : ArcaTheme.secondaryText
        let portalLower = detail.developerPortalLabel.lowercased()
        let portalColor: UIColor = {
            if !detail.hasSavedSession { return ArcaTheme.secondaryText }
            if portalLower.contains("online") || portalLower.contains("在线") || portalLower.contains("已验证") || portalLower.contains("cached") || portalLower.contains("已缓存") {
                return ArcaTheme.successStatus
            }
            if portalLower.contains("not checked") || portalLower.contains("未在线") {
                return ArcaTheme.warningStatus
            }
            return ArcaTheme.errorStatus
        }()
        let anisetteColor: UIColor = {
            let t = detail.anisetteLabel.lowercased()
            if t.contains("正常") || t.contains("ok") || t.contains("ms") || t.contains("在线") { return ArcaTheme.successStatus }
            if t.contains("失败") || t.contains("异常") || t.contains("离线") || t.contains("不可用") { return ArcaTheme.errorStatus }
            return ArcaTheme.secondaryText
        }()

        return [
            (L("Loopback Connection"), deviceText, deviceColor),
            (L("Apple Session"), detail.hasSavedSession ? (detail.isVerifiedOnline ? L("Verified Online") : L("Saved in Keychain")) : L("Not Signed In"), accountColor),
            (L("Developer Portal"), detail.developerPortalLabel, portalColor),
            (L("Anisette Service"), detail.anisetteLabel, anisetteColor),
        ]
    }

    override func numberOfSections(in tableView: UITableView) -> Int {
        Section.allCases.count
    }

    override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        switch Section(rawValue: section) {
        case .health: return healthRows.count
        case .actions: return environment.realEngine == nil ? 0 : 1
        case .recentLogs: return logs.isEmpty ? 1 : min(logs.count, 5) + 1
        case .history: return 1
        case nil: return 0
        }
    }

    override func tableView(_ tableView: UITableView, titleForHeaderInSection section: Int) -> String? {
        switch Section(rawValue: section) {
        case .health: return L("Service Health")
        case .actions: return nil
        case .recentLogs: return L("Runtime Logs")
        case .history: return L("Automation")
        case nil: return nil
        }
    }

    override func tableView(_ tableView: UITableView, titleForFooterInSection section: Int) -> String? {
        switch Section(rawValue: section) {
        case .actions:
            guard let engine = environment.realEngine else { return nil }
            let busy = engine.authDetail.isBusy || engine.authDetail.isProbingAnisette || engine.isRefreshingResources || engine.pairingDetail.isBusy
            return busy ? L("Running diagnostic checks…") : L("Checks local loopback, Anisette node, and Apple Developer Portal reachability without modifying certificates or apps.")
        case .recentLogs:
            return L("Logs stay on this iPhone and never include passwords, verification codes, tokens, or private keys.")
        default:
            return nil
        }
    }

    override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = tableView.dequeueReusableCell(withIdentifier: "DiagCell", for: indexPath)
        cell.backgroundColor = ArcaTheme.groupedSurfaceBackground
        cell.tintColor = ArcaTheme.accent
        cell.accessoryView = nil
        cell.accessoryType = .none
        cell.selectionStyle = .none

        switch Section(rawValue: indexPath.section) {
        case .health:
            let row = healthRows[indexPath.row]
            var cfg = UIListContentConfiguration.subtitleCell()
            let dotCfg = UIImage.SymbolConfiguration(pointSize: 9, weight: .bold)
            cfg.image = UIImage(systemName: "circle.fill", withConfiguration: dotCfg)
            cfg.imageProperties.tintColor = row.color
            cfg.imageProperties.reservedLayoutSize = CGSize(width: 16, height: 16)
            cfg.text = row.title
            cfg.textProperties.font = ArcaTheme.font(for: .body, weight: .medium)
            cfg.textProperties.color = ArcaTheme.primaryText
            cfg.secondaryText = row.detail
            cfg.secondaryTextProperties.font = ArcaTheme.font(for: .footnote)
            cfg.secondaryTextProperties.color = ArcaTheme.secondaryText
            cfg.secondaryTextProperties.numberOfLines = 0
            cell.contentConfiguration = cfg
            return cell

        case .actions:
            let engine = environment.realEngine
            let busy = (engine?.authDetail.isBusy == true)
                || (engine?.authDetail.isProbingAnisette == true)
                || (engine?.isRefreshingResources == true)
                || (engine?.pairingDetail.isBusy == true)
            var cfg = UIListContentConfiguration.cell()
            cfg.image = UIImage(systemName: "stethoscope")
            cfg.imageProperties.tintColor = busy ? ArcaTheme.secondaryText : ArcaTheme.accent
            cfg.text = busy ? L("Running Diagnostics…") : L("Run Full Diagnostics")
            cfg.textProperties.font = ArcaTheme.font(for: .body, weight: .medium)
            cfg.textProperties.color = busy ? ArcaTheme.secondaryText : ArcaTheme.accent
            if busy {
                let spinner = UIActivityIndicatorView(style: .medium)
                spinner.startAnimating()
                cell.accessoryView = spinner
            } else {
                cell.selectionStyle = .default
            }
            cell.contentConfiguration = cfg
            return cell

        case .recentLogs:
            if logs.isEmpty {
                var cfg = UIListContentConfiguration.cell()
                cfg.text = L("No runtime logs yet")
                cfg.textProperties.color = ArcaTheme.secondaryText
                cell.contentConfiguration = cfg
                return cell
            }
            let previewCount = min(logs.count, 5)
            if indexPath.row == previewCount {
                var cfg = UIListContentConfiguration.valueCell()
                cfg.text = L("View All Logs")
                cfg.textProperties.color = ArcaTheme.accent
                cfg.secondaryText = "\(logs.count)"
                cfg.secondaryTextProperties.color = ArcaTheme.secondaryText
                cell.accessoryType = .disclosureIndicator
                cell.selectionStyle = .default
                cell.contentConfiguration = cfg
                return cell
            }
            let entry = logs[indexPath.row]
            configureLogCell(cell, entry: entry)
            return cell

        case .history:
            var cfg = UIListContentConfiguration.cell()
            cfg.image = UIImage(systemName: "clock.arrow.circlepath")
            cfg.imageProperties.tintColor = ArcaTheme.accent
            cfg.text = L("Auto-Refresh History")
            cell.accessoryType = .disclosureIndicator
            cell.selectionStyle = .default
            cell.contentConfiguration = cfg
            return cell

        case nil:
            return cell
        }
    }

    private func configureLogCell(_ cell: UITableViewCell, entry: ArcaDiagnosticLogEntry) {
        var cfg = UIListContentConfiguration.subtitleCell()
        let timeStr = Self.timeFormatter.string(from: entry.timestamp)
        cfg.text = entry.message
        cfg.textProperties.font = ArcaTheme.font(for: .footnote, weight: .regular)
        cfg.textProperties.color = ArcaTheme.primaryText
        cfg.textProperties.numberOfLines = 2
        cfg.secondaryText = "\(timeStr) · \(entry.category.localizedTitle)"
        cfg.secondaryTextProperties.font = ArcaTheme.monospacedDigitFont(for: .caption2)
        cfg.secondaryTextProperties.color = ArcaTheme.secondaryText
        let dotCfg = UIImage.SymbolConfiguration(pointSize: 7, weight: .bold)
        cfg.image = UIImage(systemName: "circle.fill", withConfiguration: dotCfg)
        cfg.imageProperties.reservedLayoutSize = CGSize(width: 12, height: 12)
        switch entry.level {
        case .success: cfg.imageProperties.tintColor = ArcaTheme.successStatus
        case .warning: cfg.imageProperties.tintColor = ArcaTheme.warningStatus
        case .error: cfg.imageProperties.tintColor = ArcaTheme.errorStatus
        case .info: cfg.imageProperties.tintColor = ArcaTheme.accent
        }
        cell.contentConfiguration = cfg
    }

    override func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        switch Section(rawValue: indexPath.section) {
        case .actions:
            guard let engine = environment.realEngine else { return }
            ArcaTheme.lightImpactHaptic()
            engine.runFullDiagnostics()
        case .recentLogs:
            let previewCount = min(logs.count, 5)
            guard !logs.isEmpty, indexPath.row == previewCount else { return }
            let viewer = RuntimeLogsViewController(statusSummary: healthRows.map { ($0.title, $0.detail) })
            navigationController?.pushViewController(viewer, animated: !UIAccessibility.isReduceMotionEnabled)
        case .history:
            let vc = AutoRefreshSettingsViewController.runHistoryScreen(environment: environment)
            navigationController?.pushViewController(vc, animated: !UIAccessibility.isReduceMotionEnabled)
        default:
            break
        }
    }

    @objc private func exportDiagnosticsTapped() {
        let report = ArcaDiagnosticLogStore.shared.exportPlainText(
            statusSummary: healthRows.map { ($0.title, $0.detail) }
        )
        let activity = UIActivityViewController(activityItems: [report], applicationActivities: nil)
        if let pop = activity.popoverPresentationController {
            pop.barButtonItem = navigationItem.rightBarButtonItem
        }
        present(activity, animated: !UIAccessibility.isReduceMotionEnabled)
    }
}

// MARK: - Full Runtime Logs Viewer (Filter, Copy, Share, Clear)

@MainActor
private final class RuntimeLogsViewController: UITableViewController {
    private let statusSummary: [(String, String)]
    private var logObserverID: UUID?
    private var selectedCategory: ArcaDiagnosticCategory? = nil
    private var filteredEntries: [ArcaDiagnosticLogEntry] = []

    private static let timeFormatter: DateFormatter = {
        let df = DateFormatter()
        df.dateFormat = "MM-dd HH:mm:ss"
        return df
    }()

    init(statusSummary: [(String, String)]) {
        self.statusSummary = statusSummary
        super.init(style: .insetGrouped)
    }

    required init?(coder: NSCoder) { fatalError("Programmatic UIKit only") }

    deinit {
        if let logObserverID {
            Task { @MainActor in ArcaDiagnosticLogStore.shared.removeObserver(logObserverID) }
        }
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        title = L("Runtime Logs")
        navigationItem.largeTitleDisplayMode = .never
        view.backgroundColor = ArcaTheme.canvasBackground
        tableView.backgroundColor = ArcaTheme.canvasBackground
        tableView.separatorColor = ArcaTheme.separator
        tableView.register(UITableViewCell.self, forCellReuseIdentifier: "LogRow")

        let shareItem = UIBarButtonItem(
            image: UIImage(systemName: "square.and.arrow.up"),
            style: .plain,
            target: self,
            action: #selector(shareTapped)
        )
        let clearItem = UIBarButtonItem(
            image: UIImage(systemName: "trash"),
            style: .plain,
            target: self,
            action: #selector(clearTapped)
        )
        clearItem.tintColor = ArcaTheme.errorStatus
        navigationItem.rightBarButtonItems = [shareItem, clearItem]

        reloadLogs()
        logObserverID = ArcaDiagnosticLogStore.shared.addObserver { [weak self] in
            self?.reloadLogs()
        }
    }

    private func reloadLogs() {
        let all = ArcaDiagnosticLogStore.shared.entries
        if let cat = selectedCategory {
            filteredEntries = all.filter { $0.category == cat }
        } else {
            filteredEntries = all
        }
        tableView.reloadData()
    }

    @objc private func shareTapped() {
        let text = ArcaDiagnosticLogStore.shared.exportPlainText(statusSummary: statusSummary)
        let activity = UIActivityViewController(activityItems: [text], applicationActivities: nil)
        if let pop = activity.popoverPresentationController {
            pop.barButtonItem = navigationItem.rightBarButtonItems?.first
        }
        present(activity, animated: !UIAccessibility.isReduceMotionEnabled)
    }

    @objc private func clearTapped() {
        let alert = UIAlertController(
            title: L("Clear Runtime Logs?"),
            message: L("Removes local diagnostic logs stored on this iPhone."),
            preferredStyle: .alert
        )
        alert.addAction(UIAlertAction(title: L("Cancel"), style: .cancel))
        alert.addAction(UIAlertAction(title: L("Clear"), style: .destructive) { _ in
            ArcaDiagnosticLogStore.shared.clear()
        })
        present(alert, animated: !UIAccessibility.isReduceMotionEnabled)
    }

    override func numberOfSections(in tableView: UITableView) -> Int { 1 }

    override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        max(filteredEntries.count, 1)
    }

    override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = tableView.dequeueReusableCell(withIdentifier: "LogRow", for: indexPath)
        cell.backgroundColor = ArcaTheme.groupedSurfaceBackground
        cell.selectionStyle = .none
        if filteredEntries.isEmpty {
            var cfg = UIListContentConfiguration.cell()
            cfg.text = L("No runtime logs yet")
            cfg.textProperties.color = ArcaTheme.secondaryText
            cell.contentConfiguration = cfg
            return cell
        }
        let entry = filteredEntries[indexPath.row]
        var cfg = UIListContentConfiguration.subtitleCell()
        cfg.text = entry.message
        cfg.textProperties.font = ArcaTheme.font(for: .footnote)
        cfg.textProperties.color = ArcaTheme.primaryText
        cfg.textProperties.numberOfLines = 0
        cfg.secondaryText = "\(Self.timeFormatter.string(from: entry.timestamp)) · \(entry.category.localizedTitle)"
        cfg.secondaryTextProperties.font = ArcaTheme.monospacedDigitFont(for: .caption2)
        cfg.secondaryTextProperties.color = ArcaTheme.secondaryText
        let dotCfg = UIImage.SymbolConfiguration(pointSize: 7, weight: .bold)
        cfg.image = UIImage(systemName: "circle.fill", withConfiguration: dotCfg)
        cfg.imageProperties.reservedLayoutSize = CGSize(width: 12, height: 12)
        switch entry.level {
        case .success: cfg.imageProperties.tintColor = ArcaTheme.successStatus
        case .warning: cfg.imageProperties.tintColor = ArcaTheme.warningStatus
        case .error: cfg.imageProperties.tintColor = ArcaTheme.errorStatus
        case .info: cfg.imageProperties.tintColor = ArcaTheme.accent
        }
        cell.selectionStyle = .default
        cell.contentConfiguration = cfg
        return cell
    }

    override func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        guard !filteredEntries.isEmpty else { return }
        let e = filteredEntries[indexPath.row]
        UIPasteboard.general.string = "[\(Self.timeFormatter.string(from: e.timestamp))] [\(e.category.rawValue)] \(e.message)"
        ArcaTheme.lightImpactHaptic()
    }
}

// MARK: - Generic Honest Info Detail Screen

@MainActor
private final class SettingsDetailInfoViewController: UITableViewController {
    private let rows: [(String, String)]
    private let footerText: String

    init(title: String, rows: [(String, String)], footer: String) {
        self.rows = rows
        self.footerText = footer
        super.init(style: .insetGrouped)
        self.title = title
    }

    required init?(coder: NSCoder) {
        fatalError("Programmatic UIKit only")
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        navigationItem.largeTitleDisplayMode = .never
        view.backgroundColor = ArcaTheme.canvasBackground
        tableView.backgroundColor = ArcaTheme.canvasBackground
        tableView.register(UITableViewCell.self, forCellReuseIdentifier: "InfoCell")
    }

    override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        rows.count
    }

    override func tableView(_ tableView: UITableView, titleForFooterInSection section: Int) -> String? {
        footerText
    }

    override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = tableView.dequeueReusableCell(withIdentifier: "InfoCell", for: indexPath)
        let row = rows[indexPath.row]
        var cfg = UIListContentConfiguration.valueCell()
        cfg.secondaryTextProperties.numberOfLines = 0
        cfg.secondaryTextProperties.color = ArcaTheme.secondaryText
        cfg.text = row.0
        cfg.secondaryText = row.1
        cell.contentConfiguration = cfg
        cell.backgroundColor = ArcaTheme.groupedSurfaceBackground
        cell.selectionStyle = .none
        return cell
    }
}

// MARK: - Live Certificates Screen (P05 Read-Only + Local Private Key Verification)

@MainActor
private final class SettingsCertificatesViewController: UITableViewController {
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
        title = L("Certificates & Signing")
        navigationItem.largeTitleDisplayMode = .never
        view.backgroundColor = ArcaTheme.canvasBackground
        tableView.backgroundColor = ArcaTheme.canvasBackground
        tableView.separatorColor = ArcaTheme.separator
        tableView.register(UITableViewCell.self, forCellReuseIdentifier: "CertCell")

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
            guard let self else { return }
            if self.environment.realEngine?.isRefreshingResources == false {
                self.refreshControl?.endRefreshing()
            }
            self.tableView.reloadData()
        }

        if let engine = environment.realEngine,
           environment.store.account.isSignedIn,
           environment.store.certificates.isEmpty,
           !engine.isRefreshingResources {
            engine.refreshDeveloperResources()
        }
    }

    @objc private func refreshTriggered() {
        ArcaTheme.lightImpactHaptic()
        environment.realEngine?.refreshDeveloperResources()
    }

    override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        max(environment.store.certificates.count, 1)
    }

    override func tableView(_ tableView: UITableView, titleForFooterInSection section: Int) -> String? {
        environment.realEngine?.lastResourceError
    }

    override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = tableView.dequeueReusableCell(withIdentifier: "CertCell", for: indexPath)
        cell.backgroundColor = ArcaTheme.groupedSurfaceBackground
        cell.selectionStyle = .none

        let certs = environment.store.certificates
        if certs.isEmpty {
            var cfg = UIListContentConfiguration.cell()
            if environment.realEngine?.isRefreshingResources == true {
                cfg.text = L("Fetching developer certificates…")
            } else if environment.realEngine != nil && !environment.store.account.isSignedIn {
                cfg.text = L("Sign in to your Apple Account to view certificates")
            } else {
                cfg.text = L("No certificates found")
            }
            cfg.textProperties.color = ArcaTheme.secondaryText
            cell.contentConfiguration = cfg
            return cell
        }

        let cert = certs[indexPath.row]
        let keyNote = cert.hasLocalPrivateKey ? L("Local private key matched") : L("No local private key")
        let expiryNote = cert.remainingDays().map { L("%lld days left", $0) } ?? L("Expiry unknown")
        var cfg = UIListContentConfiguration.subtitleCell()
        cfg.text = cert.name
        cfg.textProperties.color = ArcaTheme.primaryText
        cfg.secondaryText = "\(keyNote) · \(expiryNote)"
        cfg.secondaryTextProperties.color = cert.hasLocalPrivateKey ? ArcaTheme.successStatus : ArcaTheme.secondaryText
        cell.contentConfiguration = cfg
        return cell
    }
}

// MARK: - About & Open Source Notices Screen

@MainActor
private final class SettingsAboutViewController: UITableViewController {
    private let notices = Bundle.main.url(forResource: "Notices", withExtension: "txt")
    private let identity = UIStackView()

    override func viewDidLoad() {
        super.viewDidLoad()
        title = L("About Arca")
        navigationItem.largeTitleDisplayMode = .never
        tableView.backgroundColor = ArcaTheme.canvasBackground
        tableView.separatorColor = ArcaTheme.separator
        tableView.register(UITableViewCell.self, forCellReuseIdentifier: "AboutCell")
        configureIdentity()
    }

    private func configureIdentity() {
        identity.axis = .vertical
        identity.alignment = .center
        identity.spacing = 6
        identity.isLayoutMarginsRelativeArrangement = true
        identity.directionalLayoutMargins = NSDirectionalEdgeInsets(top: 28, leading: 28, bottom: 8, trailing: 28)
        let info = Bundle.main.infoDictionary ?? [:]
        let icons = info["CFBundleIcons"] as? [String: Any]
        let primary = icons?["CFBundlePrimaryIcon"] as? [String: Any]
        if let name = (primary?["CFBundleIconFiles"] as? [String])?.last,
           let image = UIImage(named: name) {
            let icon = UIImageView(image: image)
            icon.layer.cornerCurve = .continuous
            icon.layer.cornerRadius = 18
            icon.clipsToBounds = true
            icon.isAccessibilityElement = false
            identity.addArrangedSubview(icon)
            NSLayoutConstraint.activate([
                icon.heightAnchor.constraint(equalToConstant: 80),
                icon.widthAnchor.constraint(equalTo: icon.heightAnchor),
            ])
            identity.setCustomSpacing(14, after: icon)
        }
        let name = ArcaTheme.label("Arca", style: .title1, weight: .bold)
        name.accessibilityTraits.insert(.header)
        identity.addArrangedSubview(name)
        if let version = info["CFBundleShortVersionString"] as? String {
            let build = (info["CFBundleVersion"] as? String).map { " (\($0))" } ?? ""
            let label = ArcaTheme.label(L("Version") + " " + version + build, style: .subheadline, color: ArcaTheme.secondaryText)
            label.textAlignment = .center
            identity.addArrangedSubview(label)
            identity.setCustomSpacing(16, after: label)
        }
        let summary = ArcaTheme.label(L("Manage, sign and refresh apps on your iPhone."), style: .body, color: ArcaTheme.secondaryText)
        summary.textAlignment = .center
        identity.addArrangedSubview(summary)
        sizeIdentity()
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        sizeIdentity()
    }

    private func sizeIdentity() {
        let width = tableView.bounds.width
        guard width > 0 else { return }
        let height = ceil(identity.systemLayoutSizeFitting(
            CGSize(width: width, height: UIView.layoutFittingCompressedSize.height),
            withHorizontalFittingPriority: .required,
            verticalFittingPriority: .fittingSizeLevel
        ).height)
        guard identity.frame.width != width || identity.frame.height != height else { return }
        identity.frame = CGRect(x: 0, y: 0, width: width, height: height)
        tableView.tableHeaderView = identity
    }

    override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        notices == nil ? 0 : 1
    }

    override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = tableView.dequeueReusableCell(withIdentifier: "AboutCell", for: indexPath)
        var cfg = UIListContentConfiguration.cell()
        cfg.text = L("Open Source Licenses")
        cfg.textProperties.color = ArcaTheme.primaryText
        cfg.image = UIImage(systemName: "doc.text")
        cfg.imageProperties.tintColor = ArcaTheme.accent
        cfg.imageProperties.reservedLayoutSize = CGSize(width: 24, height: 24)
        cell.contentConfiguration = cfg
        cell.backgroundColor = ArcaTheme.groupedSurfaceBackground
        cell.accessoryType = .disclosureIndicator
        return cell
    }

    override func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        guard let url = notices, let text = try? String(contentsOf: url, encoding: .utf8) else {
            let alert = UIAlertController(title: L("Could not open licenses."), message: nil, preferredStyle: .alert)
            alert.addAction(UIAlertAction(title: L("OK"), style: .default))
            present(alert, animated: true)
            return
        }
        navigationController?.pushViewController(NoticesTextViewController(text: text), animated: !UIAccessibility.isReduceMotionEnabled)
    }
}

@MainActor
private final class NoticesTextViewController: UIViewController {
    private let text: String

    init(text: String) {
        self.text = text
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) {
        fatalError("Programmatic UIKit only")
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        title = L("Open Source Licenses")
        navigationItem.largeTitleDisplayMode = .never
        view.backgroundColor = ArcaTheme.canvasBackground

        let textView = UITextView()
        textView.translatesAutoresizingMaskIntoConstraints = false
        textView.backgroundColor = ArcaTheme.canvasBackground
        textView.textColor = ArcaTheme.secondaryText
        textView.font = UIFont.preferredFont(forTextStyle: .footnote)
        textView.adjustsFontForContentSizeCategory = true
        textView.isEditable = false
        textView.text = text
        textView.textContainerInset = UIEdgeInsets(top: 16, left: 16, bottom: 24, right: 16)
        view.addSubview(textView)

        NSLayoutConstraint.activate([
            textView.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
            textView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            textView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            textView.bottomAnchor.constraint(equalTo: view.bottomAnchor),
        ])
    }
}
