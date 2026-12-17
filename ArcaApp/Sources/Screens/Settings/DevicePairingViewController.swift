import UIKit
import UniformTypeIdentifiers

/// Device Pairing & Loopback Connection screen (D13 Real Engine).
/// Strictly distinguishes saved pairing records from verified active loopback connection.
@MainActor
final class DevicePairingViewController: UITableViewController, UIDocumentPickerDelegate {

    private let environment: ArcaEnvironment
    private var observerID: UUID?

    private let hostField = UITextField()
    private let portField = UITextField()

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
        tableView.separatorColor = ArcaTheme.separator
        tableView.keyboardDismissMode = .interactive
        tableView.register(UITableViewCell.self, forCellReuseIdentifier: "PairRow")

        configureFields()
        syncEndpointFromEngine()

        observerID = environment.addObserver { [weak self] in
            self?.syncEndpointFromEngine()
            self?.tableView.reloadData()
        }
    }

    private func configureFields() {
        hostField.placeholder = "本机或回环 IP（默认 127.0.0.1）"
        hostField.keyboardType = .numbersAndPunctuation
        hostField.autocapitalizationType = .none
        hostField.autocorrectionType = .no
        hostField.font = ArcaTheme.font(for: .body)
        hostField.textColor = ArcaTheme.primaryText
        hostField.adjustsFontForContentSizeCategory = true
        hostField.clearButtonMode = .whileEditing

        portField.placeholder = "RP 高位端口（留空自动 Bonjour 发现）"
        portField.keyboardType = .numberPad
        portField.autocapitalizationType = .none
        portField.autocorrectionType = .no
        portField.font = ArcaTheme.font(for: .body)
        portField.textColor = ArcaTheme.primaryText
        portField.adjustsFontForContentSizeCategory = true
        portField.clearButtonMode = .whileEditing
    }

    private func syncEndpointFromEngine() {
        guard let detail = environment.realEngine?.pairingDetail else { return }
        if !hostField.isFirstResponder {
            hostField.text = detail.hostIP
        }
        if !portField.isFirstResponder {
            portField.text = detail.rpPort
        }
    }

    // MARK: - UITableViewDataSource

    override func numberOfSections(in tableView: UITableView) -> Int {
        environment.realEngine != nil ? 3 : 2
    }

    override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        if let engine = environment.realEngine {
            switch section {
            case 0: return 4
            case 1: return 2
            default: return engine.pairingDetail.hasAnyRecord ? 4 : 3
            }
        }
        return section == 0 ? 3 : 2
    }

    override func tableView(_ tableView: UITableView, titleForHeaderInSection section: Int) -> String? {
        if environment.realEngine != nil {
            switch section {
            case 0: return "设备与回环状态"
            case 1: return "回环端点（D13）"
            default: return "配对与连接操作"
            }
        }
        return section == 0 ? "设备与回环状态" : "配对与诊断入口"
    }

    override func tableView(_ tableView: UITableView, titleForFooterInSection section: Int) -> String? {
        if let detail = environment.realEngine?.pairingDetail {
            switch section {
            case 0:
                return detail.lastStatusText ?? environment.store.deviceState.detailDescription
            case 1:
                return "请先开启 LocalDevVPN 或 Surge 本机回环。端口留空时将自动通过 _remotepairing._tcp 发现本机高位端口（不可使用 62078）。"
            default:
                return "已保存配对记录不代表当前已连接。导入仅接受 128 KiB 以内的本地 .mobiledevicepairing / .plist 文件。"
            }
        }
        if section == 0 {
            return environment.store.deviceState.detailDescription
        }
        return "当前为独立界面构建，未链接 D13 通信核心。"
    }

    override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let state = environment.store.deviceState

        if let engine = environment.realEngine {
            let detail = engine.pairingDetail
            if indexPath.section == 0 {
                let cell = tableView.dequeueReusableCell(withIdentifier: "PairRow", for: indexPath)
                cell.backgroundColor = ArcaTheme.groupedSurfaceBackground
                cell.selectionStyle = .none
                cell.accessoryType = .none
                let rows: [(String, String)] = [
                    ("当前状态", state.compactStatusText),
                    ("配对记录", detail.recordSummary),
                    ("活动回环连接", state.isConnected ? "已验证在线" : "未连接"),
                    ("本机 UDID", detail.cachedUDIDMasked.map { "\($0)（\(detail.cachedUDIDSource ?? "已缓存")）" } ?? "尚未确认"),
                ]
                var cfg = UIListContentConfiguration.subtitleCell()
                cfg.text = rows[indexPath.row].0
                cfg.textProperties.font = ArcaTheme.font(for: .subheadline, weight: .semibold)
                cfg.textProperties.color = ArcaTheme.primaryText
                cfg.secondaryText = rows[indexPath.row].1
                cfg.secondaryTextProperties.font = ArcaTheme.font(for: .footnote)
                cfg.secondaryTextProperties.numberOfLines = 0
                cfg.secondaryTextProperties.color = (indexPath.row == 2 && state.isConnected)
                    ? ArcaTheme.successStatus
                    : ArcaTheme.secondaryText
                cell.contentConfiguration = cfg
                return cell
            }

            if indexPath.section == 1 {
                return textFieldCell(indexPath.row == 0 ? hostField : portField)
            }

            let cell = tableView.dequeueReusableCell(withIdentifier: "PairRow", for: indexPath)
            cell.backgroundColor = ArcaTheme.groupedSurfaceBackground
            cell.selectionStyle = detail.isBusy ? .none : .default
            cell.accessoryType = (indexPath.row == 3) ? .none : .disclosureIndicator

            var cfg = UIListContentConfiguration.cell()
            switch indexPath.row {
            case 0:
                cfg.text = "导入配对文件"
                cfg.image = UIImage(systemName: "doc.badge.plus")
                cfg.imageProperties.tintColor = ArcaTheme.accent
                cfg.textProperties.color = ArcaTheme.primaryText
            case 1:
                cfg.text = detail.isBusy ? "正在检测回环通道…" : "检测回环连接与本机 UDID"
                cfg.image = UIImage(systemName: "antenna.radiowaves.left.and.right")
                cfg.imageProperties.tintColor = ArcaTheme.accent
                cfg.textProperties.color = ArcaTheme.primaryText
            case 2:
                cfg.text = "本机自配对（D13）"
                cfg.image = UIImage(systemName: "iphone.radiowaves.left.and.right")
                cfg.imageProperties.tintColor = ArcaTheme.accent
                cfg.textProperties.color = ArcaTheme.primaryText
            default:
                cfg.text = "删除本机配对记录"
                cfg.image = UIImage(systemName: "trash")
                cfg.imageProperties.tintColor = ArcaTheme.errorStatus
                cfg.textProperties.color = ArcaTheme.errorStatus
            }
            cell.contentConfiguration = cfg
            return cell
        }

        // Prototype fallback
        let cell = tableView.dequeueReusableCell(withIdentifier: "PairRow", for: indexPath)
        cell.backgroundColor = ArcaTheme.groupedSurfaceBackground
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

    // MARK: - UITableViewDelegate

    override func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)

        guard let engine = environment.realEngine else {
            guard indexPath.section == 1 else { return }
            let alert = UIAlertController(
                title: indexPath.row == 0 ? "导入配对文件" : "检测回环通道连接",
                message: "当前为独立 UI 构建，未链接 D13 设备通信核心。",
                preferredStyle: .alert
            )
            alert.addAction(UIAlertAction(title: "好", style: .default))
            present(alert, animated: !UIAccessibility.isReduceMotionEnabled)
            return
        }

        guard indexPath.section == 2, !engine.pairingDetail.isBusy else { return }
        view.endEditing(true)
        let host = hostField.text ?? "127.0.0.1"
        let port = portField.text ?? ""
        engine.updatePairingEndpoint(host: host, port: port)

        switch indexPath.row {
        case 0:
            presentPairingDocumentPicker()
        case 1:
            engine.verifyLoopbackConnection(host: host, port: port, forceD13: true)
        case 2:
            let alert = UIAlertController(
                title: "执行本机自配对（D13）？",
                message: "将连接本机回环 RP 端点并触发系统配对确认弹窗，新生成的 RPPairing 记录仅保存到本机钥匙串。",
                preferredStyle: .alert
            )
            alert.addAction(UIAlertAction(title: "取消", style: .cancel))
            alert.addAction(UIAlertAction(title: "开始自配对", style: .default) { _ in
                engine.runSelfPairing(host: host, port: port)
            })
            present(alert, animated: !UIAccessibility.isReduceMotionEnabled)
        case 3:
            let alert = UIAlertController(
                title: "删除本机配对记录？",
                message: "将从本机钥匙串移除配对记录与已缓存的 UDID，不影响 Apple 账户或已有证书。",
                preferredStyle: .alert
            )
            alert.addAction(UIAlertAction(title: "取消", style: .cancel))
            alert.addAction(UIAlertAction(title: "删除", style: .destructive) { _ in
                engine.deletePairingRecord()
            })
            present(alert, animated: !UIAccessibility.isReduceMotionEnabled)
        default:
            break
        }
    }

    private func presentPairingDocumentPicker() {
        var types: [UTType] = [.propertyList, .xml]
        if let custom = UTType("org.example.arca.mobiledevicepairing") {
            types.append(custom)
        }
        if let ext1 = UTType(filenameExtension: "mobiledevicepairing") {
            types.append(ext1)
        }
        if let ext2 = UTType(filenameExtension: "mobiledevicepair") {
            types.append(ext2)
        }
        let picker = UIDocumentPickerViewController(forOpeningContentTypes: types, asCopy: true)
        picker.delegate = self
        picker.allowsMultipleSelection = false
        present(picker, animated: !UIAccessibility.isReduceMotionEnabled)
    }

    nonisolated func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
        guard let url = urls.first else { return }
        Task { @MainActor in
            self.environment.realEngine?.importPairingFile(url: url, fromPicker: true)
        }
    }
}
