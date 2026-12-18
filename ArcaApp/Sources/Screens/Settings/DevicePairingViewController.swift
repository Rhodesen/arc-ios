import UIKit
import UniformTypeIdentifiers

/// Keep connection feedback beside the action, independent of the transient task capsule.
@MainActor
final class DevicePairingViewController: UITableViewController, UIDocumentPickerDelegate {

    private enum Section: Int, CaseIterable {
        case deviceStatus
        case pairingActions
        case connectionAndRecord
    }

    private enum StatusRow {
        case overview
        case inlineError(String)
        case udid(String)
    }

    private enum ActionRow {
        case selfPair
        case importFile
        case exportFile
    }

    private enum ManagementRow {
        case endpoint
        case deleteRecord
    }

    private let environment: ArcaEnvironment
    private var observerID: UUID?
    private var pendingExportDir: URL?

    private enum TestState: Equatable {
        case idle, needsTest, starting, running
        case passed(String)
        case failed(String)

        var inProgress: Bool { self == .starting || self == .running }
    }

    private var testState: TestState = .idle
    private var lastDetail: ArcaPairingDetailSnapshot?
    private var lastConnected: Bool?
    private var copiedUDIDFeedback = false

    init(environment: ArcaEnvironment) {
        self.environment = environment
        super.init(style: .insetGrouped)
    }

    required init?(coder: NSCoder) {
        fatalError("Programmatic UIKit only")
    }

    deinit {
        if let dir = pendingExportDir {
            try? FileManager.default.removeItem(at: dir)
        }
        if let observerID {
            let env = environment
            Task { @MainActor in
                env.removeObserver(observerID)
            }
        }
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        title = L("Device Pairing")
        navigationItem.largeTitleDisplayMode = .never

        view.backgroundColor = ArcaTheme.canvasBackground
        tableView.backgroundColor = ArcaTheme.canvasBackground
        tableView.separatorColor = ArcaTheme.separator
        tableView.sectionHeaderTopPadding = 10
        tableView.register(DevicePairingStatusCell.self, forCellReuseIdentifier: DevicePairingStatusCell.reuseID)
        tableView.register(UITableViewCell.self, forCellReuseIdentifier: "PairRow")

        lastDetail = environment.realEngine?.pairingDetail
        lastConnected = environment.store.deviceState.isConnected
        observerID = environment.addObserver { [weak self] in
            self?.handleStoreUpdate()
        }
    }

    // MARK: - Reactive State Sync

    private func handleStoreUpdate() {
        guard let detail = environment.realEngine?.pairingDetail else { return }
        let connected = environment.store.deviceState.isConnected
        let previous = testState
        switch testState {
        case .starting:
            // Updating the endpoint emits an idle notification before verification starts.
            guard detail.isBusy else { return }
            testState = .running
        case .running:
            if !detail.isBusy {
                finishTest(detail, passed: connected && detail.hasRPPairingRecord)
            }
        default:
            if detail.isBusy || !detail.hasRPPairingRecord {
                testState = .idle
            } else if let lastDetail, lastDetail.hostIP != detail.hostIP || lastDetail.rpPort != detail.rpPort {
                testState = .needsTest
            } else if case .passed = testState, !connected {
                testState = .idle
            } else if case .failed = testState, connected, lastConnected == false {
                testState = .idle
            }
        }
        guard previous != testState || detail != lastDetail || connected != lastConnected else { return }
        lastDetail = detail
        lastConnected = connected
        reloadTableSafelyAfterTransition()
    }

    private func finishTest(_ detail: ArcaPairingDetailSnapshot, passed: Bool) {
        let announcement: String
        if passed {
            let time = DateFormatter.localizedString(from: Date(), dateStyle: .none, timeStyle: .medium)
            announcement = L("Connection verified at %@", time)
            testState = .passed(announcement)
        } else {
            let reason = detail.lastStatusText?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let message = reason.isEmpty ? L("Ensure LocalDevVPN or Surge loopback is active.") : reason
            testState = .failed(message)
            announcement = L("Connection Failed") + ". " + message
        }
        guard viewIfLoaded?.window != nil else { return }
        if GeneralPreferences.haptics {
            UINotificationFeedbackGenerator().notificationOccurred(passed ? .success : .error)
        }
        UIAccessibility.post(notification: .announcement, argument: announcement)
    }

    // MARK: - Section Row Plans

    private func statusRows() -> [StatusRow] {
        var rows: [StatusRow] = [.overview]
        if case .failed(let err) = testState {
            rows.append(.inlineError(err))
        }
        if let detail = environment.realEngine?.pairingDetail,
           detail.hasRPPairingRecord,
           let udid = detail.cachedUDIDMasked,
           !udid.isEmpty {
            rows.append(.udid(udid))
        }
        return rows
    }

    private func actionRows() -> [ActionRow] {
        var rows: [ActionRow] = [.selfPair, .importFile]
        if environment.realEngine?.pairingDetail.hasRPPairingRecord == true {
            rows.append(.exportFile)
        }
        return rows
    }

    private func managementRows() -> [ManagementRow] {
        var rows: [ManagementRow] = [.endpoint]
        if environment.realEngine?.pairingDetail.hasAnyRecord == true {
            rows.append(.deleteRecord)
        }
        return rows
    }

    // MARK: - UITableViewDataSource

    override func tableView(_ tableView: UITableView, titleForHeaderInSection section: Int) -> String? {
        switch Section(rawValue: section) {
        case .deviceStatus: return nil
        case .pairingActions: return L("Pairing Options")
        case .connectionAndRecord: return L("Connection & Records")
        case nil: return nil
        }
    }

    override func numberOfSections(in tableView: UITableView) -> Int {
        environment.realEngine != nil ? Section.allCases.count : 1
    }

    override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        guard let sec = Section(rawValue: section) else { return 0 }
        switch sec {
        case .deviceStatus: return statusRows().count
        case .pairingActions: return actionRows().count
        case .connectionAndRecord: return managementRows().count
        }
    }

    override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        guard let sec = Section(rawValue: indexPath.section) else { return UITableViewCell() }
        let isBusy = environment.realEngine?.pairingDetail.isBusy ?? false
        let hasPairing = environment.realEngine?.pairingDetail.hasRPPairingRecord
            ?? environment.store.deviceState.hasSavedPairing
        let isConnected = environment.store.deviceState.isConnected

        switch sec {
        case .deviceStatus:
            switch statusRows()[indexPath.row] {
            case .overview:
                let cell = tableView.dequeueReusableCell(
                    withIdentifier: DevicePairingStatusCell.reuseID,
                    for: indexPath
                ) as! DevicePairingStatusCell
                var subtitle: String
                var color = ArcaTheme.secondaryText
                var button = L("Test Connection")
                var symbol = "iphone.gen3"
                switch testState {
                case .starting, .running:
                    subtitle = L("Checking this iPhone…")
                    color = ArcaTheme.accent
                    button = L("Testing Connection…")
                case .passed(let result):
                    subtitle = result
                    color = ArcaTheme.successStatus
                    symbol = "checkmark.circle.fill"
                    button = L("Test Again")
                case .failed:
                    subtitle = L("Connection Failed")
                    color = ArcaTheme.errorStatus
                    symbol = "exclamationmark.triangle.fill"
                    button = L("Retry")
                case .needsTest:
                    subtitle = L("Address updated. Test the new connection.")
                case .idle:
                    if isBusy {
                        subtitle = L("Device operation in progress…")
                    } else if !hasPairing {
                        subtitle = environment.realEngine == nil
                            ? L("Not Paired")
                            : L("Pair this iPhone below or import a pairing file.")
                    } else if isConnected {
                        subtitle = "\(L("Connected")) · iOS \(UIDevice.current.systemVersion)"
                        color = ArcaTheme.successStatus
                    } else {
                        subtitle = "\(L("Paired")) · \(L("Not Connected"))"
                    }
                }

                cell.configure(
                    title: L("This iPhone"),
                    subtitle: subtitle,
                    subtitleColor: color,
                    symbol: symbol,
                    buttonTitle: button,
                    canTest: hasPairing && environment.realEngine != nil,
                    isBusy: isBusy,
                    isTesting: testState.inProgress,
                    onTestTapped: { [weak self] in
                        self?.triggerConnectionTest()
                    }
                )
                return cell

            case .inlineError(let message):
                let cell = tableView.dequeueReusableCell(withIdentifier: "PairRow", for: indexPath)
                cell.backgroundColor = ArcaTheme.groupedSurfaceBackground
                cell.selectionStyle = .none
                cell.accessoryType = .none
                var cfg = UIListContentConfiguration.cell()
                cfg.text = message
                cfg.textProperties.color = ArcaTheme.errorStatus
                cfg.textProperties.font = ArcaTheme.font(for: .footnote)
                cfg.textProperties.numberOfLines = 0
                cfg.image = UIImage(systemName: "exclamationmark.circle.fill")
                cfg.imageProperties.tintColor = ArcaTheme.errorStatus
                cfg.imageProperties.reservedLayoutSize = CGSize(width: 20, height: 20)
                cell.contentConfiguration = cfg
                return cell

            case .udid(let udid):
                let cell = tableView.dequeueReusableCell(withIdentifier: "PairRow", for: indexPath)
                cell.backgroundColor = ArcaTheme.groupedSurfaceBackground
                cell.selectionStyle = .default
                cell.accessoryType = .none
                var cfg = UIListContentConfiguration.valueCell()
                cfg.text = "UDID"
                cfg.textProperties.color = ArcaTheme.primaryText
                cfg.secondaryText = copiedUDIDFeedback ? L("Copied") : udid
                cfg.secondaryTextProperties.font = ArcaTheme.monospacedDigitFont(for: .subheadline)
                cfg.secondaryTextProperties.color = copiedUDIDFeedback ? ArcaTheme.accent : ArcaTheme.secondaryText
                cell.contentConfiguration = cfg
                return cell
            }

        case .pairingActions:
            let cell = tableView.dequeueReusableCell(withIdentifier: "PairRow", for: indexPath)
            cell.backgroundColor = ArcaTheme.groupedSurfaceBackground
            cell.selectionStyle = isBusy ? .none : .default
            cell.accessoryType = .disclosureIndicator
            var cfg = UIListContentConfiguration.cell()
            cfg.imageProperties.reservedLayoutSize = CGSize(width: 24, height: 24)
            cfg.imageToTextPadding = 14
            cfg.textProperties.color = ArcaTheme.primaryText
            cfg.imageProperties.tintColor = ArcaTheme.accent

            switch actionRows()[indexPath.row] {
            case .selfPair:
                cfg.text = hasPairing ? L("Re-pair") : L("Pair This iPhone")
                cfg.image = UIImage(systemName: "iphone.radiowaves.left.and.right")
            case .importFile:
                cfg.text = L("Import Pairing File")
                cfg.image = UIImage(systemName: "doc.badge.plus")
            case .exportFile:
                cfg.text = L("Export Pairing File")
                cfg.image = UIImage(systemName: "square.and.arrow.up")
            }
            cell.contentConfiguration = cfg
            return cell

        case .connectionAndRecord:
            let cell = tableView.dequeueReusableCell(withIdentifier: "PairRow", for: indexPath)
            cell.backgroundColor = ArcaTheme.groupedSurfaceBackground
            cell.selectionStyle = isBusy ? .none : .default

            switch managementRows()[indexPath.row] {
            case .endpoint:
                cell.accessoryType = .disclosureIndicator
                let detail = environment.realEngine?.pairingDetail
                let host = detail?.hostIP ?? "10.7.0.1"
                let port = (detail?.rpPort.isEmpty == false) ? detail!.rpPort : L("Auto Port")
                var cfg = UIListContentConfiguration.valueCell()
                cfg.text = L("Loopback Endpoint")
                cfg.textProperties.color = ArcaTheme.primaryText
                cfg.secondaryText = "\(host) · \(port)"
                cfg.secondaryTextProperties.color = ArcaTheme.secondaryText
                cell.contentConfiguration = cfg
                return cell

            case .deleteRecord:
                cell.accessoryType = .none
                var cfg = UIListContentConfiguration.cell()
                cfg.text = L("Delete Pairing Record")
                cfg.textProperties.color = ArcaTheme.errorStatus
                cfg.textProperties.alignment = .center
                cfg.textProperties.font = ArcaTheme.font(for: .body, weight: .medium)
                cell.contentConfiguration = cfg
                return cell
            }
        }
    }

    // MARK: - UITableViewDelegate

    override func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        guard let sec = Section(rawValue: indexPath.section) else { return }

        switch sec {
        case .deviceStatus:
            if case .udid(let udid) = statusRows()[indexPath.row] {
                UIPasteboard.general.string = udid
                ArcaTheme.lightImpactHaptic()
                copiedUDIDFeedback = true
                tableView.reloadRows(at: [indexPath], with: .none)
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.4) { [weak self] in
                    self?.copiedUDIDFeedback = false
                    self?.reloadTableSafelyAfterTransition()
                }
            }

        case .pairingActions:
            guard let engine = environment.realEngine, !engine.pairingDetail.isBusy else { return }
            ArcaTheme.lightImpactHaptic()
            switch actionRows()[indexPath.row] {
            case .selfPair:
                presentSelfPairConfirmation()
            case .importFile:
                presentPairingDocumentPicker()
            case .exportFile:
                presentPairingExport(engine: engine)
            }

        case .connectionAndRecord:
            guard let engine = environment.realEngine, !engine.pairingDetail.isBusy else { return }
            switch managementRows()[indexPath.row] {
            case .endpoint:
                presentEndpointEditorAlert()
            case .deleteRecord:
                presentDeleteConfirmation()
            }
        }
    }

    // MARK: - Actions

    private func triggerConnectionTest() {
        guard let engine = environment.realEngine, !testState.inProgress else { return }
        let detail = engine.pairingDetail
        guard detail.hasRPPairingRecord, !detail.isBusy else { return }
        ArcaTheme.lightImpactHaptic()
        testState = .starting
        reloadTableSafelyAfterTransition()
        engine.verifyLoopbackConnection(host: detail.hostIP, port: detail.rpPort, forceD13: true)
        // Missing or unreadable records can return synchronously without entering busy.
        if testState == .starting {
            if engine.pairingDetail.isBusy {
                handleStoreUpdate()
            } else {
                finishTest(engine.pairingDetail, passed: false)
                reloadTableSafelyAfterTransition()
            }
        }
    }

    private func presentSelfPairConfirmation() {
        guard let engine = environment.realEngine else { return }
        let detail = engine.pairingDetail
        let alert = UIAlertController(
            title: L("Self-Pair This iPhone?"),
            message: L("Starts local loopback pairing and triggers the system Trust prompt."),
            preferredStyle: .alert
        )
        alert.addAction(UIAlertAction(title: L("Cancel"), style: .cancel))
        alert.addAction(UIAlertAction(title: L("Start Pairing"), style: .default) { [weak self] _ in
            self?.testState = .idle
            engine.runSelfPairing(host: detail.hostIP, port: detail.rpPort)
        })
        present(alert, animated: !UIAccessibility.isReduceMotionEnabled)
    }

    private func presentEndpointEditorAlert() {
        guard let engine = environment.realEngine else { return }
        let detail = engine.pairingDetail
        let alert = UIAlertController(
            title: L("Loopback Endpoint"),
            message: L("Default loopback IP is 10.7.0.1. Leave port blank for automatic discovery."),
            preferredStyle: .alert
        )
        alert.addTextField { tf in
            tf.placeholder = "10.7.0.1"
            tf.text = detail.hostIP
            tf.keyboardType = .numbersAndPunctuation
            tf.autocapitalizationType = .none
            tf.autocorrectionType = .no
            tf.clearButtonMode = .whileEditing
        }
        alert.addTextField { tf in
            tf.placeholder = L("Auto Port")
            tf.text = detail.rpPort
            tf.keyboardType = .numberPad
            tf.autocapitalizationType = .none
            tf.autocorrectionType = .no
            tf.clearButtonMode = .whileEditing
        }
        alert.addAction(UIAlertAction(title: L("Cancel"), style: .cancel))
        alert.addAction(UIAlertAction(title: L("Save"), style: .default) { [weak self] _ in
            let host = alert.textFields?[0].text?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let port = alert.textFields?[1].text?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            self?.testState = .needsTest
            engine.updatePairingEndpoint(host: host.isEmpty ? "10.7.0.1" : host, port: port)
            self?.reloadTableSafelyAfterTransition()
        })
        present(alert, animated: !UIAccessibility.isReduceMotionEnabled)
    }

    private func presentDeleteConfirmation() {
        guard let engine = environment.realEngine else { return }
        let alert = UIAlertController(
            title: L("Delete Pairing Record?"),
            message: L("Removes the saved pairing record and UDID cache from Keychain without affecting your Apple Account or certificates."),
            preferredStyle: .alert
        )
        alert.addAction(UIAlertAction(title: L("Cancel"), style: .cancel))
        alert.addAction(UIAlertAction(title: L("Delete"), style: .destructive) { [weak self] _ in
            self?.testState = .idle
            engine.deletePairingRecord()
        })
        present(alert, animated: !UIAccessibility.isReduceMotionEnabled)
    }

    private func presentPairingExport(engine: ArcaRealEngineControlling) {
        cleanupPendingExport()
        switch engine.exportPairingRecordFile() {
        case .success(let fileURL):
            pendingExportDir = fileURL.deletingLastPathComponent()
            ArcaTheme.lightImpactHaptic()
            let picker = UIDocumentPickerViewController(forExporting: [fileURL], asCopy: true)
            picker.delegate = self
            present(picker, animated: !UIAccessibility.isReduceMotionEnabled)
        case .failure(let error):
            let alert = UIAlertController(title: L("Export Failed"), message: error.localizedDescription, preferredStyle: .alert)
            alert.addAction(UIAlertAction(title: L("OK"), style: .default))
            present(alert, animated: !UIAccessibility.isReduceMotionEnabled)
        }
    }

    private func cleanupPendingExport() {
        if let dir = pendingExportDir {
            do {
                if FileManager.default.fileExists(atPath: dir.path) {
                    try FileManager.default.removeItem(at: dir)
                }
                pendingExportDir = nil
            } catch {
                // Keep reference so next lifecycle hook or cold-start sweep cleans it up.
            }
        }
    }

    private func presentPairingDocumentPicker() {
        cleanupPendingExport()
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
        Task { @MainActor in
            if self.pendingExportDir != nil {
                self.cleanupPendingExport()
                ArcaTheme.successNotificationHaptic()
                return
            }
            guard let url = urls.first else { return }
            self.testState = .idle
            self.environment.realEngine?.importPairingFile(url: url, fromPicker: true)
        }
    }

    nonisolated func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) {
        Task { @MainActor in
            self.cleanupPendingExport()
        }
    }
}

// MARK: - Compact Apple-Native Device Status Overview Cell

@MainActor
private final class DevicePairingStatusCell: UITableViewCell {
    static let reuseID = "DevicePairingStatusCell"

    private let iconWell = UIView()
    private let iconView = UIImageView()
    private let statusDotRing = UIView()
    private let statusDot = UIView()
    private let titleLabel = ArcaTheme.label(style: .headline, weight: .semibold, color: ArcaTheme.primaryText, lines: 0)
    private let subtitleLabel = ArcaTheme.label(style: .subheadline, weight: .regular, color: ArcaTheme.secondaryText, lines: 0)
    private let testButton = UIButton(type: .system)

    private var onTestTapped: (() -> Void)?

    override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
        super.init(style: style, reuseIdentifier: reuseIdentifier)
        selectionStyle = .none
        backgroundColor = ArcaTheme.groupedSurfaceBackground

        iconWell.translatesAutoresizingMaskIntoConstraints = false
        iconWell.backgroundColor = ArcaTheme.subtleFill
        iconWell.layer.cornerCurve = .continuous
        iconWell.layer.cornerRadius = 12
        updateHairline()

        iconView.tintColor = ArcaTheme.primaryText
        iconView.contentMode = .scaleAspectFit
        iconView.translatesAutoresizingMaskIntoConstraints = false
        iconWell.addSubview(iconView)

        statusDotRing.translatesAutoresizingMaskIntoConstraints = false
        statusDotRing.backgroundColor = ArcaTheme.groupedSurfaceBackground
        statusDotRing.layer.cornerRadius = 7

        statusDot.translatesAutoresizingMaskIntoConstraints = false
        statusDot.layer.cornerRadius = 4.5
        statusDotRing.addSubview(statusDot)

        let textStack = UIStackView(arrangedSubviews: [titleLabel, subtitleLabel])
        textStack.axis = .vertical
        textStack.spacing = 2
        textStack.translatesAutoresizingMaskIntoConstraints = false

        testButton.translatesAutoresizingMaskIntoConstraints = false
        testButton.addAction(UIAction { [weak self] _ in
            self?.onTestTapped?()
        }, for: .touchUpInside)

        let heading = UIStackView(arrangedSubviews: [iconWell, textStack])
        heading.alignment = .center
        heading.spacing = 14
        let stack = UIStackView(arrangedSubviews: [heading, testButton])
        stack.axis = .vertical
        stack.spacing = 14
        stack.translatesAutoresizingMaskIntoConstraints = false
        contentView.addSubview(stack)
        contentView.addSubview(statusDotRing)

        let touchHeight = testButton.heightAnchor.constraint(greaterThanOrEqualToConstant: 44)
        touchHeight.priority = .defaultHigh
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: 16),
            stack.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -16),
            stack.topAnchor.constraint(equalTo: contentView.topAnchor, constant: 16),
            stack.bottomAnchor.constraint(equalTo: contentView.bottomAnchor, constant: -16),
            touchHeight,
            iconWell.widthAnchor.constraint(equalToConstant: 44),
            iconWell.heightAnchor.constraint(equalToConstant: 44),

            iconView.centerXAnchor.constraint(equalTo: iconWell.centerXAnchor),
            iconView.centerYAnchor.constraint(equalTo: iconWell.centerYAnchor),

            statusDotRing.widthAnchor.constraint(equalToConstant: 14),
            statusDotRing.heightAnchor.constraint(equalToConstant: 14),
            statusDotRing.trailingAnchor.constraint(equalTo: iconWell.trailingAnchor, constant: 3),
            statusDotRing.bottomAnchor.constraint(equalTo: iconWell.bottomAnchor, constant: 3),

            statusDot.widthAnchor.constraint(equalToConstant: 9),
            statusDot.heightAnchor.constraint(equalToConstant: 9),
            statusDot.centerXAnchor.constraint(equalTo: statusDotRing.centerXAnchor),
            statusDot.centerYAnchor.constraint(equalTo: statusDotRing.centerYAnchor),
        ])
        if #available(iOS 17.0, *) {
            registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (self: Self, _) in
                self.updateHairline()
            }
        }
    }

    required init?(coder: NSCoder) {
        fatalError("Programmatic UIKit only")
    }

    override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        if #available(iOS 17.0, *) { return }
        guard traitCollection.hasDifferentColorAppearance(comparedTo: previousTraitCollection) else { return }
        updateHairline()
    }

    private func updateHairline() {
        let scale = max(traitCollection.displayScale, 2.0)
        iconWell.layer.borderWidth = 1.0 / scale
        iconWell.layer.borderColor = ArcaTheme.hairlineBorder.resolvedColor(with: traitCollection).cgColor
    }

    func configure(
        title: String,
        subtitle: String,
        subtitleColor: UIColor,
        symbol: String,
        buttonTitle: String,
        canTest: Bool,
        isBusy: Bool,
        isTesting: Bool,
        onTestTapped: @escaping () -> Void
    ) {
        self.onTestTapped = onTestTapped
        titleLabel.text = title
        subtitleLabel.text = subtitle
        subtitleLabel.textColor = subtitleColor
        statusDot.backgroundColor = subtitleColor
        let deviceIcon = symbol == "iphone.gen3"
        statusDotRing.isHidden = !deviceIcon
        iconView.image = UIImage(systemName: symbol, withConfiguration: UIImage.SymbolConfiguration(pointSize: 22, weight: .medium))
        iconView.tintColor = deviceIcon ? ArcaTheme.primaryText : subtitleColor
        iconWell.backgroundColor = deviceIcon ? ArcaTheme.subtleFill : subtitleColor.withAlphaComponent(0.12)

        var cfg = UIButton.Configuration.tinted()
        cfg.cornerStyle = .medium
        cfg.title = buttonTitle
        cfg.baseForegroundColor = ArcaTheme.accent
        cfg.showsActivityIndicator = isTesting
        cfg.imagePadding = 8
        cfg.titleAlignment = .center
        testButton.configuration = cfg
        testButton.isHidden = !canTest && !isTesting
        testButton.isEnabled = canTest && !isTesting && !isBusy
        testButton.accessibilityLabel = buttonTitle
    }
}
