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
        case signing(ArcaSigningPlanViewModel, directInstall: Bool)
        case signed(ArcaSignedResultViewModel, installedOnDevice: Bool)
    }

    private var phase: Phase = .loading(L("Unpacking and checking signing plan…"))
    private var excludedExtensions: Set<String> = []
    private var allowDegradations = false
    private var customization = ArcaSigningCustomization()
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
        title = L("Signing Preflight")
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
        tableView.register(UITableViewCell.self, forCellReuseIdentifier: "SignSwitch")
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
            phase = .error(L("The signing engine is not available in this build."))
            tableView.reloadData()
            return
        }
        phase = .loading(forceOnline ? L("Refreshing developer resources online…") : L("Unpacking and checking signing plan…"))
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
                self.customization = vm.customization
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
        phase = .loading(L("Updating signing plan…"))
        tableView.reloadData()

        engine.rebuildSigningPlan(
            excludedExtensionFolders: excludedExtensions,
            allowDegradations: allowDegradations,
            forceOnline: forceOnline
        ) { [weak self] result in
            guard let self else { return }
            switch result {
            case .success(let vm):
                self.customization = vm.customization
                self.phase = .plan(vm)
                self.tableView.reloadData()
            case .failure(let error):
                self.phase = .error(Self.describeError(error))
                self.tableView.reloadData()
            }
        }
    }

    private func applyCustomization(_ updated: ArcaSigningCustomization) {
        guard let engine = environment.realEngine else { return }
        customization = updated
        phase = .loading(L("Applying package options…"))
        tableView.reloadData()

        engine.applySigningCustomization(
            updated,
            excludedExtensionFolders: excludedExtensions,
            allowDegradations: allowDegradations,
            forceOnline: false
        ) { [weak self] result in
            guard let self else { return }
            switch result {
            case .success(let vm):
                self.excludedExtensions = Set(vm.extensions.filter { $0.isExcluded }.map { $0.folderName })
                self.allowDegradations = vm.allowDegradations
                self.customization = vm.customization
                self.phase = .plan(vm)
                self.tableView.reloadData()
            case .failure(let error):
                self.phase = .error(Self.describeError(error))
                self.tableView.reloadData()
            }
        }
    }

    private func confirmAndExecute(plan: ArcaSigningPlanViewModel, directInstall: Bool) {
        var replacing = environment.store.installedApps.contains { $0.id == plan.mappedRootBundleID }
        #if ARCA_REAL_ENGINE
        replacing = replacing || ArcaManagedAppStore.hasArchive(forBundleID: plan.mappedRootBundleID)
        #endif
        if directInstall && replacing && GeneralPreferences.blockDuplicates {
            let alert = UIAlertController(title: L("Duplicate Installs"), message: L("This app is already installed or archived. Change Duplicate Installs in General to replace it."), preferredStyle: .alert)
            alert.addAction(UIAlertAction(title: L("OK"), style: .default))
            present(alert, animated: true)
            return
        }
        if directInstall, !GeneralPreferences.confirmInstall, !replacing,
           !plan.willPerformAccountWrites, plan.writeImpactBullets.isEmpty,
           !plan.requiresDegradationConsent, !plan.allowDegradations, plan.canProceed {
            runSigning(plan: plan, directInstall: true)
            return
        }

        let impactText: String
        if plan.willPerformAccountWrites {
            impactText = L("The following changes will be made to your Apple Developer account:") + "\n• "
                + plan.writeImpactBullets.joined(separator: "\n• ")
                + "\n\n" + L("Existing certificates are never revoked automatically.")
        } else {
            impactText = directInstall
                ? L("Reuses cached signing materials (0 account writes) and installs directly to your Home Screen.")
                : L("Reuses cached signing materials (0 account writes) and verifies the signed IPA locally.")
        }

        let titleText: String
        if directInstall {
            titleText = plan.willPerformAccountWrites ? L("Confirm & Install?") : L("Install to This iPhone?")
        } else {
            titleText = plan.willPerformAccountWrites ? L("Confirm & Sign?") : L("Sign Locally?")
        }

        var message = impactText
        if directInstall && replacing { message += "\n\n" + L("This install can replace an existing app or renewal archive.") }
        if directInstall && !GeneralPreferences.archiveNewApps && !replacing {
            message += "\n\n" + L("The original IPA will not be kept for renewal.")
        }
        let alert = UIAlertController(title: titleText, message: message, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: L("Cancel"), style: .cancel))
        alert.addAction(UIAlertAction(title: directInstall ? L("Install") : L("Sign"), style: .default) { [weak self] _ in
            self?.runSigning(plan: plan, directInstall: directInstall)
        })
        present(alert, animated: !UIAccessibility.isReduceMotionEnabled)
    }

    private func runSigning(plan: ArcaSigningPlanViewModel, directInstall: Bool) {
        guard let engine = environment.realEngine else { return }
        ArcaTheme.mediumImpactHaptic()
        phase = .signing(plan, directInstall: directInstall)
        tableView.reloadData()

        let handler: (Result<ArcaSignedResultViewModel, Error>) -> Void = { [weak self] result in
            guard let self else { return }
            switch result {
            case .success(let signedVM):
                ArcaTheme.successNotificationHaptic()
                self.exportedURL = signedVM.exportedIPAURL
                self.phase = .signed(signedVM, installedOnDevice: directInstall)
                self.title = directInstall ? L("Installation Complete") : L("Signing Complete")
                self.tableView.reloadData()
            case .failure(let error):
                self.phase = .error((directInstall ? L("Installation failed:") : L("Signing failed:")) + "\n" + Self.describeError(error))
                self.tableView.reloadData()
            }
        }

        if directInstall {
            engine.installSignedPlan(planID: plan.planID, allowDegradations: allowDegradations, completion: handler)
        } else {
            engine.executeSigningPlan(planID: plan.planID, allowDegradations: allowDegradations, completion: handler)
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
                let alert = UIAlertController(title: L("Export Failed"), message: Self.describeError(error), preferredStyle: .alert)
                alert.addAction(UIAlertAction(title: L("OK"), style: .default))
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
        case customization
        case extensions
        case findings
        case execute
    }

    private func planSections(for vm: ArcaSigningPlanViewModel) -> [PlanSection] {
        var list: [PlanSection] = [.header, .resources, .customization]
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
            case .customization:
                return 3
            case .extensions:
                return vm.extensions.count + 1
            case .findings:
                return vm.findings.count + (vm.requiresDegradationConsent ? 1 : 0)
            case .execute:
                return environment.store.deviceState.hasSavedPairing ? 3 : 2
            }
        case .signed:
            return section == 0 ? 6 : 3
        }
    }

    override func tableView(_ tableView: UITableView, titleForHeaderInSection section: Int) -> String? {
        switch phase {
        case .loading:
            return L("Read-Only Preflight")
        case .signing:
            return L("Signing")
        case .error:
            return section == 0 ? L("Preflight Failed") : L("Actions")
        case .plan(let vm):
            switch planSections(for: vm)[section] {
            case .header: return L("App to Sign")
            case .resources: return L("Resources & Impact")
            case .customization: return L("Package Options")
            case .extensions: return L("App Extensions")
            case .findings: return L("Entitlements Review")
            case .execute: return nil
            }
        case .signed:
            return section == 0 ? L("Verification Summary") : L("Export")
        }
    }

    override func tableView(_ tableView: UITableView, titleForFooterInSection section: Int) -> String? {
        switch phase {
        case .loading:
            return L("Preflight does not change your Apple Developer account, certificates or App IDs.")
        case .signing:
            return "正在执行签名与零拷贝代码页哈希校验，详情可在顶部状态胶囊查看。"
        case .plan(let vm):
            switch planSections(for: vm)[section] {
            case .resources:
                return vm.usedCachedMaterials
                    ? "已命中本机签名材料缓存（0 次网络请求）。若远端资源变化，可点击下方「强制在线刷新预检」。"
                    : "以上为本次签名的真实影响摘要；仅在您点击下方确认后才会执行账户写入。"
            case .customization:
                if !vm.preprocessNotes.isEmpty {
                    return L("Compatibility adjustments: %@", vm.preprocessNotes.joined(separator: " · "))
                }
                return L("Watch companion apps and device model restrictions are stripped automatically.")
            case .execute:
                if vm.hasBlockers {
                    return "存在安全拦截权限，已阻止签名。"
                }
                if vm.quotaBlocksRegistration {
                    if let exp = vm.earliestAppIDExpiry {
                        let secs = max(0, exp.timeIntervalSinceNow)
                        let days = Int(secs / 86_400)
                        let hours = Int((secs.truncatingRemainder(dividingBy: 86_400)) / 3600)
                        let formatted = DateFormatter.localizedString(from: exp, dateStyle: .short, timeStyle: .short)
                        return L("The 7-day App ID limit has been reached. No changes were made. The next slot opens in %lld days and %lld hours (%@). Remove extensions to use fewer slots.", days, hours, formatted)
                    }
                    return L("Not enough App ID slots. No changes were made. Remove extensions and try preflight again.")
                }
                if vm.requiresDegradationConsent && !vm.allowDegradations {
                    return "请先在上方「权限与降级审查」中确认权限降级开关，再执行签名。"
                }
                return environment.store.deviceState.hasSavedPairing
                    ? "支持直接安装到本机桌面，也可仅导出已签名 IPA。"
                    : "尚未配对本机时仅支持本地签名并导出 IPA；完成设备配对后可直接安装到桌面。"
            default:
                return nil
            }
        case .signed(_, let installed):
            if section == 1 {
                return installed
                    ? "应用已安装到桌面。如有需要也可导出已签名 IPA 副本。"
                    : "签名、安装、运行须分别验收。导出的 IPA 已通过 p5_pack_verified 流式 SHA-256 与 CRC 校验。"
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

        case .signing(let vm, let directInstall):
            return spinnerCell(text: directInstall
                ? L("Signing and installing %@…", vm.appDisplayName)
                : L("Signing and verifying %@…", vm.appDisplayName))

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
                cfg.text = L("Retry Preflight")
                cfg.textProperties.color = ArcaTheme.accent
            } else {
                cfg.text = L("Close")
                cfg.textProperties.color = ArcaTheme.secondaryText
            }
            cell.contentConfiguration = cfg
            return cell

        case .plan(let vm):
            return planCell(vm: vm, indexPath: indexPath)

        case .signed(let res, let installed):
            return signedCell(res: res, installed: installed, indexPath: indexPath)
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
                (L("Developer Team"), "\(vm.teamID) · \(vm.teamTierLabel)", ArcaTheme.secondaryText),
                (L("Target Device"), vm.deviceSummary, vm.needsDeviceRegistration ? ArcaTheme.warningStatus : ArcaTheme.secondaryText),
                (L("Signing Certificate"), vm.certificateSummary, vm.needsNewCertificate ? ArcaTheme.warningStatus : ArcaTheme.successStatus),
                (L("App IDs Quota"), vm.quotaSummary, vm.quotaBlocksRegistration ? ArcaTheme.errorStatus : ArcaTheme.secondaryText),
                (L("Provisioning Profiles"), vm.profilesSummary, ArcaTheme.secondaryText),
                (L("Mapped Bundle ID"), vm.mappedRootBundleID, ArcaTheme.secondaryText),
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

        case .customization:
            let isSwitch = (indexPath.row == 2)
            let cell = tableView.dequeueReusableCell(withIdentifier: isSwitch ? "SignSwitch" : "SignRow", for: indexPath)
            cell.backgroundColor = ArcaTheme.groupedSurfaceBackground
            if !isSwitch {
                cell.accessoryView = nil
            }
            cell.accessoryType = .none
            cell.selectionStyle = isSwitch ? .none : .default
            var cfg = UIListContentConfiguration.valueCell()
            cfg.textProperties.color = ArcaTheme.primaryText
            cfg.secondaryTextProperties.color = ArcaTheme.secondaryText
            switch indexPath.row {
            case 0:
                cfg.text = L("Custom App Name")
                let name = customization.customDisplayName?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                cfg.secondaryText = name.isEmpty ? L("Original") : name
                cell.accessoryType = .disclosureIndicator
            case 1:
                cfg.text = L("Bundle ID Suffix")
                let suffix = customization.bundleIDSuffix?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                cfg.secondaryText = suffix.isEmpty ? L("None") : ".\(suffix)"
                cell.accessoryType = .disclosureIndicator
            default:
                cfg.text = L("Enable Files App Sharing")
                let toggle = ArcaTheme.reusableSwitch(in: cell)
                toggle.isOn = customization.enableFileSharing
                toggle.addTarget(self, action: #selector(fileSharingSwitchChanged(_:)), for: .valueChanged)
            }
            cell.contentConfiguration = cfg
            return cell

        case .extensions:
            if indexPath.row == 0 {
                let cell = tableView.dequeueReusableCell(withIdentifier: "SignRow", for: indexPath)
                cell.backgroundColor = ArcaTheme.groupedSurfaceBackground
                cell.selectionStyle = .default
                cell.accessoryView = nil
                cell.accessoryType = .none
                let keptCount = vm.extensions.filter { !$0.isExcluded }.count
                var cfg = UIListContentConfiguration.cell()
                cfg.textProperties.alignment = .center
                cfg.textProperties.font = ArcaTheme.font(for: .subheadline, weight: .semibold)
                if keptCount > 0 {
                    cfg.text = L("Remove All Extensions (Save %lld App IDs)", keptCount)
                    cfg.textProperties.color = ArcaTheme.accent
                } else {
                    cfg.text = L("Keep All Extensions")
                    cfg.textProperties.color = ArcaTheme.secondaryText
                }
                cell.contentConfiguration = cfg
                return cell
            }

            let extIndex = indexPath.row - 1
            let ext = vm.extensions[extIndex]
            let cell = tableView.dequeueReusableCell(withIdentifier: "SignSwitch", for: indexPath)
            cell.backgroundColor = ArcaTheme.groupedSurfaceBackground
            cell.selectionStyle = .none
            cell.accessoryType = .none

            let toggle = ArcaTheme.reusableSwitch(in: cell)
            toggle.isOn = !ext.isExcluded
            toggle.tag = extIndex
            toggle.addTarget(self, action: #selector(extensionSwitchChanged(_:)), for: .valueChanged)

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
            let isConsentRow = (indexPath.row == vm.findings.count)
            let cell = tableView.dequeueReusableCell(withIdentifier: isConsentRow ? "SignSwitch" : "SignRow", for: indexPath)
            cell.backgroundColor = ArcaTheme.groupedSurfaceBackground
            cell.selectionStyle = .none
            cell.accessoryType = .none

            if isConsentRow {
                let toggle = ArcaTheme.reusableSwitch(in: cell)
                toggle.isOn = allowDegradations
                toggle.addTarget(self, action: #selector(degradationConsentChanged(_:)), for: .valueChanged)

                var cfg = UIListContentConfiguration.subtitleCell()
                cfg.text = L("Allow Optional Entitlement Removal")
                cfg.textProperties.font = ArcaTheme.font(for: .subheadline, weight: .semibold)
                cfg.textProperties.color = ArcaTheme.warningStatus
                cfg.secondaryText = L("Remove unsupported optional entitlements for this account and continue.")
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
            let canDirectInstall = environment.store.deviceState.hasSavedPairing
            var cfg = UIListContentConfiguration.cell()
            cfg.textProperties.alignment = .center
            cfg.textProperties.font = ArcaTheme.font(for: .body, weight: .semibold)
            if canDirectInstall {
                if indexPath.row == 0 {
                    cfg.text = vm.canProceed ? L("Sign & Install to iPhone") : L("Plan Blocked (Check Findings Above)")
                    cfg.textProperties.color = vm.canProceed ? ArcaTheme.accent : ArcaTheme.tertiaryText
                    cell.selectionStyle = vm.canProceed ? .default : .none
                } else if indexPath.row == 1 {
                    cfg.text = L("Sign & Export IPA Only")
                    cfg.textProperties.color = vm.canProceed ? ArcaTheme.primaryText : ArcaTheme.tertiaryText
                    cell.selectionStyle = vm.canProceed ? .default : .none
                } else {
                    cfg.text = L("Force Online Preflight")
                    cfg.textProperties.color = ArcaTheme.secondaryText
                    cell.selectionStyle = .default
                }
            } else {
                if indexPath.row == 0 {
                    cfg.text = vm.canProceed ? L("Confirm & Sign Locally") : L("Plan Blocked (Check Findings Above)")
                    cfg.textProperties.color = vm.canProceed ? ArcaTheme.accent : ArcaTheme.tertiaryText
                    cell.selectionStyle = vm.canProceed ? .default : .none
                } else {
                    cfg.text = L("Force Online Preflight")
                    cfg.textProperties.color = ArcaTheme.secondaryText
                    cell.selectionStyle = .default
                }
            }
            cell.contentConfiguration = cfg
            return cell
        }
    }

    private func signedCell(res: ArcaSignedResultViewModel, installed: Bool, indexPath: IndexPath) -> UITableViewCell {
        let cell = tableView.dequeueReusableCell(withIdentifier: "SignRow", for: indexPath)
        cell.backgroundColor = ArcaTheme.groupedSurfaceBackground
        cell.accessoryView = nil
        cell.accessoryType = .none

        if indexPath.section == 0 {
            cell.selectionStyle = .none
            let expiryText: String = {
                guard let date = res.earliestExpiry else { return L("Unknown") }
                return DateFormatter.localizedString(from: date, dateStyle: .medium, timeStyle: .short)
            }()
            let rows: [(String, String)] = [
                (L("App Name"), res.appDisplayName),
                (L("Mapped Bundle ID"), res.mappedRootBundleID),
                (L("Integrity Check"), L("Passed · %lld Mach-O / %lld components", res.verifiedMachOCount, res.verifiedComponentCount)),
                (L("Timing"), "Unpack \(res.unpackMs)ms · Preflight \(res.preflightMs)ms · Sign \(res.signMs)ms · Verify \(res.verifyMs)ms"),
                (L("Network Calls"), res.usedCachedMaterials ? L("Cached (0 calls)") : "Anisette \(res.anisetteCalls) · Apple \(res.appleCalls)"),
                (L("Profile Expiry"), expiryText),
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
            cfg.text = L("Export Signed IPA to Files")
            cfg.textProperties.color = ArcaTheme.accent
        case 1:
            cfg.text = L("Share Signed IPA")
            cfg.textProperties.color = ArcaTheme.primaryText
        default:
            cfg.text = L("Clean Up & Close")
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

    @objc private func fileSharingSwitchChanged(_ sender: UISwitch) {
        ArcaTheme.selectionHaptic()
        var next = customization
        next.enableFileSharing = sender.isOn
        applyCustomization(next)
    }

    private func promptCustomDisplayName(currentAppName: String) {
        let alert = UIAlertController(
            title: L("Custom App Name"),
            message: L("Leave blank to keep the original app name."),
            preferredStyle: .alert
        )
        alert.addTextField { tf in
            tf.placeholder = currentAppName
            tf.text = self.customization.customDisplayName
            tf.clearButtonMode = .whileEditing
        }
        alert.addAction(UIAlertAction(title: L("Cancel"), style: .cancel))
        alert.addAction(UIAlertAction(title: L("Save"), style: .default) { [weak self, weak alert] _ in
            guard let self else { return }
            let text = alert?.textFields?.first?.text?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            var next = self.customization
            next.customDisplayName = text.isEmpty ? nil : text
            if next != self.customization {
                self.applyCustomization(next)
            }
        })
        present(alert, animated: !UIAccessibility.isReduceMotionEnabled)
    }

    private func promptBundleIDSuffix() {
        let alert = UIAlertController(
            title: L("Bundle ID Suffix"),
            message: L("Add a short ASCII suffix (e.g. 2 or alt) to install side-by-side with another copy. Leave blank to keep original."),
            preferredStyle: .alert
        )
        alert.addTextField { tf in
            tf.placeholder = "alt"
            tf.text = self.customization.bundleIDSuffix
            tf.autocapitalizationType = .none
            tf.autocorrectionType = .no
            tf.keyboardType = .asciiCapable
            tf.clearButtonMode = .whileEditing
        }
        alert.addAction(UIAlertAction(title: L("Cancel"), style: .cancel))
        alert.addAction(UIAlertAction(title: L("Save"), style: .default) { [weak self, weak alert] _ in
            guard let self else { return }
            let raw = alert?.textFields?.first?.text?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let filtered = String(raw.unicodeScalars.filter { scalar in
                guard scalar.isASCII else { return false }
                let ch = Character(scalar)
                return ch.isLetter || ch.isNumber || ch == "-"
            }).trimmingCharacters(in: CharacterSet(charactersIn: "-"))
            var next = self.customization
            next.bundleIDSuffix = filtered.isEmpty ? nil : String(filtered.prefix(24))
            if next != self.customization {
                self.applyCustomization(next)
            }
        })
        present(alert, animated: !UIAccessibility.isReduceMotionEnabled)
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
            if sec == .customization {
                if indexPath.row == 0 {
                    promptCustomDisplayName(currentAppName: vm.appDisplayName)
                } else if indexPath.row == 1 {
                    promptBundleIDSuffix()
                }
                return
            }
            if sec == .extensions && indexPath.row == 0 {
                let keptCount = vm.extensions.filter { !$0.isExcluded }.count
                if keptCount > 0 {
                    excludedExtensions = Set(vm.extensions.map(\.folderName))
                } else {
                    excludedExtensions.removeAll()
                }
                ArcaTheme.selectionHaptic()
                rebuildPlan(forceOnline: false)
                return
            }
            guard sec == .execute else { return }
            let canDirectInstall = environment.store.deviceState.hasSavedPairing
            if canDirectInstall {
                if indexPath.row == 0 {
                    guard vm.canProceed else { return }
                    confirmAndExecute(plan: vm, directInstall: true)
                } else if indexPath.row == 1 {
                    guard vm.canProceed else { return }
                    confirmAndExecute(plan: vm, directInstall: false)
                } else {
                    rebuildPlan(forceOnline: true)
                }
            } else {
                if indexPath.row == 0 {
                    guard vm.canProceed else { return }
                    confirmAndExecute(plan: vm, directInstall: false)
                } else {
                    rebuildPlan(forceOnline: true)
                }
            }

        case .signed(let res, _):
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
