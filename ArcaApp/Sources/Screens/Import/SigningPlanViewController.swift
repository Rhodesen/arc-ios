import UIKit

/// Native Graphite & Glacier Blue P05 Local IPA Signing Preflight, Confirmation & Verified Export screen.
/// Enforces:
/// - Single-pass unpack + read-only preflight before any Apple developer account write.
/// - Reversible in-place extension toggling without re-unpacking.
/// - Explicit on-device confirmation showing exact Apple account write impacts.
/// - Verified SignedAppBundle metrics & streaming `p5_pack_verified` IPA export.
@MainActor
final class SigningPlanViewController: UITableViewController, UIDocumentPickerDelegate {

    private let environment: ArcaEnvironment
    private let ipaURL: URL
    private let fromPicker: Bool
    private let onClose: (() -> Void)?

    private enum Phase {
        case loading(String)
        case error(String)
        case plan(ArcaSigningPlanViewModel)
        case signing(ArcaSigningPlanViewModel)
        case signed(ArcaSignedResultViewModel)
    }

    private var phase: Phase = .loading("正在解包并执行只读预检…")
    private var excludedExtensions: Set<String> = []
    private var allowDegradations = false
    private var exportedURL: URL?

    init(
        environment: ArcaEnvironment,
        ipaURL: URL,
        fromPicker: Bool,
        onClose: (() -> Void)? = nil
    ) {
        self.environment = environment
        self.ipaURL = ipaURL
        self.fromPicker = fromPicker
        self.onClose = onClose
        super.init(style: .insetGrouped)
    }

    required init?(coder: NSCoder) {
        fatalError("Programmatic UIKit only")
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        title = "本地签名预检"
        navigationItem.largeTitleDisplayMode = .never
        isModalInPresentation = true

        navigationItem.rightBarButtonItem = UIBarButtonItem(
            barButtonSystemItem: .close,
            target: self,
            action: #selector(closeTapped)
        )

        view.backgroundColor = ArcaTheme.canvasBackground
        tableView.backgroundColor = ArcaTheme.canvasBackground
        tableView.separatorColor = ArcaTheme.separator
        tableView.register(UITableViewCell.self, forCellReuseIdentifier: "SignRow")
        tableView.register(SigningAppHeaderCell.self, forCellReuseIdentifier: SigningAppHeaderCell.reuseID)

        startPreflight(forceOnline: false)
    }

    @objc private func closeTapped() {
        switch phase {
        case .loading, .signing:
            environment.realEngine?.cancelActiveSigning()
        default:
            break
        }
        environment.realEngine?.cleanupActiveSigningSession()
        dismiss(animated: !UIAccessibility.isReduceMotionEnabled) { [onClose] in
            onClose?()
        }
    }

    private func startPreflight(forceOnline: Bool) {
        guard let engine = environment.realEngine else {
            phase = .error("当前构建未链接 P05 签名核心。")
            tableView.reloadData()
            return
        }
        phase = .loading(forceOnline ? "正在强制在线预检开发者资源…" : "正在解包并执行只读预检…")
        tableView.reloadData()

        engine.prepareSigningSession(
            ipaURL: ipaURL,
            fromPicker: fromPicker,
            allowDegradations: allowDegradations,
            forceOnline: forceOnline
        ) { [weak self] result in
            guard let self else { return }
            switch result {
            case .success(let vm):
                self.excludedExtensions = Set(vm.extensions.filter { $0.isExcluded }.map { $0.folderName })
                self.allowDegradations = vm.allowDegradations
                self.phase = .plan(vm)
                self.tableView.reloadData()
            case .failure(let error):
                self.phase = .error(Self.describeError(error))
                self.tableView.reloadData()
            }
        }
    }

    private func rebuildPlan(forceOnline: Bool) {
        guard let engine = environment.realEngine else { return }
        phase = .loading("正在更新签名计划（不重新解包）…")
        tableView.reloadData()

        engine.rebuildSigningPlan(
            excludedExtensionFolders: excludedExtensions,
            allowDegradations: allowDegradations,
            forceOnline: forceOnline
        ) { [weak self] result in
            guard let self else { return }
            switch result {
            case .success(let vm):
                self.phase = .plan(vm)
                self.tableView.reloadData()
            case .failure(let error):
                self.phase = .error(Self.describeError(error))
                self.tableView.reloadData()
            }
        }
    }

    private func confirmAndExecute(plan: ArcaSigningPlanViewModel) {
        let impactText: String
        if plan.willPerformAccountWrites {
            impactText = "确认后将向 Apple 开发者账户执行以下操作：\n• "
                + plan.writeImpactBullets.joined(separator: "\n• ")
                + "\n\n绝不撤销已有证书；若遇网络超时不会自动重试写入。"
        } else {
            impactText = "本次签名将直接复用本机已缓存的有效证书与描述文件（0 次账户写入），仅在本机执行 zsign 重签名与完整性校验。"
        }

        let alert = UIAlertController(
            title: plan.willPerformAccountWrites ? "确认写入开发者资源并签名？" : "确认执行本机签名？",
            message: impactText,
            preferredStyle: .alert
        )
        alert.addAction(UIAlertAction(title: "取消", style: .cancel))
        alert.addAction(UIAlertAction(title: "确认并签名", style: .default) { [weak self] _ in
            self?.runSigning(plan: plan)
        })
        present(alert, animated: !UIAccessibility.isReduceMotionEnabled)
    }

    private func runSigning(plan: ArcaSigningPlanViewModel) {
        guard let engine = environment.realEngine else { return }
        ArcaTheme.mediumImpactHaptic()
        phase = .signing(plan)
        tableView.reloadData()

        engine.executeSigningPlan(planID: plan.planID, allowDegradations: allowDegradations) { [weak self] result in
            guard let self else { return }
            switch result {
            case .success(let signedVM):
                ArcaTheme.successNotificationHaptic()
                self.exportedURL = signedVM.exportedIPAURL
                self.phase = .signed(signedVM)
                self.title = "签名完成"
                self.tableView.reloadData()
            case .failure(let error):
                self.phase = .error("签名未完成：\n" + Self.describeError(error))
                self.tableView.reloadData()
            }
        }
    }

    private func exportSignedIPA(planID: UUID, shareSheet: Bool) {
        guard let engine = environment.realEngine else { return }
        if let existing = exportedURL, FileManager.default.fileExists(atPath: existing.path) {
            presentExportUI(url: existing, shareSheet: shareSheet)
            return
        }
        engine.exportSignedIPA(planID: planID) { [weak self] result in
            guard let self else { return }
            switch result {
            case .success(let url):
                self.exportedURL = url
                self.presentExportUI(url: url, shareSheet: shareSheet)
            case .failure(let error):
                let alert = UIAlertController(title: "导出失败", message: Self.describeError(error), preferredStyle: .alert)
                alert.addAction(UIAlertAction(title: "好", style: .default))
                self.present(alert, animated: !UIAccessibility.isReduceMotionEnabled)
            }
        }
    }

    private func presentExportUI(url: URL, shareSheet: Bool) {
        if shareSheet {
            let activity = UIActivityViewController(activityItems: [url], applicationActivities: nil)
            if let popover = activity.popoverPresentationController {
                popover.sourceView = view
                popover.sourceRect = CGRect(x: view.bounds.midX, y: view.bounds.midY, width: 1, height: 1)
            }
            present(activity, animated: !UIAccessibility.isReduceMotionEnabled)
        } else {
            let picker = UIDocumentPickerViewController(forExporting: [url], asCopy: true)
            picker.delegate = self
            present(picker, animated: !UIAccessibility.isReduceMotionEnabled)
        }
    }

    private static func describeError(_ error: Error) -> String {
        #if ARCA_REAL_ENGINE
        return ArcaEngineErrorFormatter.message(for: error)
        #else
        return error.localizedDescription
        #endif
    }

    // MARK: - Plan Sections Helper

    private enum PlanSection {
        case header
        case resources
        case extensions
        case findings
        case execute
    }

    private func planSections(for vm: ArcaSigningPlanViewModel) -> [PlanSection] {
        var list: [PlanSection] = [.header, .resources]
        if !vm.extensions.isEmpty { list.append(.extensions) }
        if !vm.findings.isEmpty { list.append(.findings) }
        list.append(.execute)
        return list
    }

    // MARK: - UITableViewDataSource

    override func numberOfSections(in tableView: UITableView) -> Int {
        switch phase {
        case .loading, .signing:
            return 1
        case .error:
            return 2
        case .plan(let vm):
            return planSections(for: vm).count
        case .signed:
            return 2
        }
    }

    override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        switch phase {
        case .loading, .signing:
            return 1
        case .error:
            return section == 0 ? 1 : 2
        case .plan(let vm):
            switch planSections(for: vm)[section] {
            case .header:
                return 1
            case .resources:
                return vm.appGroupsSummary == nil ? 6 : 7
            case .extensions:
                return vm.extensions.count
            case .findings:
                return vm.findings.count + (vm.requiresDegradationConsent ? 1 : 0)
            case .execute:
                return 2
            }
        case .signed:
            return section == 0 ? 6 : 3
        }
    }

    override func tableView(_ tableView: UITableView, titleForHeaderInSection section: Int) -> String? {
        switch phase {
        case .loading:
            return "只读预检"
        case .signing:
            return "正在签名"
        case .error:
            return section == 0 ? "未通过预检" : "操作"
        case .plan(let vm):
            switch planSections(for: vm)[section] {
            case .header: return "待签名应用"
            case .resources: return "资源与写入影响预检"
            case .extensions: return "应用扩展（可按需排除，不重解包）"
            case .findings: return "权限与降级审查"
            case .execute: return nil
            }
        case .signed:
            return section == 0 ? "签名与完整性校验结果" : "导出产物"
        }
    }

    override func tableView(_ tableView: UITableView, titleForFooterInSection section: Int) -> String? {
        switch phase {
        case .loading:
            return "预检阶段严格只读，不会修改 Apple 开发者账户、证书或 App ID。"
        case .signing:
            return "正在执行签名与零拷贝代码页哈希校验，详情可在顶部状态胶囊查看。"
        case .plan(let vm):
            switch planSections(for: vm)[section] {
            case .resources:
                return vm.usedCachedMaterials
                    ? "已命中本机签名材料缓存（0 次网络请求）。若远端资源变化，可点击下方「强制在线刷新预检」。"
                    : "以上为本次签名的真实影响摘要；仅在您点击下方确认后才会执行账户写入。"
            case .execute:
                if vm.hasBlockers {
                    return "存在安全拦截权限，已阻止签名。"
                }
                if vm.quotaBlocksRegistration {
                    return "App ID 剩余额度不足，已阻止写入。可尝试在上方排除部分扩展后重新预检。"
                }
                if vm.requiresDegradationConsent && !vm.allowDegradations {
                    return "请先在上方「权限与降级审查」中确认权限降级开关，再执行签名。"
                }
                return "P05 仅完成本地签名与校验；应用安装与运行需在后续 P06 或导出后分别验收。"
            default:
                return nil
            }
        case .signed:
            if section == 1 {
                return "签名、安装、运行须分别验收。导出的 IPA 已通过 p5_pack_verified 流式 SHA-256 与 CRC 校验。"
            }
            return nil
        default:
            return nil
        }
    }

    override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        switch phase {
        case .loading(let text):
            return spinnerCell(text: text)

        case .signing(let vm):
            return spinnerCell(text: "正在为「\(vm.appDisplayName)」执行本地签名与校验…")

        case .error(let msg):
            let cell = tableView.dequeueReusableCell(withIdentifier: "SignRow", for: indexPath)
            cell.backgroundColor = ArcaTheme.groupedSurfaceBackground
            cell.accessoryView = nil
            cell.accessoryType = .none
            if indexPath.section == 0 {
                cell.selectionStyle = .none
                var cfg = UIListContentConfiguration.cell()
                cfg.text = msg
                cfg.textProperties.color = ArcaTheme.errorStatus
                cfg.textProperties.numberOfLines = 0
                cfg.textProperties.font = ArcaTheme.font(for: .subheadline)
                cell.contentConfiguration = cfg
                return cell
            }
            cell.selectionStyle = .default
            var cfg = UIListContentConfiguration.cell()
            cfg.textProperties.alignment = .center
            cfg.textProperties.font = ArcaTheme.font(for: .body, weight: .semibold)
            if indexPath.row == 0 {
                cfg.text = "重新执行预检"
                cfg.textProperties.color = ArcaTheme.accent
            } else {
                cfg.text = "关闭"
                cfg.textProperties.color = ArcaTheme.secondaryText
            }
            cell.contentConfiguration = cfg
            return cell

        case .plan(let vm):
            return planCell(vm: vm, indexPath: indexPath)

        case .signed(let res):
            return signedCell(res: res, indexPath: indexPath)
        }
    }

    private func spinnerCell(text: String) -> UITableViewCell {
        let cell = UITableViewCell(style: .default, reuseIdentifier: nil)
        cell.backgroundColor = ArcaTheme.groupedSurfaceBackground
        cell.selectionStyle = .none
        let indicator = UIActivityIndicatorView(style: .medium)
        indicator.color = ArcaTheme.accent
        indicator.startAnimating()
        cell.accessoryView = indicator
        var cfg = UIListContentConfiguration.cell()
        cfg.text = text
        cfg.textProperties.color = ArcaTheme.primaryText
        cfg.textProperties.numberOfLines = 0
        cell.contentConfiguration = cfg
        return cell
    }

    private func planCell(vm: ArcaSigningPlanViewModel, indexPath: IndexPath) -> UITableViewCell {
        let sec = planSections(for: vm)[indexPath.section]
        switch sec {
        case .header:
            let cell = tableView.dequeueReusableCell(withIdentifier: SigningAppHeaderCell.reuseID, for: indexPath) as! SigningAppHeaderCell
            cell.configure(plan: vm)
            return cell

        case .resources:
            let cell = tableView.dequeueReusableCell(withIdentifier: "SignRow", for: indexPath)
            cell.backgroundColor = ArcaTheme.groupedSurfaceBackground
            cell.selectionStyle = .none
            cell.accessoryView = nil
            cell.accessoryType = .none

            var rows: [(String, String, UIColor)] = [
                ("开发者团队", "\(vm.teamID) · \(vm.teamTierLabel)", ArcaTheme.secondaryText),
                ("目标设备", vm.deviceSummary, vm.needsDeviceRegistration ? ArcaTheme.warningStatus : ArcaTheme.secondaryText),
                ("签名证书", vm.certificateSummary, vm.needsNewCertificate ? ArcaTheme.warningStatus : ArcaTheme.successStatus),
                ("App IDs 额度", vm.quotaSummary, vm.quotaBlocksRegistration ? ArcaTheme.errorStatus : ArcaTheme.secondaryText),
                ("描述文件", vm.profilesSummary, ArcaTheme.secondaryText),
                ("映射标识符", vm.mappedRootBundleID, ArcaTheme.secondaryText),
            ]
            if let groups = vm.appGroupsSummary {
                rows.insert(("App Groups", groups, ArcaTheme.secondaryText), at: 4)
            }
            let row = rows[indexPath.row]
            var cfg = UIListContentConfiguration.subtitleCell()
            cfg.text = row.0
            cfg.textProperties.font = ArcaTheme.font(for: .subheadline, weight: .semibold)
            cfg.textProperties.color = ArcaTheme.primaryText
            cfg.secondaryText = row.1
            cfg.secondaryTextProperties.font = ArcaTheme.font(for: .footnote)
            cfg.secondaryTextProperties.color = row.2
            cfg.secondaryTextProperties.numberOfLines = 0
            cell.contentConfiguration = cfg
            return cell

        case .extensions:
            let ext = vm.extensions[indexPath.row]
            let cell = tableView.dequeueReusableCell(withIdentifier: "SignRow", for: indexPath)
            cell.backgroundColor = ArcaTheme.groupedSurfaceBackground
            cell.selectionStyle = .none
            cell.accessoryType = .none

            let toggle = UISwitch()
            toggle.onTintColor = ArcaTheme.accent
            toggle.isOn = !ext.isExcluded
            toggle.tag = indexPath.row
            toggle.addTarget(self, action: #selector(extensionSwitchChanged(_:)), for: .valueChanged)
            cell.accessoryView = toggle

            var cfg = UIListContentConfiguration.subtitleCell()
            cfg.text = "\(ext.displayName) · \(ext.typeLabel)"
            cfg.textProperties.font = ArcaTheme.font(for: .subheadline, weight: .semibold)
            cfg.textProperties.color = ext.isExcluded ? ArcaTheme.tertiaryText : ArcaTheme.primaryText
            cfg.secondaryText = (ext.isCoreLikely ? "[核心能力] " : "") + ext.impactSummary
            cfg.secondaryTextProperties.font = ArcaTheme.font(for: .caption1)
            cfg.secondaryTextProperties.color = ext.isCoreLikely ? ArcaTheme.warningStatus : ArcaTheme.secondaryText
            cfg.secondaryTextProperties.numberOfLines = 0
            cell.contentConfiguration = cfg
            return cell

        case .findings:
            let cell = tableView.dequeueReusableCell(withIdentifier: "SignRow", for: indexPath)
            cell.backgroundColor = ArcaTheme.groupedSurfaceBackground
            cell.selectionStyle = .none
            cell.accessoryType = .none

            if indexPath.row == vm.findings.count {
                let toggle = UISwitch()
                toggle.onTintColor = ArcaTheme.accent
                toggle.isOn = allowDegradations
                toggle.addTarget(self, action: #selector(degradationConsentChanged(_:)), for: .valueChanged)
                cell.accessoryView = toggle

                var cfg = UIListContentConfiguration.subtitleCell()
                cfg.text = "确认可选权限降级"
                cfg.textProperties.font = ArcaTheme.font(for: .subheadline, weight: .semibold)
                cfg.textProperties.color = ArcaTheme.warningStatus
                cfg.secondaryText = "开启后允许移除当前账户无法签发的可选权限并继续签名"
                cfg.secondaryTextProperties.font = ArcaTheme.font(for: .caption1)
                cfg.secondaryTextProperties.color = ArcaTheme.secondaryText
                cfg.secondaryTextProperties.numberOfLines = 0
                cell.contentConfiguration = cfg
                return cell
            }

            let finding = vm.findings[indexPath.row]
            cell.accessoryView = nil
            var cfg = UIListContentConfiguration.subtitleCell()
            cfg.text = "[\(finding.dispositionLabel)] \(finding.key)"
            cfg.textProperties.font = ArcaTheme.font(for: .subheadline, weight: .semibold)
            cfg.textProperties.color = finding.isBlocker
                ? ArcaTheme.errorStatus
                : (finding.requiresDegradationConsent ? ArcaTheme.warningStatus : ArcaTheme.primaryText)
            cfg.secondaryText = "\(finding.componentName)：\(finding.reason)"
            cfg.secondaryTextProperties.font = ArcaTheme.font(for: .caption1)
            cfg.secondaryTextProperties.color = ArcaTheme.secondaryText
            cfg.secondaryTextProperties.numberOfLines = 0
            cell.contentConfiguration = cfg
            return cell

        case .execute:
            let cell = tableView.dequeueReusableCell(withIdentifier: "SignRow", for: indexPath)
            cell.backgroundColor = ArcaTheme.groupedSurfaceBackground
            cell.accessoryView = nil
            cell.accessoryType = .none
            var cfg = UIListContentConfiguration.cell()
            cfg.textProperties.alignment = .center
            cfg.textProperties.font = ArcaTheme.font(for: .body, weight: .semibold)
            if indexPath.row == 0 {
                cfg.text = vm.canProceed ? "确认并执行本地签名" : "当前计划不可执行（请检查拦截或降级开关）"
                cfg.textProperties.color = vm.canProceed ? ArcaTheme.accent : ArcaTheme.tertiaryText
                cell.selectionStyle = vm.canProceed ? .default : .none
            } else {
                cfg.text = "强制在线刷新预检"
                cfg.textProperties.color = ArcaTheme.secondaryText
                cell.selectionStyle = .default
            }
            cell.contentConfiguration = cfg
            return cell
        }
    }

    private func signedCell(res: ArcaSignedResultViewModel, indexPath: IndexPath) -> UITableViewCell {
        let cell = tableView.dequeueReusableCell(withIdentifier: "SignRow", for: indexPath)
        cell.backgroundColor = ArcaTheme.groupedSurfaceBackground
        cell.accessoryView = nil
        cell.accessoryType = .none

        if indexPath.section == 0 {
            cell.selectionStyle = .none
            let expiryText: String = {
                guard let date = res.earliestExpiry else { return "未知" }
                return DateFormatter.localizedString(from: date, dateStyle: .medium, timeStyle: .short)
            }()
            let rows: [(String, String)] = [
                ("应用名称", res.appDisplayName),
                ("签名标识符", res.mappedRootBundleID),
                ("完整性校验", "通过 · \(res.verifiedMachOCount) 个 Mach-O / \(res.verifiedComponentCount) 个组件"),
                ("阶段耗时", "解包 \(res.unpackMs)ms · 预检 \(res.preflightMs)ms · 签名 \(res.signMs)ms · 校验 \(res.verifyMs)ms"),
                ("网络请求", res.usedCachedMaterials ? "命中本机缓存（0 次）" : "Anisette \(res.anisetteCalls) 次 · Apple \(res.appleCalls) 次"),
                ("描述文件到期", expiryText),
            ]
            var cfg = UIListContentConfiguration.subtitleCell()
            cfg.text = rows[indexPath.row].0
            cfg.textProperties.font = ArcaTheme.font(for: .subheadline, weight: .semibold)
            cfg.textProperties.color = ArcaTheme.primaryText
            cfg.secondaryText = rows[indexPath.row].1
            cfg.secondaryTextProperties.font = ArcaTheme.font(for: .footnote)
            cfg.secondaryTextProperties.color = indexPath.row == 2 ? ArcaTheme.successStatus : ArcaTheme.secondaryText
            cfg.secondaryTextProperties.numberOfLines = 0
            cell.contentConfiguration = cfg
            return cell
        }

        cell.selectionStyle = .default
        var cfg = UIListContentConfiguration.cell()
        cfg.textProperties.alignment = .center
        cfg.textProperties.font = ArcaTheme.font(for: .body, weight: .semibold)
        switch indexPath.row {
        case 0:
            cfg.text = "导出已签名 IPA 到“文件”"
            cfg.textProperties.color = ArcaTheme.accent
        case 1:
            cfg.text = "通过系统分享面板发送 IPA"
            cfg.textProperties.color = ArcaTheme.primaryText
        default:
            cfg.text = "清理临时工作区并关闭"
            cfg.textProperties.color = ArcaTheme.secondaryText
        }
        cell.contentConfiguration = cfg
        return cell
    }

    // MARK: - Actions

    @objc private func extensionSwitchChanged(_ sender: UISwitch) {
        guard case .plan(let vm) = phase, vm.extensions.indices.contains(sender.tag) else { return }
        let folder = vm.extensions[sender.tag].folderName
        if sender.isOn {
            excludedExtensions.remove(folder)
        } else {
            excludedExtensions.insert(folder)
        }
        ArcaTheme.selectionHaptic()
        rebuildPlan(forceOnline: false)
    }

    @objc private func degradationConsentChanged(_ sender: UISwitch) {
        allowDegradations = sender.isOn
        ArcaTheme.selectionHaptic()
        rebuildPlan(forceOnline: false)
    }

    override func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)

        switch phase {
        case .error:
            guard indexPath.section == 1 else { return }
            if indexPath.row == 0 {
                startPreflight(forceOnline: true)
            } else {
                closeTapped()
            }

        case .plan(let vm):
            let sec = planSections(for: vm)[indexPath.section]
            guard sec == .execute else { return }
            if indexPath.row == 0 {
                guard vm.canProceed else { return }
                confirmAndExecute(plan: vm)
            } else {
                rebuildPlan(forceOnline: true)
            }

        case .signed(let res):
            guard indexPath.section == 1 else { return }
            switch indexPath.row {
            case 0:
                exportSignedIPA(planID: res.planID, shareSheet: false)
            case 1:
                exportSignedIPA(planID: res.planID, shareSheet: true)
            default:
                closeTapped()
            }

        case .loading, .signing:
            break
        }
    }
}

// MARK: - App Identity Header Cell

@MainActor
private final class SigningAppHeaderCell: UITableViewCell {
    static let reuseID = "SigningAppHeaderCell"

    private let iconView = UIImageView()
    private let titleLabel = ArcaTheme.label(style: .headline, weight: .semibold, color: ArcaTheme.primaryText, lines: 1)
    private let bundleLabel = ArcaTheme.label(style: .caption1, color: ArcaTheme.secondaryText, lines: 2)
    private let metaLabel = ArcaTheme.label(style: .caption2, color: ArcaTheme.tertiaryText, lines: 1)

    override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
        super.init(style: style, reuseIdentifier: reuseIdentifier)
        selectionStyle = .none
        backgroundColor = ArcaTheme.groupedSurfaceBackground

        iconView.translatesAutoresizingMaskIntoConstraints = false
        iconView.contentMode = .scaleAspectFill
        iconView.layer.cornerRadius = 13
        iconView.layer.cornerCurve = .continuous
        iconView.clipsToBounds = true
        iconView.backgroundColor = ArcaTheme.subtleFill

        let stack = UIStackView(arrangedSubviews: [titleLabel, bundleLabel, metaLabel])
        stack.translatesAutoresizingMaskIntoConstraints = false
        stack.axis = .vertical
        stack.spacing = 3

        contentView.addSubview(iconView)
        contentView.addSubview(stack)

        NSLayoutConstraint.activate([
            iconView.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: 16),
            iconView.centerYAnchor.constraint(equalTo: contentView.centerYAnchor),
            iconView.widthAnchor.constraint(equalToConstant: 54),
            iconView.heightAnchor.constraint(equalToConstant: 54),

            stack.leadingAnchor.constraint(equalTo: iconView.trailingAnchor, constant: 14),
            stack.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -16),
            stack.topAnchor.constraint(equalTo: contentView.topAnchor, constant: 14),
            stack.bottomAnchor.constraint(equalTo: contentView.bottomAnchor, constant: -14),
        ])
    }

    required init?(coder: NSCoder) {
        fatalError("Programmatic UIKit only")
    }

    func configure(plan: ArcaSigningPlanViewModel) {
        if let path = plan.appIconPath, let img = UIImage(contentsOfFile: path) {
            iconView.image = img
            iconView.contentMode = .scaleAspectFill
        } else {
            let cfg = UIImage.SymbolConfiguration(pointSize: 22, weight: .medium)
            iconView.image = UIImage(systemName: "app.dashed", withConfiguration: cfg)
            iconView.tintColor = ArcaTheme.secondaryText
            iconView.contentMode = .center
        }
        titleLabel.text = plan.appDisplayName
        bundleLabel.text = plan.originalRootBundleID
        let ver = plan.appVersion.map { "v\($0) · " } ?? ""
        metaLabel.text = "\(ver)SHA-256 \(plan.ipaSHA256Prefix)…"
    }
}
