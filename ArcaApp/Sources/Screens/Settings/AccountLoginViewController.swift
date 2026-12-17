import UIKit

/// Apple Account Login, 2FA, Anisette Probe & 4-Axis Diagnostic screen (P04 Real Engine).
/// Strictly enforces:
/// - Explicit user consent before first login via Mac V3 Anisette service.
/// - Never switches bound Anisette origin without clearing Keychain session first.
/// - Never sends password/2FA/session to Anisette; never persists password.
/// - Never revokes certificates on sign-out.
@MainActor
final class AccountLoginViewController: UITableViewController {

    private let environment: ArcaEnvironment
    private var observerID: UUID?

    private let emailField = UITextField()
    private let passwordField = UITextField()
    private let twoFactorField = UITextField()
    private var presentedFallbackOrigin: String?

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
        title = "Apple 账户"
        navigationItem.largeTitleDisplayMode = .never

        view.backgroundColor = ArcaTheme.canvasBackground
        tableView.backgroundColor = ArcaTheme.canvasBackground
        tableView.separatorColor = ArcaTheme.separator
        tableView.keyboardDismissMode = .interactive
        tableView.register(UITableViewCell.self, forCellReuseIdentifier: "AccountRow")

        configureInputFields()

        observerID = environment.addObserver { [weak self] in
            self?.tableView.reloadData()
            self?.presentSuggestedFallbackIfNeeded()
        }
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        // Silent, zero-tap smart server check when unauthenticated (read-only /v3/client_info, zero credentials)
        if let engine = environment.realEngine, !engine.authDetail.hasSavedSession {
            engine.probeAnisetteDirectory(includeOthers: false, force: false)
        }
    }

    private func configureInputFields() {
        emailField.placeholder = "Apple ID 邮箱"
        emailField.keyboardType = .emailAddress
        emailField.autocapitalizationType = .none
        emailField.autocorrectionType = .no
        emailField.spellCheckingType = .no
        emailField.textContentType = .username
        emailField.font = ArcaTheme.font(for: .body)
        emailField.textColor = ArcaTheme.primaryText
        emailField.adjustsFontForContentSizeCategory = true
        emailField.clearButtonMode = .whileEditing

        passwordField.placeholder = "密码（仅直连 Apple，不保存）"
        passwordField.isSecureTextEntry = true
        passwordField.textContentType = .password
        passwordField.font = ArcaTheme.font(for: .body)
        passwordField.textColor = ArcaTheme.primaryText
        passwordField.adjustsFontForContentSizeCategory = true
        passwordField.clearButtonMode = .whileEditing

        twoFactorField.placeholder = "输入 Apple 6 位数字验证码"
        twoFactorField.keyboardType = .numberPad
        twoFactorField.textContentType = .oneTimeCode
        twoFactorField.isSecureTextEntry = true
        twoFactorField.font = ArcaTheme.font(for: .body, weight: .semibold)
        twoFactorField.textColor = ArcaTheme.primaryText
        twoFactorField.adjustsFontForContentSizeCategory = true
        twoFactorField.clearButtonMode = .whileEditing
    }

    private func presentSuggestedFallbackIfNeeded() {
        guard let engine = environment.realEngine,
              !engine.authDetail.isBusy,
              !engine.authDetail.hasSavedSession,
              let fallback = engine.suggestedFallbackServer,
              presentedFallbackOrigin != fallback.origin,
              presentedViewController == nil else { return }
        presentedFallbackOrigin = fallback.origin
        let alert = UIAlertController(
            title: "当前 Anisette 节点暂不可用",
            message: "已找到可用备用节点「\(fallback.name)」（\(fallback.origin)）。是否切换到该节点后重新登录？\n（仅发送随机标识与注册材料，绝不发送密码或验证码）",
            preferredStyle: .alert
        )
        alert.addAction(UIAlertAction(title: "暂不切换", style: .cancel) { _ in
            engine.clearSuggestedFallbackServer()
        })
        alert.addAction(UIAlertAction(title: "切换节点", style: .default) { _ in
            engine.selectAnisetteManual(origin: fallback.origin, clearingSessionIfNeeded: false)
            engine.clearSuggestedFallbackServer()
        })
        present(alert, animated: !UIAccessibility.isReduceMotionEnabled)
    }

    // MARK: - Section Structure

    private enum RealSection: Int {
        case statusAxes
        case twoFactorOrActions
        case loginForm
        case submitLogin
        case sessionManagement
    }

    private func realSections() -> [RealSection] {
        guard let detail = environment.realEngine?.authDetail else { return [] }
        var sections: [RealSection] = [.statusAxes]
        if detail.awaitingTwoFactor || detail.isBusy {
            sections.append(.twoFactorOrActions)
        } else {
            sections.append(.loginForm)
            sections.append(.submitLogin)
        }
        sections.append(.sessionManagement)
        return sections
    }

    // MARK: - UITableViewDataSource

    override func numberOfSections(in tableView: UITableView) -> Int {
        if environment.realEngine != nil {
            return realSections().count
        }
        return environment.store.account.isSignedIn ? 2 : 3
    }

    override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        if let engine = environment.realEngine {
            let detail = engine.authDetail
            switch realSections()[section] {
            case .statusAxes:
                return 4
            case .twoFactorOrActions:
                return detail.awaitingTwoFactor ? 3 : 1
            case .loginForm:
                return 3
            case .submitLogin:
                return 2
            case .sessionManagement:
                return detail.hasSavedSession ? 2 : 1
            }
        }

        if environment.store.account.isSignedIn {
            return section == 0 ? 4 : 1
        }
        switch section {
        case 0: return 2
        case 1: return 1
        default: return 2
        }
    }

    override func tableView(_ tableView: UITableView, titleForHeaderInSection section: Int) -> String? {
        if let engine = environment.realEngine {
            switch realSections()[section] {
            case .statusAxes: return "认证状态（四轴独立）"
            case .twoFactorOrActions: return engine.authDetail.awaitingTwoFactor ? "双重认证验证码" : "认证进行中"
            case .loginForm: return "登录 Apple 账户"
            case .submitLogin: return nil
            case .sessionManagement: return "本机会话与辅助服务"
            }
        }

        if environment.store.account.isSignedIn {
            return section == 0 ? "账户信息" : "认证边界"
        }
        switch section {
        case 0: return "使用 Apple 账户登录"
        case 1: return nil
        default: return "安全说明"
        }
    }

    override func tableView(_ tableView: UITableView, titleForFooterInSection section: Int) -> String? {
        if let engine = environment.realEngine {
            let detail = engine.authDetail
            switch realSections()[section] {
            case .statusAxes:
                return detail.lastNote
            case .twoFactorOrActions:
                return detail.awaitingTwoFactor
                    ? "请输入受信任设备或短信收到的 6 位验证码。验证码仅发往 Apple，不经过辅助服务。"
                    : (detail.currentStageText ?? "正在执行认证…")
            case .loginForm:
                return "辅助服务仅可见 IP、随机标识与注册材料；密码、验证码和开发者会话仅直连 Apple。切换辅助服务前须先清除本机会话。"
            case .submitLogin:
                return nil
            case .sessionManagement:
                return "清除本机会话仅删除此设备钥匙串记录，不会撤销任何 Apple 开发证书。"
            }
        }

        if environment.store.account.isSignedIn {
            if section == 1 {
                return environment.store.mode == .debugPreview
                    ? "当前展示界面预览账户，未发起真实 Apple 认证，也未写入钥匙串。"
                    : "已接入 P04 认证会话时，凭据与会话仅保存在本机钥匙串。"
            }
            return nil
        }
        if section == 0 {
            return "当前为独立界面构建，未链接 P04 认证核心。"
        }
        return nil
    }

    override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        if let engine = environment.realEngine {
            return realEngineCell(engine: engine, indexPath: indexPath)
        }
        return prototypeCell(indexPath: indexPath)
    }

    private func realEngineCell(engine: ArcaRealEngineControlling, indexPath: IndexPath) -> UITableViewCell {
        let detail = engine.authDetail
        let sec = realSections()[indexPath.section]

        switch sec {
        case .statusAxes:
            let cell = tableView.dequeueReusableCell(withIdentifier: "AccountRow", for: indexPath)
            cell.backgroundColor = ArcaTheme.groupedSurfaceBackground
            cell.selectionStyle = .none
            cell.accessoryType = .none
            let rows: [(String, String)] = [
                ("钥匙串会话", detail.keychainLabel),
                ("Apple 认证", detail.appleAuthLabel),
                ("Mac 辅助服务", detail.anisetteLabel),
                ("开发者服务", detail.developerPortalLabel),
            ]
            var cfg = UIListContentConfiguration.subtitleCell()
            cfg.text = rows[indexPath.row].0
            cfg.textProperties.font = ArcaTheme.font(for: .subheadline, weight: .semibold)
            cfg.textProperties.color = ArcaTheme.primaryText
            cfg.secondaryText = rows[indexPath.row].1
            cfg.secondaryTextProperties.font = ArcaTheme.font(for: .footnote)
            cfg.secondaryTextProperties.color = ArcaTheme.secondaryText
            cfg.secondaryTextProperties.numberOfLines = 0
            cell.contentConfiguration = cfg
            return cell

        case .twoFactorOrActions:
            if detail.awaitingTwoFactor {
                if indexPath.row == 0 {
                    return textFieldCell(twoFactorField)
                }
                let cell = tableView.dequeueReusableCell(withIdentifier: "AccountRow", for: indexPath)
                cell.backgroundColor = ArcaTheme.groupedSurfaceBackground
                cell.selectionStyle = .default
                var cfg = UIListContentConfiguration.cell()
                cfg.textProperties.alignment = .center
                cfg.textProperties.font = ArcaTheme.font(for: .body, weight: .semibold)
                if indexPath.row == 1 {
                    cfg.text = "提交 6 位验证码"
                    cfg.textProperties.color = ArcaTheme.accent
                } else {
                    cfg.text = "取消登录"
                    cfg.textProperties.color = ArcaTheme.errorStatus
                }
                cell.contentConfiguration = cfg
                return cell
            } else {
                let cell = tableView.dequeueReusableCell(withIdentifier: "AccountRow", for: indexPath)
                cell.backgroundColor = ArcaTheme.groupedSurfaceBackground
                cell.selectionStyle = .default
                var cfg = UIListContentConfiguration.cell()
                cfg.text = "取消认证"
                cfg.textProperties.alignment = .center
                cfg.textProperties.color = ArcaTheme.errorStatus
                cfg.textProperties.font = ArcaTheme.font(for: .body, weight: .semibold)
                cell.contentConfiguration = cfg
                return cell
            }

        case .loginForm:
            if indexPath.row == 0 {
                let dir = engine.anisetteDirectory
                let cell = tableView.dequeueReusableCell(withIdentifier: "AccountRow", for: indexPath)
                cell.backgroundColor = ArcaTheme.groupedSurfaceBackground
                cell.selectionStyle = .default
                cell.accessoryType = .disclosureIndicator
                var cfg = UIListContentConfiguration.valueCell()
                cfg.text = "Anisette 服务器"
                cfg.textProperties.color = ArcaTheme.primaryText
                if dir.isProbingAll && dir.probeStates[dir.activeOrigin] == nil && !dir.isLockedToSavedSession {
                    cfg.secondaryText = "自动 · 检测中…"
                } else if dir.selectionMode == .auto && !dir.isLockedToSavedSession {
                    cfg.secondaryText = "自动 · \(dir.activeDisplayName)"
                } else {
                    cfg.secondaryText = dir.activeDisplayName
                }
                cfg.secondaryTextProperties.color = ArcaTheme.accent
                cell.contentConfiguration = cfg
                return cell
            }
            return textFieldCell(indexPath.row == 1 ? emailField : passwordField)

        case .submitLogin:
            let cell = tableView.dequeueReusableCell(withIdentifier: "AccountRow", for: indexPath)
            cell.backgroundColor = ArcaTheme.groupedSurfaceBackground
            cell.selectionStyle = .default
            var cfg = UIListContentConfiguration.cell()
            cfg.textProperties.alignment = .center
            cfg.textProperties.font = ArcaTheme.font(for: .body, weight: .semibold)
            if indexPath.row == 0 {
                cfg.text = detail.hasSavedSession ? "使用新账户重新登录" : "登录 Apple 账户"
                cfg.textProperties.color = ArcaTheme.accent
            } else {
                cfg.text = detail.isProbingAnisette ? "正在检测 Mac 辅助服务…" : "检测 Mac 辅助服务（只读）"
                cfg.textProperties.color = ArcaTheme.secondaryText
            }
            cell.contentConfiguration = cfg
            return cell

        case .sessionManagement:
            let cell = tableView.dequeueReusableCell(withIdentifier: "AccountRow", for: indexPath)
            cell.backgroundColor = ArcaTheme.groupedSurfaceBackground
            cell.selectionStyle = .default
            var cfg = UIListContentConfiguration.cell()
            cfg.textProperties.alignment = .center
            cfg.textProperties.font = ArcaTheme.font(for: .body, weight: .medium)
            if detail.hasSavedSession && indexPath.row == 0 {
                cfg.text = "在线验证已保存会话"
                cfg.textProperties.color = ArcaTheme.accent
            } else {
                cfg.text = "清除本机会话及注册记录"
                cfg.textProperties.color = detail.hasSavedSession ? ArcaTheme.errorStatus : ArcaTheme.tertiaryText
                cell.selectionStyle = detail.hasSavedSession ? .default : .none
            }
            cell.contentConfiguration = cfg
            return cell
        }
    }

    private func textFieldCell(_ field: UITextField) -> UITableViewCell {
        let cell = UITableViewCell(style: .default, reuseIdentifier: nil)
        cell.backgroundColor = ArcaTheme.groupedSurfaceBackground
        cell.selectionStyle = .none
        field.removeFromSuperview()
        field.translatesAutoresizingMaskIntoConstraints = false
        cell.contentView.addSubview(field)
        NSLayoutConstraint.activate([
            field.leadingAnchor.constraint(equalTo: cell.contentView.leadingAnchor, constant: 16),
            field.trailingAnchor.constraint(equalTo: cell.contentView.trailingAnchor, constant: -16),
            field.topAnchor.constraint(equalTo: cell.contentView.topAnchor, constant: 13),
            field.bottomAnchor.constraint(equalTo: cell.contentView.bottomAnchor, constant: -13),
        ])
        return cell
    }

    private func prototypeCell(indexPath: IndexPath) -> UITableViewCell {
        let account = environment.store.account
        if account.isSignedIn {
            let cell = tableView.dequeueReusableCell(withIdentifier: "AccountRow", for: indexPath)
            cell.backgroundColor = ArcaTheme.groupedSurfaceBackground
            cell.selectionStyle = .none
            if indexPath.section == 0 {
                let rows: [(String, String)] = [
                    ("名称", account.displayName ?? "—"),
                    ("账户标识", account.maskedIdentifier ?? "—"),
                    ("团队", account.teamName ?? "—"),
                    ("账户类型", account.tier.rawValue),
                ]
                var cfg = UIListContentConfiguration.valueCell()
                cfg.text = rows[indexPath.row].0
                cfg.secondaryText = rows[indexPath.row].1
                cell.contentConfiguration = cfg
            } else {
                var cfg = UIListContentConfiguration.valueCell()
                cfg.text = "P04 认证核心"
                cfg.secondaryText = "界面预览模式"
                cell.contentConfiguration = cfg
            }
            return cell
        }
        if indexPath.section == 0 {
            return textFieldCell(indexPath.row == 0 ? emailField : passwordField)
        }
        if indexPath.section == 1 {
            let cell = tableView.dequeueReusableCell(withIdentifier: "AccountRow", for: indexPath)
            cell.backgroundColor = ArcaTheme.groupedSurfaceBackground
            cell.selectionStyle = .default
            var cfg = UIListContentConfiguration.cell()
            cfg.text = "登录 Apple 账户"
            cfg.textProperties.alignment = .center
            cfg.textProperties.color = ArcaTheme.accent
            cfg.textProperties.font = ArcaTheme.font(for: .body, weight: .semibold)
            cell.contentConfiguration = cfg
            return cell
        }
        let cell = tableView.dequeueReusableCell(withIdentifier: "AccountRow", for: indexPath)
        cell.backgroundColor = ArcaTheme.groupedSurfaceBackground
        cell.selectionStyle = .none
        let notes: [(String, String)] = [
            ("连接目标", "仅直连 Apple 官方认证端点"),
            ("凭据保护", "不向辅助服务发送密码或验证码"),
        ]
        var cfg = UIListContentConfiguration.valueCell()
        cfg.text = notes[indexPath.row].0
        cfg.secondaryText = notes[indexPath.row].1
        cell.contentConfiguration = cfg
        return cell
    }

    // MARK: - UITableViewDelegate

    override func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)

        guard let engine = environment.realEngine else {
            guard !environment.store.account.isSignedIn, indexPath.section == 1 else { return }
            view.endEditing(true)
            showSimpleAlert(title: "未链接认证核心", message: "当前为独立 UI 构建，未发送任何凭据。")
            return
        }

        let detail = engine.authDetail
        let sec = realSections()[indexPath.section]

        switch sec {
        case .statusAxes:
            break

        case .loginForm:
            if indexPath.row == 0 {
                let vc = AnisetteSettingsViewController(environment: environment)
                vc.hidesBottomBarWhenPushed = true
                navigationController?.pushViewController(vc, animated: !UIAccessibility.isReduceMotionEnabled)
            }

        case .twoFactorOrActions:
            if detail.awaitingTwoFactor {
                if indexPath.row == 1 {
                    view.endEditing(true)
                    let code = twoFactorField.text ?? ""
                    if engine.submitTwoFactorCode(code) {
                        twoFactorField.text = nil
                    }
                } else if indexPath.row == 2 {
                    twoFactorField.text = nil
                    engine.cancelAuth()
                }
            } else {
                engine.cancelAuth()
            }

        case .submitLogin:
            view.endEditing(true)
            let dir = engine.anisetteDirectory
            let origin = dir.activeOrigin
            if indexPath.row == 1 {
                engine.probeAnisette(origin: origin)
                return
            }
            let email = (emailField.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let password = passwordField.text ?? ""
            guard !origin.isEmpty, !email.isEmpty, !password.isEmpty else {
                showSimpleAlert(title: "信息不完整", message: "请填写 Apple ID 邮箱和密码。")
                return
            }
            if engine.checkOriginBindingConflict(for: origin) {
                showSimpleAlert(
                    title: "辅助服务地址已绑定",
                    message: "当前本机会话已绑定其他 Anisette 服务器。切换前，请先清除本机会话或在「Anisette 服务器」中确认切换。"
                )
                return
            }

            presentedFallbackOrigin = nil
            let alert = UIAlertController(
                title: "允许使用此 Anisette 服务器？",
                message: "\(dir.activeDisplayName)\n\(origin)\n\n辅助服务可见 IP、随机注册标识及注册材料。密码、验证码和开发者会话仅直连 Apple，绝不发送给辅助服务。登录成功后仅保存令牌、账户标识与注册材料到本机钥匙串，不保存密码。",
                preferredStyle: .alert
            )
            alert.addAction(UIAlertAction(title: "取消", style: .cancel) { [weak self] _ in
                self?.passwordField.text = nil
            })
            alert.addAction(UIAlertAction(title: "同意并登录", style: .default) { [weak self] _ in
                guard let self else { return }
                let pwd = self.passwordField.text ?? ""
                self.passwordField.text = nil
                engine.signIn(origin: origin, email: email, password: pwd)
            })
            present(alert, animated: !UIAccessibility.isReduceMotionEnabled)

        case .sessionManagement:
            guard detail.hasSavedSession else { return }
            if indexPath.row == 0 {
                engine.verifySavedSession()
            } else {
                let alert = UIAlertController(
                    title: "清除此设备的授权记录？",
                    message: "下一次使用需重新登录 Apple 账户。此操作仅清理本机钥匙串，不会撤销任何 Apple 开发证书。",
                    preferredStyle: .alert
                )
                alert.addAction(UIAlertAction(title: "取消", style: .cancel))
                alert.addAction(UIAlertAction(title: "清除", style: .destructive) { [weak self] _ in
                    self?.emailField.text = nil
                    self?.passwordField.text = nil
                    self?.twoFactorField.text = nil
                    _ = engine.signOut()
                })
                present(alert, animated: !UIAccessibility.isReduceMotionEnabled)
            }
        }
    }

    private func showSimpleAlert(title: String, message: String) {
        let alert = UIAlertController(title: title, message: message, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "好", style: .default))
        present(alert, animated: !UIAccessibility.isReduceMotionEnabled)
    }
}
