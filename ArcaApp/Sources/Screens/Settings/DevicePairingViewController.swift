import UIKit
import UniformTypeIdentifiers

/// Clean, non-demo Device Pairing screen (D13 Real Engine).
/// - Defaults to `10.7.0.1` + automatic Bonjour `_remotepairing._tcp` discovery (persisted in UserDefaults).
/// - Collapses manual IP / port controls under "高级端点设置" so regular users never see low-level networking clutter.
@MainActor
final class DevicePairingViewController: UITableViewController, UIDocumentPickerDelegate {

    private let environment: ArcaEnvironment
    private var observerID: UUID?

    private let hostField = UITextField()
    private let portField = UITextField()
    private var showAdvancedEndpoint = false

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
        hostField.placeholder = "回环 VPN IP（默认 10.7.0.1）"
        hostField.keyboardType = .numbersAndPunctuation
        hostField.autocapitalizationType = .none
        hostField.autocorrectionType = .no
        hostField.font = ArcaTheme.font(for: .body)
        hostField.textColor = ArcaTheme.primaryText
        hostField.adjustsFontForContentSizeCategory = true
        hostField.clearButtonMode = .whileEditing

        portField.placeholder = "RP 高位端口（留空自动发现）"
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
        if !hostField.isFirstResponder { hostField.text = detail.hostIP }
        if !portField.isFirstResponder { portField.text = detail.rpPort }
    }

    // MARK: - UITableViewDataSource

    override func numberOfSections(in tableView: UITableView) -> Int {
        environment.realEngine != nil ? 3 : 2
    }

    override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        if let engine = environment.realEngine {
            switch section {
            case 0: return 3
            case 1: return engine.pairingDetail.hasAnyRecord ? 4 : 3
            default: return showAdvancedEndpoint ? 3 : 1
            }
        }
        return section == 0 ? 3 : 2
    }

    override func tableView(_ tableView: UITableView, titleForHeaderInSection section: Int) -> String? {
        if environment.realEngine != nil {
            switch section {
            case 0: return "设备连接"
            case 1: return "操作"
            default: return nil
            }
        }
        return section == 0 ? "设备连接" : "操作"
    }

    override func tableView(_ tableView: UITableView, titleForFooterInSection section: Int) -> String? {
        if let detail = environment.realEngine?.pairingDetail {
            switch section {
            case 0:
                return detail.lastStatusText ?? "请开启 LocalDevVPN 或 Surge 本机回环后再检测连接。"
            case 2 where showAdvancedEndpoint:
                return "常规情况下保持 10.7.0.1 且端口留空即可自动发现本机服务（不可使用 62078）。"
            default:
                return nil
            }
        }
        return section == 0 ? environment.store.deviceState.detailDescription : nil
    }

    override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let state = environment.store.deviceState
        guard let engine = environment.realEngine else {
            let cell = tableView.dequeueReusableCell(withIdentifier: "PairRow", for: indexPath)
            cell.backgroundColor = ArcaTheme.groupedSurfaceBackground
            cell.selectionStyle = .none
            var cfg = UIListContentConfiguration.valueCell()
            cfg.text = indexPath.section == 0 ? ["当前状态", "配对记录", "回环连接"][indexPath.row] : ["导入配对文件", "检测连接"][indexPath.row]
            cfg.secondaryText = indexPath.section == 0 ? [state.compactStatusText, state.hasSavedPairing ? "已保存" : "无记录", state.isConnected ? "已连接" : "未连接"][indexPath.row] : nil
            cell.contentConfiguration = cfg
            return cell
        }

        let detail = engine.pairingDetail
        if indexPath.section == 0 {
            let cell = tableView.dequeueReusableCell(withIdentifier: "PairRow", for: indexPath)
            cell.backgroundColor = ArcaTheme.groupedSurfaceBackground
            cell.selectionStyle = .none
            cell.accessoryType = .none
            let rows: [(String, String, UIColor)] = [
                ("连接状态", state.isConnected ? "已连接" : (detail.hasRPPairingRecord ? "已配对未连接" : "未配对"), state.isConnected ? ArcaTheme.successStatus : ArcaTheme.secondaryText),
                ("配对记录", detail.hasRPPairingRecord ? "RPPairing 已保存" : (detail.hasAnyRecord ? "需更新为 RPPairing" : "无记录"), ArcaTheme.secondaryText),
                ("本机标识", detail.cachedUDIDMasked ?? "连接后自动获取", ArcaTheme.secondaryText),
            ]
            let row = rows[indexPath.row]
            var cfg = UIListContentConfiguration.valueCell()
            cfg.text = row.0
            cfg.secondaryText = row.1
            cfg.secondaryTextProperties.color = row.2
            cell.contentConfiguration = cfg
            return cell
        }

        if indexPath.section == 1 {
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
                cfg.text = detail.isBusy ? "正在检测连接…" : "检测本机回环连接"
                cfg.image = UIImage(systemName: "antenna.radiowaves.left.and.right")
                cfg.imageProperties.tintColor = ArcaTheme.accent
                cfg.textProperties.color = ArcaTheme.primaryText
            case 2:
                cfg.text = "本机自配对"
                cfg.image = UIImage(systemName: "iphone.radiowaves.left.and.right")
                cfg.imageProperties.tintColor = ArcaTheme.accent
                cfg.textProperties.color = ArcaTheme.primaryText
            default:
                cfg.text = "删除配对记录"
                cfg.image = UIImage(systemName: "trash")
                cfg.imageProperties.tintColor = ArcaTheme.errorStatus
                cfg.textProperties.color = ArcaTheme.errorStatus
            }
            cell.contentConfiguration = cfg
            return cell
        }

        // Section 2: Collapsible Advanced Endpoint Settings
        if indexPath.row == 0 {
            let cell = tableView.dequeueReusableCell(withIdentifier: "PairRow", for: indexPath)
            cell.backgroundColor = ArcaTheme.groupedSurfaceBackground
            cell.selectionStyle = .default
            cell.accessoryType = .none
            var cfg = UIListContentConfiguration.valueCell()
            cfg.text = "高级端点设置"
            cfg.textProperties.color = ArcaTheme.secondaryText
            let portDesc = detail.rpPort.isEmpty ? "自动端口" : detail.rpPort
            cfg.secondaryText = "\(detail.hostIP) · \(portDesc)"
            cfg.secondaryTextProperties.color = ArcaTheme.tertiaryText
            cell.contentConfiguration = cfg
            return cell
        }
        return textFieldCell(indexPath.row == 1 ? hostField : portField)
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
        guard let engine = environment.realEngine else { return }

        if indexPath.section == 2 && indexPath.row == 0 {
            showAdvancedEndpoint.toggle()
            tableView.reloadSections(IndexSet(integer: 2), with: .automatic)
            return
        }

        guard indexPath.section == 1, !engine.pairingDetail.isBusy else { return }
        view.endEditing(true)
        let host = (hostField.text?.isEmpty == false ? hostField.text! : "10.7.0.1")
        let port = portField.text ?? ""
        engine.updatePairingEndpoint(host: host, port: port)

        switch indexPath.row {
        case 0:
            presentPairingDocumentPicker()
        case 1:
            engine.verifyLoopbackConnection(host: host, port: port, forceD13: true)
        case 2:
            let alert = UIAlertController(
                title: "执行本机自配对？",
                message: "将通过本机回环发起配对并触发系统信任弹窗，配对记录仅保存在本机钥匙串。",
                preferredStyle: .alert
            )
            alert.addAction(UIAlertAction(title: "取消", style: .cancel))
            alert.addAction(UIAlertAction(title: "开始配对", style: .default) { _ in
                engine.runSelfPairing(host: host, port: port)
            })
            present(alert, animated: !UIAccessibility.isReduceMotionEnabled)
        case 3:
            let alert = UIAlertController(
                title: "删除本机配对记录？",
                message: "将清除本机钥匙串中的配对记录与 UDID 缓存，不影响 Apple 账户和证书。",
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
        if let custom = UTType("org.example.arca.mobiledevicepairing") { types.append(custom) }
        if let ext1 = UTType(filenameExtension: "mobiledevicepairing") { types.append(ext1) }
        if let ext2 = UTType(filenameExtension: "mobiledevicepair") { types.append(ext2) }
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
