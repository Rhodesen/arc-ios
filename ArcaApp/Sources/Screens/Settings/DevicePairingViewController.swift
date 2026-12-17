import UIKit

/// Device Pairing & Loopback Connection status screen (D13 integration seam).
/// Strictly distinguishes saved pairing records from verified active connection.
@MainActor
final class DevicePairingViewController: UITableViewController {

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
        title = "设备配对"
        navigationItem.largeTitleDisplayMode = .never

        view.backgroundColor = ArcaTheme.canvasBackground
        tableView.backgroundColor = ArcaTheme.canvasBackground
        tableView.register(UITableViewCell.self, forCellReuseIdentifier: "PairRow")

        observerID = environment.addObserver { [weak self] in
            self?.tableView.reloadData()
        }
    }

    override func numberOfSections(in tableView: UITableView) -> Int {
        2
    }

    override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        section == 0 ? 3 : 2
    }

    override func tableView(_ tableView: UITableView, titleForHeaderInSection section: Int) -> String? {
        section == 0 ? "设备与回环状态" : "配对与诊断入口"
    }

    override func tableView(_ tableView: UITableView, titleForFooterInSection section: Int) -> String? {
        if section == 0 {
            return environment.store.deviceState.detailDescription
        }
        return "已保存配对记录不代表当前已连接。真实回环握手将在接入冻结的 D13 通信核心后启用。"
    }

    override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = tableView.dequeueReusableCell(withIdentifier: "PairRow", for: indexPath)
        cell.backgroundColor = ArcaTheme.groupedSurfaceBackground
        let state = environment.store.deviceState

        if indexPath.section == 0 {
            cell.selectionStyle = .none
            cell.accessoryType = .none
            let rows: [(String, String)] = [
                ("当前状态", state.compactStatusText),
                ("本机配对记录", state.hasSavedPairing ? "已保存" : "无记录"),
                ("活动回环连接", state.isConnected ? "已验证在线" : "未连接"),
            ]
            var cfg = UIListContentConfiguration.valueCell()
            cfg.text = rows[indexPath.row].0
            cfg.secondaryText = rows[indexPath.row].1
            if indexPath.row == 2 {
                cfg.secondaryTextProperties.color = state.isConnected ? ArcaTheme.successStatus : ArcaTheme.secondaryText
            }
            cell.contentConfiguration = cfg
            return cell
        }

        cell.selectionStyle = .default
        cell.accessoryType = .disclosureIndicator
        let actions: [(String, String)] = [
            ("导入配对文件", "doc.badge.plus"),
            ("检测回环通道连接", "antenna.radiowaves.left.and.right"),
        ]
        var cfg = UIListContentConfiguration.cell()
        cfg.text = actions[indexPath.row].0
        cfg.image = UIImage(systemName: actions[indexPath.row].1)
        cfg.imageProperties.tintColor = ArcaTheme.accent
        cell.contentConfiguration = cfg
        return cell
    }

    override func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        guard indexPath.section == 1 else { return }
        let title = (indexPath.row == 0) ? "导入配对文件" : "检测回环通道连接"
        let alert = UIAlertController(
            title: title,
            message: "当前 D01 界面雏形尚未桥接 D13 设备通信核心，不会伪造连接成功或写入真实配对记录。",
            preferredStyle: .alert
        )
        alert.addAction(UIAlertAction(title: "好", style: .default))
        present(alert, animated: !UIAccessibility.isReduceMotionEnabled)
    }
}
