import UIKit

/// Apple Account Login & Status screen (P04 integration seam).
/// Strictly distinguishes Preview Mode, signed-out state, and real P04 authentication.
@MainActor
final class AccountLoginViewController: UITableViewController {

    private let environment: ArcaEnvironment
    private var observerID: UUID?

    private let emailField = UITextField()
    private let passwordField = UITextField()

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
        tableView.keyboardDismissMode = .interactive
        tableView.register(UITableViewCell.self, forCellReuseIdentifier: "AccountRow")

        configureInputFields()

        observerID = environment.addObserver { [weak self] in
            self?.tableView.reloadData()
        }
    }

    private func configureInputFields() {
        emailField.placeholder = "Apple 账户邮箱"
        emailField.keyboardType = .emailAddress
        emailField.autocapitalizationType = .none
        emailField.autocorrectionType = .no
        emailField.textContentType = .username
        emailField.font = ArcaTheme.font(for: .body)
        emailField.adjustsFontForContentSizeCategory = true
        emailField.clearButtonMode = .whileEditing

        passwordField.placeholder = "密码"
        passwordField.isSecureTextEntry = true
        passwordField.textContentType = .password
        passwordField.font = ArcaTheme.font(for: .body)
        passwordField.adjustsFontForContentSizeCategory = true
        passwordField.clearButtonMode = .whileEditing
    }

    // MARK: - UITableViewDataSource

    override func numberOfSections(in tableView: UITableView) -> Int {
        environment.store.account.isSignedIn ? 2 : 3
    }

    override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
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
        if environment.store.account.isSignedIn {
            if section == 1 {
                return environment.store.mode == .debugPreview
                    ? "当前展示界面预览账户，未发起真实 Apple 认证，也未写入钥匙串。"
                    : "已接入 P04 认证会话时，凭据与会话仅保存在本机钥匙串。"
            }
            return nil
        }

        if section == 0 {
            return "输入界面已按原生表单布局就绪。当前 D01 界面雏形尚未接通 P04 认证核心，点击登录不会发送凭据或伪造登录成功。"
        }
        return nil
    }

    override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let account = environment.store.account
        if account.isSignedIn {
            let cell = tableView.dequeueReusableCell(withIdentifier: "AccountRow", for: indexPath)
            cell.backgroundColor = ArcaTheme.groupedSurfaceBackground
            cell.selectionStyle = .none
            cell.accessoryType = .none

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
                cfg.secondaryText = "待接入"
                cell.contentConfiguration = cfg
            }
            return cell
        }

        // Signed-out native login form
        if indexPath.section == 0 {
            let cell = UITableViewCell(style: .default, reuseIdentifier: nil)
            cell.backgroundColor = ArcaTheme.groupedSurfaceBackground
            cell.selectionStyle = .none
            let field = (indexPath.row == 0) ? emailField : passwordField
            field.removeFromSuperview()
            field.translatesAutoresizingMaskIntoConstraints = false
            cell.contentView.addSubview(field)
            NSLayoutConstraint.activate([
                field.leadingAnchor.constraint(equalTo: cell.contentView.leadingAnchor, constant: 16),
                field.trailingAnchor.constraint(equalTo: cell.contentView.trailingAnchor, constant: -16),
                field.topAnchor.constraint(equalTo: cell.contentView.topAnchor, constant: 12),
                field.bottomAnchor.constraint(equalTo: cell.contentView.bottomAnchor, constant: -12),
            ])
            return cell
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

    override func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        guard !environment.store.account.isSignedIn, indexPath.section == 1 else { return }
        view.endEditing(true)
        let alert = UIAlertController(
            title: "尚未接通认证核心",
            message: "当前为 Arca D01 产品界面雏形，未发送任何账户凭据，也不模拟登录成功。后续将对接已验收的 P04 认证模块与本机钥匙串。",
            preferredStyle: .alert
        )
        alert.addAction(UIAlertAction(title: "好", style: .default))
        present(alert, animated: !UIAccessibility.isReduceMotionEnabled)
    }
}
