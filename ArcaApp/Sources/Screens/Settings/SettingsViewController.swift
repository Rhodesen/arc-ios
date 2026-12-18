import UIKit

/// Native Settings Sheet presented from the top-right account avatar on the Library screen.
/// Follows Apple first-party inset-grouped Settings ergonomics without a bottom search bar.
@MainActor
final class SettingsViewController: UITableViewController {

    private let environment: ArcaEnvironment
    private weak var coordinator: ArcaCoordinator?
    private var observerID: UUID?

    private enum Section: Int, CaseIterable {
        case account
        case deviceAndSigning
        case preferences
        case securityAndOther

        var headerTitle: String? {
            switch self {
            case .account: return nil
            case .deviceAndSigning: return "设备与签名"
            case .preferences: return "应用偏好"
            case .securityAndOther: return "安全与其他"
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
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        title = "设置"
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

        observerID = environment.addObserver { [weak self] in
            self?.tableView.reloadData()
        }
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
                quotaText = "\(used) 个"
            } else {
                quotaText = "未获取"
            }
            let certText = store.certificates.isEmpty ? "未获取" : "\(store.certificates.count) 项"
            var deviceRows: [RowSpec] = [
                RowSpec(
                    title: "设备配对",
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
                    title: "证书与签名",
                    detail: certText,
                    symbol: "checkmark.seal.fill",
                    iconTopHex: 0xF2B94B,
                    iconBottomHex: 0xD99626,
                    action: { [weak self] in
                        self?.pushCertificatesScreen()
                    }
                ),
            ]
            if let dir = environment.realEngine?.anisetteDirectory {
                let anisetteDetail = (dir.selectionMode == .auto && !dir.isLockedToSavedSession)
                    ? "自动 · \(dir.activeDisplayName)"
                    : dir.activeDisplayName
                deviceRows.append(
                    RowSpec(
                        title: "Anisette 服务器",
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
                    title: "插件管理",
                    detail: "未开放",
                    symbol: "puzzlepiece.extension.fill",
                    iconTopHex: 0x4BB7C9,
                    iconBottomHex: 0x2F93A6,
                    action: { [weak self] in
                        self?.pushInfoScreen(
                            title: "插件管理",
                            rows: [
                                ("插件支持状态", "后续阶段开放"),
                                ("支持格式", "dylib / framework 兼容校验与注入"),
                            ],
                            footer: "当前阶段聚焦资源库与签名续签基础体验，不展示虚假插件列表。"
                        )
                    }
                )
            )
            return deviceRows

        case .preferences:
            return [
                RowSpec(
                    title: "通用",
                    detail: nil,
                    symbol: "gearshape.fill",
                    iconTopHex: 0x7E8794,
                    iconBottomHex: 0x5E6672,
                    action: { [weak self] in
                        self?.pushInfoScreen(
                            title: "通用",
                            rows: [
                                ("语言与地区", "跟随系统"),
                                ("默认启动页", "资源库"),
                                ("后台任务", "尚未开放"),
                            ],
                            footer: "通用偏好设置将在核心业务模块接入后逐步开放。"
                        )
                    }
                ),
                RowSpec(
                    title: "外观",
                    detail: environment.appearancePreference.title,
                    symbol: "circle.lefthalf.filled",
                    iconTopHex: 0x8574EB,
                    iconBottomHex: 0x6250D2,
                    action: { [weak self] in
                        self?.pushAppearanceScreen()
                    }
                ),
                RowSpec(
                    title: "通知",
                    detail: "未开放",
                    symbol: "bell.fill",
                    iconTopHex: 0xE67E66,
                    iconBottomHex: 0xCC5B43,
                    action: { [weak self] in
                        self?.pushInfoScreen(
                            title: "通知",
                            rows: [
                                ("到期提醒", "未开放"),
                                ("续签结果通知", "未开放"),
                            ],
                            footer: "当前雏形尚未请求系统通知权限，也不展示虚假的已启用状态。"
                        )
                    }
                ),
                RowSpec(
                    title: "自动续签",
                    detail: "未开放",
                    symbol: "arrow.triangle.2.circlepath",
                    iconTopHex: 0x69C95B,
                    iconBottomHex: 0x48A63B,
                    action: { [weak self] in
                        self?.pushInfoScreen(
                            title: "自动续签",
                            rows: [
                                ("自动续签状态", "未开放"),
                                ("依赖模块", "D13 设备回环 · P05 签名 · P06 安装"),
                            ],
                            footer: "自动续签将在回环连接与本地签名安装流水线验收后启用。"
                        )
                    }
                ),
            ]

        case .securityAndOther:
            let modeDetail = environment.isPreviewModeAvailable ? store.mode.displayLabel : nil
            return [
                RowSpec(
                    title: "隐私与安全性",
                    detail: nil,
                    symbol: "hand.raised.fill",
                    iconTopHex: 0x5B92E8,
                    iconBottomHex: 0x3A6FC8,
                    action: { [weak self] in
                        guard let self else { return }
                        let hasEngine = (self.environment.realEngine != nil)
                        self.pushInfoScreen(
                            title: "隐私与安全性",
                            rows: [
                                ("凭据存储", hasEngine ? "本机钥匙串（仅此设备解锁后可用）" : "仅限本机钥匙串（未接入）"),
                                ("私钥边界", "签名私钥不离开本机，不自动撤销证书"),
                                ("辅助服务边界", "仅发随机标识与注册材料，绝不发密码与验证码"),
                                ("远端遥测", "无"),
                            ],
                            footer: "Arca 严格遵守本地优先原则：账户认证仅直连 Apple，不上传私钥、密码或配对记录。"
                        )
                    }
                ),
                RowSpec(
                    title: "诊断与日志",
                    detail: modeDetail,
                    symbol: "waveform.path.ecg",
                    iconTopHex: 0x738294,
                    iconBottomHex: 0x556272,
                    action: { [weak self] in
                        self?.pushDiagnosticsScreen()
                    }
                ),
                RowSpec(
                    title: "关于 Arca",
                    detail: Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0.5.0",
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

    private func pushDiagnosticsScreen() {
        let vc = SettingsDiagnosticsViewController(environment: environment)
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
        return rows(for: sec).count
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
            let authStatusNote: String?
            if let auth = environment.realEngine?.authDetail {
                authStatusNote = auth.isVerifiedOnline ? "已在线验证" : (auth.hasSavedSession ? "本地已保存（可按需在线验证）" : "未登录")
            } else {
                authStatusNote = nil
            }
            cell.configure(
                account: environment.store.account,
                isPreviewMode: environment.store.mode == .debugPreview,
                realAuthStatusNote: authStatusNote
            )
            return cell
        }

        let spec = rows(for: sec)[indexPath.row]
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
        rows(for: sec)[indexPath.row].action()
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

    func configure(account: AccountSnapshot, isPreviewMode: Bool, realAuthStatusNote: String? = nil) {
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

            titleLabel.text = account.teamName ?? account.displayName ?? "Apple 账户"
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

            titleLabel.text = "登录 Apple 账户"
            subtitleLabel.text = "用于应用签名与续签"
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
        title = "外观"
        navigationItem.largeTitleDisplayMode = .never
        view.backgroundColor = ArcaTheme.canvasBackground
        tableView.backgroundColor = ArcaTheme.canvasBackground
        tableView.register(UITableViewCell.self, forCellReuseIdentifier: "OptionCell")
    }

    override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        ArcaAppearancePreference.allCases.count
    }

    override func tableView(_ tableView: UITableView, titleForFooterInSection section: Int) -> String? {
        "切换浅色或深色模式以检查色彩对比、分层表面与 Liquid Glass 自适应效果。"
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
        title = "诊断与日志"
        navigationItem.largeTitleDisplayMode = .never
        view.backgroundColor = ArcaTheme.canvasBackground
        tableView.backgroundColor = ArcaTheme.canvasBackground
        tableView.register(UITableViewCell.self, forCellReuseIdentifier: "DiagCell")

        observerID = environment.addObserver { [weak self] in
            self?.tableView.reloadData()
        }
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
            default: return 3
            }
        }
        return 3
    }

    override func tableView(_ tableView: UITableView, titleForHeaderInSection section: Int) -> String? {
        if environment.isPreviewModeAvailable && section == 0 {
            return "数据源模式（仅 D01 界面预览构建）"
        }
        if environment.realEngine != nil {
            switch section {
            case 0: return "认证四轴诊断"
            case 1: return "会话诊断操作"
            default: return "运行环境"
            }
        }
        return "运行环境"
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
                    ("钥匙串会话", detail.keychainLabel),
                    ("Apple 认证", detail.appleAuthLabel),
                    ("Anisette 辅助服务", detail.anisetteLabel),
                    ("开发者服务", detail.developerPortalLabel),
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
                    cfg.text = "在线验证已保存会话"
                    cfg.textProperties.color = detail.hasSavedSession ? ArcaTheme.accent : ArcaTheme.tertiaryText
                    cell.selectionStyle = detail.hasSavedSession ? .default : .none
                } else {
                    cfg.text = "只读检测当前 Anisette 节点"
                    cfg.textProperties.color = ArcaTheme.accent
                    cell.selectionStyle = .default
                }
                cell.contentConfiguration = cfg
                cell.accessoryType = .none
                return cell
            }
        }

        let rows: [(String, String)] = [
            ("系统版本", UIDevice.current.systemVersion),
            ("Liquid Glass 路径", glassRuntimeStatus()),
            ("当前数据源", environment.store.mode.displayLabel),
        ]
        let item = rows[indexPath.row]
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
            return UIAccessibility.isReduceTransparencyEnabled ? "降低透明度已开启（不透明降级）" : "iOS 26 原生 Liquid Glass"
        }
        #endif
        return "iOS 16–25 原生降级表面"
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
        title = "证书与签名"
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
        if let err = environment.realEngine?.lastResourceError {
            return "最近一次只读查询失败：\(err)"
        }
        return "账户证书列表不证明本机持有对应私钥；仅标示「本机私钥已匹配」的证书可直接用于本地重签名。Arca 绝不撤销已有证书。"
    }

    override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = tableView.dequeueReusableCell(withIdentifier: "CertCell", for: indexPath)
        cell.backgroundColor = ArcaTheme.groupedSurfaceBackground
        cell.selectionStyle = .none

        let certs = environment.store.certificates
        if certs.isEmpty {
            var cfg = UIListContentConfiguration.cell()
            if environment.realEngine?.isRefreshingResources == true {
                cfg.text = "正在查询开发者证书…"
            } else if environment.realEngine != nil && !environment.store.account.isSignedIn {
                cfg.text = "请先登录 Apple 账户后再查询证书"
            } else {
                cfg.text = "暂无已获取的证书记录"
            }
            cfg.textProperties.color = ArcaTheme.secondaryText
            cell.contentConfiguration = cfg
            return cell
        }

        let cert = certs[indexPath.row]
        let keyNote = cert.hasLocalPrivateKey ? "本机私钥已匹配" : "未持有本机私钥"
        let expiryNote = cert.remainingDays().map { "剩余 \($0) 天" } ?? "到期时间未知"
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
    private let hasNotices: Bool

    init(environment: ArcaEnvironment) {
        self.environment = environment
        self.hasNotices = Bundle.main.url(forResource: "Notices", withExtension: "txt") != nil
        super.init(style: .insetGrouped)
    }

    required init?(coder: NSCoder) {
        fatalError("Programmatic UIKit only")
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        title = "关于 Arca"
        navigationItem.largeTitleDisplayMode = .never
        view.backgroundColor = ArcaTheme.canvasBackground
        tableView.backgroundColor = ArcaTheme.canvasBackground
        tableView.separatorColor = ArcaTheme.separator
        tableView.register(UITableViewCell.self, forCellReuseIdentifier: "AboutCell")
    }

    override func numberOfSections(in tableView: UITableView) -> Int {
        hasNotices ? 2 : 1
    }

    override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        section == 0 ? 5 : 1
    }

    override func tableView(_ tableView: UITableView, titleForFooterInSection section: Int) -> String? {
        section == 0 ? "Lightweight · Powerful · Free · Flexible" : nil
    }

    override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = tableView.dequeueReusableCell(withIdentifier: "AboutCell", for: indexPath)
        cell.backgroundColor = ArcaTheme.groupedSurfaceBackground

        if indexPath.section == 1 {
            cell.selectionStyle = .default
            cell.accessoryType = .disclosureIndicator
            var cfg = UIListContentConfiguration.cell()
            cfg.text = "开源许可声明 (Notices.txt)"
            cfg.textProperties.color = ArcaTheme.accent
            cell.contentConfiguration = cfg
            return cell
        }

        cell.selectionStyle = .none
        cell.accessoryType = .none
        let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0.5.0"
        let bundleID = Bundle.main.bundleIdentifier ?? "com.arca.app"
        let engineMode = environment.realEngine != nil ? "D13 · P04 · P05 已集成" : "独立 UI 构建"
        let rows: [(String, String)] = [
            ("版本", version),
            ("应用标识", bundleID),
            ("引擎状态", engineMode),
            ("界面架构", "纯 UIKit · 原生 Liquid Glass"),
            ("最低系统版本", "iOS 16.0"),
        ]
        var cfg = UIListContentConfiguration.valueCell()
        cfg.text = rows[indexPath.row].0
        cfg.secondaryText = rows[indexPath.row].1
        cell.contentConfiguration = cfg
        return cell
    }

    override func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        guard indexPath.section == 1,
              let url = Bundle.main.url(forResource: "Notices", withExtension: "txt"),
              let text = try? String(contentsOf: url, encoding: .utf8) else { return }
        let viewer = NoticesTextViewController(text: text)
        viewer.hidesBottomBarWhenPushed = true
        navigationController?.pushViewController(viewer, animated: !UIAccessibility.isReduceMotionEnabled)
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
        title = "开源许可声明"
        navigationItem.largeTitleDisplayMode = .never
        view.backgroundColor = ArcaTheme.canvasBackground

        let textView = UITextView()
        textView.translatesAutoresizingMaskIntoConstraints = false
        textView.backgroundColor = ArcaTheme.canvasBackground
        textView.textColor = ArcaTheme.secondaryText
        textView.font = UIFont.monospacedSystemFont(ofSize: 11.5, weight: .regular)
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
