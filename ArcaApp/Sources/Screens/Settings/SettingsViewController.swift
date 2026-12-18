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

        var headerTitle: String? {
            switch self {
            case .account: return nil
            case .deviceAndSigning: return L("Device & Signing")
            case .preferences: return L("Preferences")
            }
        }
    }

    private struct RowSpec {
        let title: String
        let detail: String?
        let symbol: String
        let iconTopHex: Int
        let iconBottomHex: Int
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
        applyPendingUpdate()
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
            var deviceRows: [RowSpec] = [
                RowSpec(
                    title: L("Device Pairing"),
                    detail: store.deviceState.compactStatusText,
                    symbol: "iphone.gen3",
                    iconTopHex: 0x589AF2,
                    iconBottomHex: 0x3574D4,
                    action: { [weak self] in
                        guard let self else { return }
                        self.coordinator?.showDevicePairing(from: self.navigationController)
                    }
                ),
                RowSpec(
                    title: "App IDs",
                    detail: quotaText,
                    symbol: "app.badge.fill",
                    iconTopHex: 0x7678EC,
                    iconBottomHex: 0x5456CF,
                    action: { [weak self] in
                        guard let self else { return }
                        self.coordinator?.showAppIDs(from: self.navigationController)
                    }
                ),
                RowSpec(
                    title: L("Certificates & Signing"),
                    detail: certText,
                    symbol: "checkmark.seal.fill",
                    iconTopHex: 0xF2B94B,
                    iconBottomHex: 0xD99626,
                    action: { [weak self] in
                        self?.pushCertificatesScreen()
                    }
                ),
            ]
            if let engine = environment.realEngine {
                let anisetteDetail = engine.manualAnisetteServerName ?? L("Auto")
                deviceRows.append(
                    RowSpec(
                        title: L("Anisette Server"),
                        detail: anisetteDetail,
                        symbol: "server.rack",
                        iconTopHex: 0x4EC4A8,
                        iconBottomHex: 0x2F9B82,
                        action: { [weak self] in
                            guard let self else { return }
                            self.coordinator?.showAnisetteSettings(from: self.navigationController)
                        }
                    )
                )
            }
            deviceRows.append(
                RowSpec(
                    title: L("Plugins"),
                    detail: L("Coming Soon"),
                    symbol: "puzzlepiece.extension.fill",
                    iconTopHex: 0x4BB7C9,
                    iconBottomHex: 0x2F93A6,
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
                )
            )
            return deviceRows

        case .preferences:
            return [
                RowSpec(
                    title: L("General"),
                    detail: nil,
                    symbol: "gearshape.fill",
                    iconTopHex: 0x7E8794,
                    iconBottomHex: 0x5E6672,
                    action: { [weak self] in
                        self?.pushInfoScreen(
                            title: L("General"),
                            rows: [
                                (L("Language"), L("System")),
                                (L("Default Tab"), L("Library")),
                                (L("Background Tasks"), L("Coming Soon")),
                            ],
                            footer: L("Language follows iOS Settings automatically.")
                        )
                    }
                ),
                RowSpec(
                    title: L("Appearance"),
                    detail: environment.appearancePreference.title,
                    symbol: "circle.lefthalf.filled",
                    iconTopHex: 0x8574EB,
                    iconBottomHex: 0x6250D2,
                    action: { [weak self] in
                        self?.pushAppearanceScreen()
                    }
                ),
                RowSpec(
                    title: L("Notifications"),
                    detail: ArcaAutoRefreshManager.shared.notificationsBadgeText,
                    symbol: "bell.fill",
                    iconTopHex: 0xE67E66,
                    iconBottomHex: 0xCC5B43,
                    action: { [weak self] in
                        self?.pushNotificationsScreen()
                    }
                ),
                RowSpec(
                    title: L("Auto-Refresh"),
                    detail: ArcaAutoRefreshManager.shared.settingsBadgeText,
                    symbol: "arrow.triangle.2.circlepath",
                    iconTopHex: 0x69C95B,
                    iconBottomHex: 0x48A63B,
                    action: { [weak self] in
                        self?.pushAutoRefreshScreen()
                    }
                ),
                RowSpec(
                    title: L("About Arca"),
                    detail: Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String,
                    symbol: "info.circle.fill",
                    iconTopHex: 0x5BAAD9,
                    iconBottomHex: 0x3988B8,
                    action: { [weak self] in
                        self?.pushAboutScreen()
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

    private func pushAboutScreen() {
        let vc = SettingsAboutViewController(environment: environment)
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
            topHex: spec.iconTopHex,
            bottomHex: spec.iconBottomHex
        )
        cfg.imageProperties.reservedLayoutSize = CGSize(width: 30, height: 30)
        cfg.imageToTextPadding = 14
        cfg.directionalLayoutMargins = NSDirectionalEdgeInsets(top: 13, leading: 16, bottom: 13, trailing: 12)

        cell.contentConfiguration = cfg
        var bg = cell.defaultBackgroundConfiguration()
        bg.backgroundColor = ArcaTheme.groupedSurfaceBackground
        cell.backgroundConfiguration = bg
        cell.accessoryType = .disclosureIndicator
        return cell
    }

    private static var iconCache: [String: UIImage] = [:]

    private static func makeSettingsSquircleIcon(symbol: String, topHex: Int, bottomHex: Int) -> UIImage {
        let key = "\(symbol)-\(topHex)-\(bottomHex)"
        if let cached = iconCache[key] { return cached }

        let size: CGFloat = 30
        let renderer = UIGraphicsImageRenderer(size: CGSize(width: size, height: size))
        let img = renderer.image { ctx in
            let rect = CGRect(origin: .zero, size: CGSize(width: size, height: size))
            let path = UIBezierPath(roundedRect: rect, cornerRadius: 8.5)
            ctx.cgContext.addPath(path.cgPath)
            ctx.cgContext.clip()

            let colors = [
                ArcaTheme.colorFromHex(topHex).cgColor,
                ArcaTheme.colorFromHex(bottomHex).cgColor,
            ] as CFArray
            if let gradient = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: colors, locations: [0.0, 1.0]) {
                ctx.cgContext.drawLinearGradient(
                    gradient,
                    start: CGPoint(x: size / 2, y: 0),
                    end: CGPoint(x: size / 2, y: size),
                    options: []
                )
            }

            let symCfg = UIImage.SymbolConfiguration(pointSize: 15, weight: .semibold)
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

// MARK: - Diagnostics & Preview Mode Toggle

@MainActor
private final class SettingsDiagnosticsViewController: UITableViewController {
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
        title = L("Connection Diagnostics")
        navigationItem.largeTitleDisplayMode = .never
        view.backgroundColor = ArcaTheme.canvasBackground
        tableView.backgroundColor = ArcaTheme.canvasBackground
        tableView.register(UITableViewCell.self, forCellReuseIdentifier: "DiagCell")

        observerID = environment.addObserver { [weak self] in
            self?.tableView.reloadData()
        }
    }

    private var environmentRows: [(String, String)] {
        let bundle = Bundle.main
        return [
            (L("System Version"), UIDevice.current.systemVersion),
            (L("Bundle ID"), bundle.bundleIdentifier ?? L("Unavailable")),
            (L("Minimum iOS"), bundle.infoDictionary?["MinimumOSVersion"] as? String ?? L("Unavailable")),
            (L("Data Source"), environment.store.mode.displayLabel),
            (L("Liquid Glass Path"), glassRuntimeStatus()),
        ]
    }

    override func numberOfSections(in tableView: UITableView) -> Int {
        if environment.isPreviewModeAvailable { return 2 }
        return environment.realEngine != nil ? 3 : 1
    }

    override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        if environment.isPreviewModeAvailable && section == 0 {
            return environment.store.mode == .debugPreview ? 3 : 2
        }
        if environment.realEngine != nil {
            switch section {
            case 0: return 4
            case 1: return 2
            default: return environmentRows.count
            }
        }
        return environmentRows.count
    }

    override func tableView(_ tableView: UITableView, titleForHeaderInSection section: Int) -> String? {
        if environment.isPreviewModeAvailable && section == 0 {
            return "数据源模式（仅 D01 界面预览构建）"
        }
        if environment.realEngine != nil {
            switch section {
            case 0: return L("Authentication Status")
            case 1: return L("Session Actions")
            default: return L("Environment")
            }
        }
        return L("Environment")
    }

    override func tableView(_ tableView: UITableView, titleForFooterInSection section: Int) -> String? {
        if environment.isPreviewModeAvailable && section == 0 {
            return "切换至「正式模式」可检验无演示数据时的未登录、未配对与空资料库状态。演示数据与正式数据源完全隔离。"
        }
        if let detail = environment.realEngine?.authDetail, section == 0 {
            return detail.lastNote
        }
        return nil
    }

    override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = tableView.dequeueReusableCell(withIdentifier: "DiagCell", for: indexPath)
        cell.backgroundColor = ArcaTheme.groupedSurfaceBackground
        cell.tintColor = ArcaTheme.accent

        if environment.isPreviewModeAvailable && indexPath.section == 0 {
            if indexPath.row == 2 {
                var cfg = UIListContentConfiguration.subtitleCell()
                let isFault = (environment.store.statusCapsule?.tone == .error)
                cfg.text = isFault ? "恢复预览连接" : "测试连接异常胶囊"
                cfg.textProperties.color = isFault ? ArcaTheme.successStatus : ArcaTheme.accent
                cfg.secondaryText = isFault
                    ? "恢复后状态胶囊将显示绿色成功约 1.8 秒并淡出"
                    : "触发红色常驻异常胶囊，验证持续显示与恢复过渡"
                cfg.secondaryTextProperties.color = ArcaTheme.secondaryText
                cell.contentConfiguration = cfg
                cell.accessoryType = .none
                cell.selectionStyle = .default
                return cell
            }

            let mode: ArcaDataMode = (indexPath.row == 0) ? .debugPreview : .live
            var cfg = UIListContentConfiguration.subtitleCell()
            cfg.text = mode.displayLabel
            cfg.secondaryText = (mode == .debugPreview)
                ? "使用独立演示数据（Delta / YouTube / Arca）供视觉验收"
                : "真实空状态（未登录、未配对、无虚假应用与额度）"
            cfg.secondaryTextProperties.color = ArcaTheme.secondaryText
            cell.contentConfiguration = cfg
            cell.accessoryType = (environment.store.mode == mode) ? .checkmark : .none
            cell.selectionStyle = .default
            return cell
        }

        if let engine = environment.realEngine {
            let detail = engine.authDetail
            if indexPath.section == 0 {
                let rows: [(String, String)] = [
                    (L("Keychain Session"), detail.keychainLabel),
                    (L("Apple Auth"), detail.appleAuthLabel),
                    (L("Anisette Service"), detail.anisetteLabel),
                    (L("Developer Portal"), detail.developerPortalLabel),
                ]
                var cfg = UIListContentConfiguration.subtitleCell()
                cfg.text = rows[indexPath.row].0
                cfg.secondaryText = rows[indexPath.row].1
                cfg.secondaryTextProperties.color = ArcaTheme.secondaryText
                cfg.secondaryTextProperties.numberOfLines = 0
                cell.contentConfiguration = cfg
                cell.accessoryType = .none
                cell.selectionStyle = .none
                return cell
            }
            if indexPath.section == 1 {
                var cfg = UIListContentConfiguration.cell()
                if indexPath.row == 0 {
                    cfg.text = L("Verify Saved Session Online")
                    cfg.textProperties.color = detail.hasSavedSession ? ArcaTheme.accent : ArcaTheme.tertiaryText
                    cell.selectionStyle = detail.hasSavedSession ? .default : .none
                } else {
                    cfg.text = L("Probe Current Anisette Server")
                    cfg.textProperties.color = ArcaTheme.accent
                    cell.selectionStyle = .default
                }
                cell.contentConfiguration = cfg
                cell.accessoryType = .none
                return cell
            }
        }

        let item = environmentRows[indexPath.row]
        var cfg = UIListContentConfiguration.valueCell()
        cfg.text = item.0
        cfg.secondaryText = item.1
        cell.contentConfiguration = cfg
        cell.accessoryType = .none
        cell.selectionStyle = .none
        return cell
    }

    override func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        if let engine = environment.realEngine, !environment.isPreviewModeAvailable, indexPath.section == 1 {
            if indexPath.row == 0, engine.authDetail.hasSavedSession {
                engine.verifySavedSession()
            } else if indexPath.row == 1 {
                engine.probeAnisette(origin: engine.anisetteDirectory.activeOrigin)
            }
            return
        }
        guard environment.isPreviewModeAvailable, indexPath.section == 0 else { return }
        if indexPath.row == 2 {
            ArcaTheme.mediumImpactHaptic()
            environment.store.toggleSimulatedConnectionFault()
            return
        }
        let mode: ArcaDataMode = (indexPath.row == 0) ? .debugPreview : .live
        ArcaTheme.selectionHaptic()
        environment.setDataMode(mode)
    }

    private func glassRuntimeStatus() -> String {
        #if compiler(>=6.2)
        if #available(iOS 26.0, *) {
            return UIAccessibility.isReduceTransparencyEnabled ? L("Reduce Transparency Fallback") : L("iOS 26 Native Liquid Glass")
        }
        #endif
        return L("iOS 16–25 Native Surface")
    }
}

// MARK: - Generic Honest Info Detail Screen

@MainActor
private final class SettingsDetailInfoViewController: UITableViewController {
    private let rows: [(String, String)]
    private let footerText: String
    private let stacked: Bool

    init(title: String, rows: [(String, String)], footer: String, stacked: Bool = false) {
        self.stacked = stacked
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
        var cfg = stacked ? UIListContentConfiguration.subtitleCell() : UIListContentConfiguration.valueCell()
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
    private let environment: ArcaEnvironment
    private enum Item {
        case privacy, diagnostics, licenses(URL)

        var label: (title: String, symbol: String) {
            switch self {
            case .privacy: return (L("Privacy & Security"), "hand.raised")
            case .diagnostics: return (L("Connection Diagnostics"), "waveform.path.ecg")
            case .licenses: return (L("Open Source Licenses"), "doc.text")
            }
        }
    }

    private let items: [Item]
    private let identity = UIStackView()

    init(environment: ArcaEnvironment) {
        self.environment = environment
        var rows: [Item] = [.privacy, .diagnostics]
        if let url = Bundle.main.url(forResource: "Notices", withExtension: "txt") {
            rows.append(.licenses(url))
        }
        items = rows
        super.init(style: .insetGrouped)
    }

    required init?(coder: NSCoder) { fatalError("Programmatic UIKit only") }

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
        items.count
    }

    override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = tableView.dequeueReusableCell(withIdentifier: "AboutCell", for: indexPath)
        let label = items[indexPath.row].label
        var cfg = UIListContentConfiguration.cell()
        cfg.text = label.title
        cfg.textProperties.color = ArcaTheme.primaryText
        cfg.image = UIImage(systemName: label.symbol)
        cfg.imageProperties.tintColor = ArcaTheme.accent
        cfg.imageProperties.reservedLayoutSize = CGSize(width: 24, height: 24)
        cell.contentConfiguration = cfg
        cell.backgroundColor = ArcaTheme.groupedSurfaceBackground
        cell.accessoryType = .disclosureIndicator
        return cell
    }

    override func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        let next: UIViewController
        switch items[indexPath.row] {
        case .privacy:
            next = SettingsDetailInfoViewController(
                title: L("Privacy & Security"),
                rows: [
                    (L("Apple Account"), L("Arca uses Apple services to sign in.")),
                    (L("Credential Storage"), environment.realEngine == nil ? L("Not Linked") : L("On-Device Keychain")),
                    (L("Anisette Service"), L("The server does not receive your Apple password or verification codes.")),
                    (L("Private Keys"), L("Never leave this device")),
                    (L("Pairing File"), L("Keep exported pairing files private.")),
                    (L("Telemetry"), L("None")),
                ],
                footer: L("You can remove the saved pairing record in Device Pairing."),
                stacked: true
            )
        case .diagnostics:
            next = SettingsDiagnosticsViewController(environment: environment)
        case .licenses(let url):
            guard let text = try? String(contentsOf: url, encoding: .utf8) else {
                let alert = UIAlertController(title: L("Could not open licenses."), message: nil, preferredStyle: .alert)
                alert.addAction(UIAlertAction(title: L("OK"), style: .default))
                present(alert, animated: true)
                return
            }
            next = NoticesTextViewController(text: text)
        }
        navigationController?.pushViewController(next, animated: !UIAccessibility.isReduceMotionEnabled)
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
