import UIKit

/// Zeus-inspired Graphite & Glacier Blue Anisette V3 Server Manager.
/// - Top card: Smart Auto mode (prioritizes real login success & Mac ADI reliability, NOT latency-only).
/// - Recommended section: Curated Mac ADI & Windows ADI servers with live green/red status dots + ms.
/// - Bottom card: Expandable "Other Servers" community HTTPS V3 directory + "Use Custom Server..." HTTPS entry.
/// - Strict security: Never silently switches while signed in; confirms before switching away from a bound session.
@MainActor
final class AnisetteSettingsViewController: UITableViewController {

    private let environment: ArcaEnvironment
    private var observerID: UUID?

    private enum Section: Int {
        case autoMode
        case recommended
        case custom
        case more
    }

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
        title = "Anisette"
        navigationItem.largeTitleDisplayMode = .never

        view.backgroundColor = ArcaTheme.canvasBackground
        tableView.backgroundColor = ArcaTheme.canvasBackground
        tableView.separatorColor = ArcaTheme.separator
        tableView.register(UITableViewCell.self, forCellReuseIdentifier: "AnisetteCell")

        let refresh = UIRefreshControl()
        refresh.tintColor = ArcaTheme.accent
        refresh.addTarget(self, action: #selector(refreshAllTapped), for: .valueChanged)
        refreshControl = refresh

        let refreshItem = UIBarButtonItem(
            image: UIImage(systemName: "arrow.clockwise"),
            style: .plain,
            target: self,
            action: #selector(refreshAllTapped)
        )
        refreshItem.tintColor = ArcaTheme.accent
        refreshItem.accessibilityLabel = "刷新所有节点状态"
        navigationItem.rightBarButtonItem = refreshItem

        observerID = environment.addObserver { [weak self] in
            guard let self else { return }
            if self.environment.realEngine?.anisetteDirectory.isProbingAll == false {
                self.refreshControl?.endRefreshing()
            }
            self.tableView.reloadData()
        }

        environment.realEngine?.probeAnisetteDirectory(includeOthers: false, force: false)
    }

    @objc private func refreshAllTapped() {
        ArcaTheme.lightImpactHaptic()
        environment.realEngine?.probeAnisetteDirectory(includeOthers: true, force: true)
    }

    private func directory() -> ArcaAnisetteDirectorySnapshot? {
        environment.realEngine?.anisetteDirectory
    }

    private func activeSections() -> [Section] {
        guard let dir = directory() else { return [] }
        var list: [Section] = [.autoMode, .recommended]
        if !dir.custom.isEmpty { list.append(.custom) }
        list.append(.more)
        return list
    }

    // MARK: - UITableViewDataSource

    override func numberOfSections(in tableView: UITableView) -> Int {
        activeSections().count
    }

    override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        guard let dir = directory() else { return 0 }
        switch activeSections()[section] {
        case .autoMode: return 1
        case .recommended: return dir.recommended.count
        case .custom: return dir.custom.count
        case .more: return 2
        }
    }

    override func tableView(_ tableView: UITableView, titleForHeaderInSection section: Int) -> String? {
        switch activeSections()[section] {
        case .autoMode: return nil
        case .recommended: return "推荐"
        case .custom: return "自定义服务器"
        case .more: return nil
        }
    }

    override func tableView(_ tableView: UITableView, titleForFooterInSection section: Int) -> String? {
        switch activeSections()[section] {
        case .autoMode:
            return nil
        case .recommended:
            return "此设备登录 Apple 时，由 Anisette 服务器为它作担保。Mac 服务器排在前面，Apple 接受度最高；自动模式优先选用历史上成功登录且健康的节点，延迟仅作同级参考。"
        case .custom:
            return "向左滑动可删除自定义服务器。仅接受标准 HTTPS V3 地址。"
        case .more:
            return "新服务器会将此设备视为新设备，因此切换后需要清除本机会话并使用验证码重新登录。已登录状态下不会自动静默换服。"
        }
    }

    override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        guard let dir = directory() else { return UITableViewCell() }
        let sec = activeSections()[indexPath.section]

        switch sec {
        case .autoMode:
            let cell = tableView.dequeueReusableCell(withIdentifier: "AnisetteCell", for: indexPath)
            cell.backgroundColor = ArcaTheme.groupedSurfaceBackground
            cell.tintColor = ArcaTheme.accent
            cell.accessoryView = nil
            cell.accessoryType = (dir.selectionMode == .auto && !dir.isLockedToSavedSession) ? .checkmark : .none

            var cfg = UIListContentConfiguration.subtitleCell()
            cfg.text = "自动"
            cfg.textProperties.font = ArcaTheme.font(for: .body, weight: .semibold)
            cfg.textProperties.color = ArcaTheme.primaryText
            if dir.isLockedToSavedSession {
                cfg.secondaryText = "当前会话已锁定 \(dir.activeDisplayName)"
            } else if dir.isProbingAll && dir.probeStates[dir.activeOrigin] == nil {
                cfg.secondaryText = "正在检测可用节点…"
            } else {
                cfg.secondaryText = "正在使用 \(dir.activeDisplayName)"
            }
            cfg.secondaryTextProperties.color = ArcaTheme.secondaryText
            cfg.secondaryTextProperties.font = ArcaTheme.font(for: .footnote)
            cell.contentConfiguration = cfg
            return cell

        case .recommended:
            let server = dir.recommended[indexPath.row]
            return makeServerCell(server: server, dir: dir, indexPath: indexPath)

        case .custom:
            let server = dir.custom[indexPath.row]
            return makeServerCell(server: server, dir: dir, indexPath: indexPath)

        case .more:
            let cell = tableView.dequeueReusableCell(withIdentifier: "AnisetteCell", for: indexPath)
            cell.backgroundColor = ArcaTheme.groupedSurfaceBackground
            cell.accessoryView = nil
            if indexPath.row == 0 {
                cell.accessoryType = .disclosureIndicator
                var cfg = UIListContentConfiguration.valueCell()
                cfg.text = "其他服务器"
                cfg.textProperties.color = ArcaTheme.primaryText
                cfg.secondaryText = "\(dir.others.count)"
                cfg.secondaryTextProperties.color = ArcaTheme.secondaryText
                cell.contentConfiguration = cfg
            } else {
                cell.accessoryType = .none
                var cfg = UIListContentConfiguration.cell()
                cfg.text = "使用其他服务器…"
                cfg.textProperties.color = ArcaTheme.accent
                cfg.textProperties.font = ArcaTheme.font(for: .body, weight: .medium)
                cell.contentConfiguration = cfg
            }
            return cell
        }
    }

    private func makeServerCell(
        server: ArcaAnisetteServer,
        dir: ArcaAnisetteDirectorySnapshot,
        indexPath: IndexPath
    ) -> UITableViewCell {
        let cell = tableView.dequeueReusableCell(withIdentifier: "AnisetteCell", for: indexPath)
        cell.backgroundColor = ArcaTheme.groupedSurfaceBackground
        cell.tintColor = ArcaTheme.accent

        let isSelected = (dir.activeOrigin == server.origin) && (dir.selectionMode == .manual || dir.isLockedToSavedSession)
        let probe = dir.probeStates[server.origin] ?? .idle
        let health = dir.healthRecords[server.origin]

        var cfg = UIListContentConfiguration.subtitleCell()
        cfg.text = server.name
        cfg.textProperties.color = ArcaTheme.primaryText
        cfg.textProperties.font = ArcaTheme.font(for: .body, weight: isSelected ? .semibold : .regular)

        var subParts: [String] = []
        if health?.lastLoginSuccessAt != nil {
            subParts.append("已验证可登录")
        } else if health?.isCooledDown() == true {
            subParts.append("近期登录受限")
        }
        if server.isCustom {
            subParts.append(server.origin)
        }
        cfg.secondaryText = subParts.isEmpty ? nil : subParts.joined(separator: " · ")
        cfg.secondaryTextProperties.font = ArcaTheme.font(for: .caption1)
        cfg.secondaryTextProperties.color = (health?.lastLoginSuccessAt != nil) ? ArcaTheme.successStatus : ArcaTheme.secondaryText
        cell.contentConfiguration = cfg

        cell.accessoryType = .none
        cell.accessoryView = ArcaAnisetteStatusAccessoryView(state: probe, isSelected: isSelected)
        return cell
    }

    // MARK: - Swipe to Delete Custom Servers

    override func tableView(_ tableView: UITableView, canEditRowAt indexPath: IndexPath) -> Bool {
        activeSections()[indexPath.section] == .custom
    }

    override func tableView(
        _ tableView: UITableView,
        commit editingStyle: UITableViewCell.EditingStyle,
        forRowAt indexPath: IndexPath
    ) {
        guard editingStyle == .delete,
              activeSections()[indexPath.section] == .custom,
              let dir = directory() else { return }
        let server = dir.custom[indexPath.row]
        environment.realEngine?.removeCustomAnisetteServer(origin: server.origin)
    }

    // MARK: - Selection

    override func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        guard let engine = environment.realEngine, let dir = directory() else { return }
        let sec = activeSections()[indexPath.section]

        switch sec {
        case .autoMode:
            if dir.isLockedToSavedSession {
                confirmSwitchServer(
                    targetName: "自动优选节点",
                    action: { engine.selectAnisetteAuto(clearingSessionIfNeeded: true) }
                )
            } else {
                ArcaTheme.selectionHaptic()
                engine.selectAnisetteAuto(clearingSessionIfNeeded: false)
            }

        case .recommended:
            let server = dir.recommended[indexPath.row]
            handleSelectServer(server, dir: dir, engine: engine)

        case .custom:
            let server = dir.custom[indexPath.row]
            handleSelectServer(server, dir: dir, engine: engine)

        case .more:
            if indexPath.row == 0 {
                let othersVC = AnisetteOtherServersViewController(environment: environment)
                othersVC.hidesBottomBarWhenPushed = true
                navigationController?.pushViewController(othersVC, animated: !UIAccessibility.isReduceMotionEnabled)
            } else {
                presentAddCustomServerAlert(dir: dir, engine: engine)
            }
        }
    }

    private func handleSelectServer(
        _ server: ArcaAnisetteServer,
        dir: ArcaAnisetteDirectorySnapshot,
        engine: ArcaRealEngineControlling
    ) {
        if dir.isLockedToSavedSession && dir.activeOrigin != server.origin {
            confirmSwitchServer(
                targetName: "\(server.name)（\(server.origin)）",
                action: { engine.selectAnisetteManual(origin: server.origin, clearingSessionIfNeeded: true) }
            )
        } else {
            ArcaTheme.selectionHaptic()
            engine.selectAnisetteManual(origin: server.origin, clearingSessionIfNeeded: false)
        }
    }

    private func confirmSwitchServer(targetName: String, action: @escaping () -> Void) {
        let alert = UIAlertController(
            title: "更换 Anisette 服务器？",
            message: "切换到「\(targetName)」会将此设备视为新设备。继续操作将清除当前本机钥匙串会话（绝不撤销已有证书），切换后请重新使用验证码登录。",
            preferredStyle: .alert
        )
        alert.addAction(UIAlertAction(title: "取消", style: .cancel))
        alert.addAction(UIAlertAction(title: "确认切换", style: .destructive) { _ in
            ArcaTheme.mediumImpactHaptic()
            action()
        })
        present(alert, animated: !UIAccessibility.isReduceMotionEnabled)
    }

    private func presentAddCustomServerAlert(
        dir: ArcaAnisetteDirectorySnapshot,
        engine: ArcaRealEngineControlling
    ) {
        let alert = UIAlertController(
            title: "使用自定义 Anisette 服务器",
            message: "请输入你信任的 HTTPS Anisette V3 服务地址（例如 https://ani.example.com）。仅发送随机标识与注册材料，绝不发送密码或验证码。",
            preferredStyle: .alert
        )
        alert.addTextField { tf in
            tf.placeholder = "名称（可选，如 自建 Mac）"
            tf.autocorrectionType = .no
        }
        alert.addTextField { tf in
            tf.placeholder = "https://ani.example.com"
            tf.keyboardType = .URL
            tf.autocapitalizationType = .none
            tf.autocorrectionType = .no
            tf.spellCheckingType = .no
        }
        alert.addAction(UIAlertAction(title: "取消", style: .cancel))
        alert.addAction(UIAlertAction(title: "添加并使用", style: .default) { [weak self] _ in
            guard let self else { return }
            let name = alert.textFields?[0].text
            let rawURL = alert.textFields?[1].text ?? ""
            let addAndSelect = { (clearSession: Bool) in
                let result = engine.addCustomAnisetteServer(
                    name: name,
                    rawURL: rawURL,
                    selectImmediately: true,
                    clearingSessionIfNeeded: clearSession
                )
                if case .failure(let error) = result {
                    let errAlert = UIAlertController(title: "地址无效", message: error.localizedDescription, preferredStyle: .alert)
                    errAlert.addAction(UIAlertAction(title: "好", style: .default))
                    self.present(errAlert, animated: !UIAccessibility.isReduceMotionEnabled)
                }
            }
            if dir.isLockedToSavedSession {
                self.confirmSwitchServer(targetName: rawURL) { addAndSelect(true) }
            } else {
                addAndSelect(false)
            }
        })
        present(alert, animated: !UIAccessibility.isReduceMotionEnabled)
    }
}

// MARK: - Other Community HTTPS V3 Servers Sub-Screen

@MainActor
private final class AnisetteOtherServersViewController: UITableViewController {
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
        title = "其他服务器"
        navigationItem.largeTitleDisplayMode = .never
        view.backgroundColor = ArcaTheme.canvasBackground
        tableView.backgroundColor = ArcaTheme.canvasBackground
        tableView.separatorColor = ArcaTheme.separator
        tableView.register(UITableViewCell.self, forCellReuseIdentifier: "OtherServerCell")

        let refresh = UIRefreshControl()
        refresh.tintColor = ArcaTheme.accent
        refresh.addTarget(self, action: #selector(refreshTriggered), for: .valueChanged)
        refreshControl = refresh

        observerID = environment.addObserver { [weak self] in
            guard let self else { return }
            if self.environment.realEngine?.anisetteDirectory.isProbingAll == false {
                self.refreshControl?.endRefreshing()
            }
            self.tableView.reloadData()
        }

        environment.realEngine?.probeAnisetteDirectory(includeOthers: true, force: true)
    }

    @objc private func refreshTriggered() {
        environment.realEngine?.probeAnisetteDirectory(includeOthers: true, force: true)
    }

    override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        environment.realEngine?.anisetteDirectory.others.count ?? 0
    }

    override func tableView(_ tableView: UITableView, titleForFooterInSection section: Int) -> String? {
        "以下为社区维护的 HTTPS Anisette V3 节点（已过滤明文 HTTP 节点），可作为主力节点的补充备用。"
    }

    override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        guard let dir = environment.realEngine?.anisetteDirectory else { return UITableViewCell() }
        let server = dir.others[indexPath.row]
        let cell = tableView.dequeueReusableCell(withIdentifier: "OtherServerCell", for: indexPath)
        cell.backgroundColor = ArcaTheme.groupedSurfaceBackground

        let isSelected = (dir.activeOrigin == server.origin) && (dir.selectionMode == .manual || dir.isLockedToSavedSession)
        let probe = dir.probeStates[server.origin] ?? .idle
        let health = dir.healthRecords[server.origin]

        var cfg = UIListContentConfiguration.subtitleCell()
        cfg.text = server.name
        cfg.textProperties.color = ArcaTheme.primaryText
        cfg.textProperties.font = ArcaTheme.font(for: .body, weight: isSelected ? .semibold : .regular)
        cfg.secondaryText = health?.lastLoginSuccessAt != nil ? "已验证可登录 · \(server.origin)" : server.origin
        cfg.secondaryTextProperties.font = ArcaTheme.font(for: .caption1)
        cfg.secondaryTextProperties.color = health?.lastLoginSuccessAt != nil ? ArcaTheme.successStatus : ArcaTheme.secondaryText
        cell.contentConfiguration = cfg

        cell.accessoryView = ArcaAnisetteStatusAccessoryView(state: probe, isSelected: isSelected)
        return cell
    }

    override func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        guard let engine = environment.realEngine else { return }
        let dir = engine.anisetteDirectory
        let server = dir.others[indexPath.row]

        if dir.isLockedToSavedSession && dir.activeOrigin != server.origin {
            let alert = UIAlertController(
                title: "更换 Anisette 服务器？",
                message: "切换到「\(server.name)」将清除当前本机钥匙串会话（绝不撤销已有证书），之后需使用验证码重新登录。",
                preferredStyle: .alert
            )
            alert.addAction(UIAlertAction(title: "取消", style: .cancel))
            alert.addAction(UIAlertAction(title: "确认切换", style: .destructive) { [weak self] _ in
                engine.selectAnisetteManual(origin: server.origin, clearingSessionIfNeeded: true)
                self?.navigationController?.popViewController(animated: !UIAccessibility.isReduceMotionEnabled)
            })
            present(alert, animated: !UIAccessibility.isReduceMotionEnabled)
        } else {
            ArcaTheme.selectionHaptic()
            engine.selectAnisetteManual(origin: server.origin, clearingSessionIfNeeded: false)
            navigationController?.popViewController(animated: !UIAccessibility.isReduceMotionEnabled)
        }
    }
}

// MARK: - Compact Trailing Latency / Status Indicator Accessory

@MainActor
private final class ArcaAnisetteStatusAccessoryView: UIView {
    init(state: ArcaAnisetteProbeState, isSelected: Bool) {
        super.init(frame: .zero)

        let stack = UIStackView()
        stack.axis = .horizontal
        stack.alignment = .center
        stack.spacing = 6
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)

        switch state {
        case .idle:
            let label = ArcaTheme.label("未检测", style: .footnote, color: ArcaTheme.tertiaryText, lines: 1)
            stack.addArrangedSubview(label)

        case .probing:
            let spinner = UIActivityIndicatorView(style: .medium)
            spinner.color = ArcaTheme.secondaryText
            spinner.transform = CGAffineTransform(scaleX: 0.7, y: 0.7)
            spinner.startAnimating()
            stack.addArrangedSubview(spinner)

        case .online(let ms, let platformOk):
            let dot = Self.makeDot(color: platformOk ? ArcaTheme.successStatus : ArcaTheme.warningStatus)
            let text = platformOk ? "\(ms) 毫秒" : "不兼容"
            let label = ArcaTheme.label(text, style: .footnote, weight: .regular, color: ArcaTheme.secondaryText, lines: 1)
            label.font = ArcaTheme.monospacedDigitFont(for: .footnote, weight: .regular)
            stack.addArrangedSubview(dot)
            stack.addArrangedSubview(label)

        case .offline:
            let dot = Self.makeDot(color: ArcaTheme.errorStatus)
            let label = ArcaTheme.label("离线", style: .footnote, weight: .regular, color: ArcaTheme.secondaryText, lines: 1)
            stack.addArrangedSubview(dot)
            stack.addArrangedSubview(label)
        }

        if isSelected {
            let check = UIImageView(
                image: UIImage(systemName: "checkmark", withConfiguration: UIImage.SymbolConfiguration(pointSize: 13, weight: .semibold))
            )
            check.tintColor = ArcaTheme.accent
            stack.addArrangedSubview(check)
        }

        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: topAnchor),
            stack.bottomAnchor.constraint(equalTo: bottomAnchor),
            stack.leadingAnchor.constraint(equalTo: leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor),
        ])

        let fitted = systemLayoutSizeFitting(UIView.layoutFittingCompressedSize)
        frame = CGRect(origin: .zero, size: fitted)
    }

    required init?(coder: NSCoder) {
        fatalError("Programmatic UIKit only")
    }

    private static func makeDot(color: UIColor) -> UIView {
        let v = UIView()
        v.backgroundColor = color
        v.layer.cornerRadius = 3.5
        v.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            v.widthAnchor.constraint(equalToConstant: 7),
            v.heightAnchor.constraint(equalToConstant: 7),
        ])
        return v
    }
}
