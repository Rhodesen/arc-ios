import UIKit
import UniformTypeIdentifiers

/// Arca-original minimalist Device Pairing screen (D13 Real Engine).
/// 3 restrained inset-grouped cards, zero giant hero color blocks, zero inline text fields:
/// - Card 0: Compact Device Status Overview (`此 iPhone` + refined 44pt icon with live status dot +
///           in-place tactile `Test` pill button + inline failure detail + tap-to-copy UDID).
/// - Card 1: Semantically accurate Pairing Actions:
///           • `Pair This iPhone` / `Re-pair` -> real D13 Self-Pairing (triggers system Trust prompt)
///           • `Import Pairing File` -> file picker (`.plist` / `.mobiledevicepairing`)
///           • `Export Pairing File` -> exports `Arca.plist`
/// - Card 2: Loopback Endpoint (`10.7.0.1 · Auto Port`, tap alert to edit) + Delete Pairing Record.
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

    private var awaitingManualTestResult = false
    private var inlineErrorMessage: String? = nil
    private var testSuccessFlash = false
    private var copiedUDIDFeedback = false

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
        title = L("Device Pairing")
        navigationItem.largeTitleDisplayMode = .never

        view.backgroundColor = ArcaTheme.canvasBackground
        tableView.backgroundColor = ArcaTheme.canvasBackground
        tableView.separatorColor = ArcaTheme.separator
        tableView.sectionHeaderTopPadding = 10
        tableView.register(DevicePairingStatusCell.self, forCellReuseIdentifier: DevicePairingStatusCell.reuseID)
        tableView.register(UITableViewCell.self, forCellReuseIdentifier: "PairRow")

        observerID = environment.addObserver { [weak self] in
            self?.handleStoreUpdate()
        }
    }

    // MARK: - Reactive State Sync

    private func handleStoreUpdate() {
        if let engine = environment.realEngine {
            let detail = engine.pairingDetail
            if !detail.isBusy && awaitingManualTestResult {
                awaitingManualTestResult = false
                if environment.store.deviceState.isConnected {
                    inlineErrorMessage = nil
                    testSuccessFlash = true
                    ArcaTheme.successNotificationHaptic()
                    DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self] in
                        self?.testSuccessFlash = false
                        self?.tableView.reloadData()
                    }
                } else {
                    UINotificationFeedbackGenerator().notificationOccurred(.error)
                    let reason = detail.lastStatusText?.trimmingCharacters(in: .whitespacesAndNewlines)
                    inlineErrorMessage = (reason?.isEmpty == false)
                        ? reason!
                        : L("Ensure LocalDevVPN or Surge loopback is active.")
                }
            } else if environment.store.deviceState.isConnected {
                inlineErrorMessage = nil
            } else if !detail.hasAnyRecord {
                inlineErrorMessage = nil
            }
        }
        tableView.reloadData()
    }

    // MARK: - Section Row Plans

    private func statusRows() -> [StatusRow] {
        var rows: [StatusRow] = [.overview]
        if let err = inlineErrorMessage, !err.isEmpty {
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
                let subtitle: String
                let subtitleColor: UIColor
                let dotColor: UIColor

                if awaitingManualTestResult || isBusy {
                    subtitle = L("Testing Connection…")
                    subtitleColor = ArcaTheme.accent
                    dotColor = ArcaTheme.accent
                } else if isConnected {
                    subtitle = "\(L("Connected")) · iOS \(UIDevice.current.systemVersion)"
                    subtitleColor = ArcaTheme.successStatus
                    dotColor = ArcaTheme.successStatus
                } else if inlineErrorMessage != nil {
                    subtitle = L("Connection Failed")
                    subtitleColor = ArcaTheme.errorStatus
                    dotColor = ArcaTheme.errorStatus
                } else if hasPairing {
                    subtitle = "\(L("Paired")) · \(L("Not Connected"))"
                    subtitleColor = ArcaTheme.secondaryText
                    dotColor = ArcaTheme.tertiaryText
                } else {
                    subtitle = L("Not Paired")
                    subtitleColor = ArcaTheme.secondaryText
                    dotColor = ArcaTheme.tertiaryText
                }

                cell.configure(
                    title: L("This iPhone"),
                    subtitle: subtitle,
                    subtitleColor: subtitleColor,
                    dotColor: dotColor,
                    canTest: hasPairing && environment.realEngine != nil,
                    isTesting: awaitingManualTestResult || isBusy,
                    showSuccessFlash: testSuccessFlash,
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
                    self?.tableView.reloadData()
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
        guard let engine = environment.realEngine, !engine.pairingDetail.isBusy else { return }
        ArcaTheme.lightImpactHaptic()
        inlineErrorMessage = nil
        testSuccessFlash = false
        awaitingManualTestResult = true
        tableView.reloadSections(IndexSet(integer: Section.deviceStatus.rawValue), with: .none)
        let detail = engine.pairingDetail
        engine.verifyLoopbackConnection(host: detail.hostIP, port: detail.rpPort, forceD13: true)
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
            self?.inlineErrorMessage = nil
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
            engine.updatePairingEndpoint(host: host.isEmpty ? "10.7.0.1" : host, port: port)
            self?.tableView.reloadData()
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
            self?.inlineErrorMessage = nil
            self?.awaitingManualTestResult = false
            self?.testSuccessFlash = false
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
            try? FileManager.default.removeItem(at: dir)
            pendingExportDir = nil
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
            self.inlineErrorMessage = nil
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
    private let titleLabel = ArcaTheme.label(style: .headline, weight: .semibold, color: ArcaTheme.primaryText, lines: 1)
    private let subtitleLabel = ArcaTheme.label(style: .subheadline, weight: .regular, color: ArcaTheme.secondaryText, lines: 1)
    private let testButton = UIButton(type: .system)
    private let testSpinner = UIActivityIndicatorView(style: .medium)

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

        let symCfg = UIImage.SymbolConfiguration(pointSize: 21, weight: .medium)
        iconView.image = UIImage(systemName: "iphone.gen3", withConfiguration: symCfg)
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
        testButton.setContentHuggingPriority(.required, for: .horizontal)
        testButton.setContentCompressionResistancePriority(.required, for: .horizontal)
        testButton.addAction(UIAction { [weak self] _ in
            self?.onTestTapped?()
        }, for: .touchUpInside)

        testSpinner.hidesWhenStopped = true
        testSpinner.color = ArcaTheme.accent
        testSpinner.transform = CGAffineTransform(scaleX: 0.72, y: 0.72)
        testSpinner.isUserInteractionEnabled = false
        testSpinner.translatesAutoresizingMaskIntoConstraints = false
        testButton.addSubview(testSpinner)

        contentView.addSubview(iconWell)
        contentView.addSubview(statusDotRing)
        contentView.addSubview(textStack)
        contentView.addSubview(testButton)

        NSLayoutConstraint.activate([
            iconWell.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: 16),
            iconWell.centerYAnchor.constraint(equalTo: contentView.centerYAnchor),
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

            textStack.leadingAnchor.constraint(equalTo: iconWell.trailingAnchor, constant: 14),
            textStack.topAnchor.constraint(equalTo: contentView.topAnchor, constant: 14),
            textStack.bottomAnchor.constraint(equalTo: contentView.bottomAnchor, constant: -14),
            textStack.trailingAnchor.constraint(lessThanOrEqualTo: testButton.leadingAnchor, constant: -10),

            testButton.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -14),
            testButton.centerYAnchor.constraint(equalTo: contentView.centerYAnchor),
            testButton.widthAnchor.constraint(greaterThanOrEqualToConstant: 62),
            testButton.heightAnchor.constraint(equalToConstant: 30),

            testSpinner.centerXAnchor.constraint(equalTo: testButton.centerXAnchor),
            testSpinner.centerYAnchor.constraint(equalTo: testButton.centerYAnchor),
        ])
    }

    required init?(coder: NSCoder) {
        fatalError("Programmatic UIKit only")
    }

    override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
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
        dotColor: UIColor,
        canTest: Bool,
        isTesting: Bool,
        showSuccessFlash: Bool,
        onTestTapped: @escaping () -> Void
    ) {
        self.onTestTapped = onTestTapped
        titleLabel.text = title
        subtitleLabel.text = subtitle
        subtitleLabel.textColor = subtitleColor
        statusDot.backgroundColor = dotColor

        var cfg = UIButton.Configuration.filled()
        cfg.cornerStyle = .capsule
        cfg.contentInsets = NSDirectionalEdgeInsets(top: 5, leading: 13, bottom: 5, trailing: 13)
        cfg.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { incoming in
            var out = incoming
            out.font = ArcaTheme.font(for: .footnote, weight: .semibold)
            return out
        }

        if isTesting {
            cfg.title = " "
            cfg.baseBackgroundColor = ArcaTheme.subtleFill
            cfg.baseForegroundColor = ArcaTheme.accent
            testSpinner.startAnimating()
            testButton.isEnabled = false
        } else if showSuccessFlash {
            cfg.title = nil
            let checkCfg = UIImage.SymbolConfiguration(pointSize: 12, weight: .bold)
            cfg.image = UIImage(systemName: "checkmark", withConfiguration: checkCfg)
            cfg.baseBackgroundColor = ArcaTheme.successStatus.withAlphaComponent(0.18)
            cfg.baseForegroundColor = ArcaTheme.successStatus
            testSpinner.stopAnimating()
            testButton.isEnabled = canTest
        } else {
            cfg.title = L("Test")
            cfg.baseBackgroundColor = ArcaTheme.accentTintFill
            cfg.baseForegroundColor = ArcaTheme.accent
            testSpinner.stopAnimating()
            testButton.isEnabled = canTest
        }
        testButton.configuration = cfg
    }
}
