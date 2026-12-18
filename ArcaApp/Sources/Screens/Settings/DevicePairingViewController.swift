import UIKit
import UniformTypeIdentifiers

/// Minimal, Apple-first-party Device Pairing screen (D13 Real Engine).
/// - Centered Hero badge (`已配对` / `Paired` · `此 iPhone` / `This iPhone`).
/// - Single uncluttered Graphite card: Re-pair / Import Pairing File, Test Connection, and an immediate
///   inline result row right underneath (spinner -> green `Connected to iPhone` + iOS version, or red error).
/// - Secondary power-user actions (Export `Arca.plist`, Self-Pair, Advanced Endpoint, Delete) live cleanly
///   in the native top-right `•••` menu so the screen stays calm and focused.
@MainActor
final class DevicePairingViewController: UITableViewController, UIDocumentPickerDelegate {

    private enum InlineTestState: Equatable {
        case none
        case testing
        case connected(iosVersion: String)
        case failed(reason: String)
    }

    private enum PrimaryRow {
        case repairOrImport
        case testConnection
        case testResult
    }

    private let environment: ArcaEnvironment
    private var observerID: UUID?
    private var pendingExportDir: URL?

    private var inlineTestState: InlineTestState = .none
    private var awaitingManualTestResult = false
    private var moreBarItem: UIBarButtonItem?

    // Hero header views
    private let heroContainer = UIView()
    private let heroIconWell = UIView()
    private let heroIconView = UIImageView()
    private let heroTitleLabel = ArcaTheme.label(style: .title2, weight: .bold, color: ArcaTheme.primaryText, lines: 1)
    private let heroSubtitleLabel = ArcaTheme.label(style: .subheadline, color: ArcaTheme.secondaryText, lines: 1)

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
        tableView.sectionHeaderTopPadding = 8
        tableView.register(UITableViewCell.self, forCellReuseIdentifier: "PairRow")

        setupHeroHeader()
        syncInitialConnectionRow()
        refreshHeroHeader()
        refreshMoreMenu()

        observerID = environment.addObserver { [weak self] in
            self?.handleStoreUpdate()
        }
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        if let header = tableView.tableHeaderView, abs(header.bounds.width - tableView.bounds.width) > 0.5 {
            header.frame.size.width = tableView.bounds.width
            tableView.tableHeaderView = header
        }
    }

    // MARK: - Top-Right Overflow Menu (Power-User Actions)

    private func refreshMoreMenu() {
        guard let engine = environment.realEngine else {
            navigationItem.rightBarButtonItem = nil
            return
        }
        let detail = engine.pairingDetail
        let isBusy = detail.isBusy

        var primaryItems: [UIMenuElement] = []

        if detail.hasRPPairingRecord {
            primaryItems.append(
                UIAction(
                    title: L("Export Pairing File"),
                    image: UIImage(systemName: "square.and.arrow.up"),
                    attributes: isBusy ? [.disabled] : []
                ) { [weak self] _ in
                    guard let self, let eng = self.environment.realEngine else { return }
                    self.presentPairingExport(engine: eng)
                }
            )
        }

        primaryItems.append(
            UIAction(
                title: L("Self-Pair on Device"),
                image: UIImage(systemName: "iphone.radiowaves.left.and.right"),
                attributes: isBusy ? [.disabled] : []
            ) { [weak self] _ in
                self?.presentSelfPairConfirmation()
            }
        )

        primaryItems.append(
            UIAction(
                title: L("Advanced Endpoint"),
                subtitle: "\(detail.hostIP) · \(detail.rpPort.isEmpty ? L("Auto Port") : detail.rpPort)",
                image: UIImage(systemName: "network"),
                attributes: isBusy ? [.disabled] : []
            ) { [weak self] _ in
                self?.presentAdvancedEndpointAlert()
            }
        )

        var menuSections: [UIMenuElement] = [
            UIMenu(options: .displayInline, children: primaryItems)
        ]

        if detail.hasAnyRecord {
            let deleteAction = UIAction(
                title: L("Delete Pairing Record"),
                image: UIImage(systemName: "trash"),
                attributes: isBusy ? [.destructive, .disabled] : [.destructive]
            ) { [weak self] _ in
                self?.presentDeleteConfirmation()
            }
            menuSections.append(UIMenu(options: .displayInline, children: [deleteAction]))
        }

        let menu = UIMenu(children: menuSections)
        if let item = moreBarItem {
            item.menu = menu
        } else {
            let item = UIBarButtonItem(
                title: nil,
                image: UIImage(systemName: "ellipsis"),
                primaryAction: nil,
                menu: menu
            )
            item.tintColor = ArcaTheme.accent
            item.accessibilityLabel = L("More Options")
            moreBarItem = item
            navigationItem.rightBarButtonItem = item
        }
    }

    // MARK: - Hero Header

    private func setupHeroHeader() {
        heroContainer.frame = CGRect(x: 0, y: 0, width: max(view.bounds.width, 320), height: 196)
        heroContainer.backgroundColor = .clear

        heroIconWell.translatesAutoresizingMaskIntoConstraints = false
        heroIconWell.layer.cornerCurve = .continuous
        heroIconWell.layer.cornerRadius = 22
        heroIconWell.clipsToBounds = true

        heroIconView.translatesAutoresizingMaskIntoConstraints = false
        heroIconView.contentMode = .scaleAspectFit
        heroIconWell.addSubview(heroIconView)

        heroTitleLabel.textAlignment = .center
        heroSubtitleLabel.textAlignment = .center

        let stack = UIStackView(arrangedSubviews: [heroIconWell, heroTitleLabel, heroSubtitleLabel])
        stack.translatesAutoresizingMaskIntoConstraints = false
        stack.axis = .vertical
        stack.alignment = .center
        stack.spacing = 6
        stack.setCustomSpacing(16, after: heroIconWell)
        heroContainer.addSubview(stack)

        NSLayoutConstraint.activate([
            heroIconWell.widthAnchor.constraint(equalToConstant: 70),
            heroIconWell.heightAnchor.constraint(equalToConstant: 70),
            heroIconView.centerXAnchor.constraint(equalTo: heroIconWell.centerXAnchor),
            heroIconView.centerYAnchor.constraint(equalTo: heroIconWell.centerYAnchor),
            heroIconView.widthAnchor.constraint(equalToConstant: 32),
            heroIconView.heightAnchor.constraint(equalToConstant: 32),

            stack.centerXAnchor.constraint(equalTo: heroContainer.centerXAnchor),
            stack.topAnchor.constraint(equalTo: heroContainer.topAnchor, constant: 34),
            stack.leadingAnchor.constraint(greaterThanOrEqualTo: heroContainer.leadingAnchor, constant: 24),
            stack.trailingAnchor.constraint(lessThanOrEqualTo: heroContainer.trailingAnchor, constant: -24),
        ])

        tableView.tableHeaderView = heroContainer
    }

    private func refreshHeroHeader() {
        let hasPairing = environment.realEngine?.pairingDetail.hasRPPairingRecord
            ?? environment.store.deviceState.hasSavedPairing
        let symCfg = UIImage.SymbolConfiguration(pointSize: 30, weight: .bold)

        if hasPairing {
            heroIconWell.backgroundColor = ArcaTheme.accent
            heroIconView.image = UIImage(systemName: "checkmark", withConfiguration: symCfg)
            heroIconView.tintColor = .white
            heroTitleLabel.text = L("Paired")
            heroSubtitleLabel.text = L("This iPhone")
        } else {
            heroIconWell.backgroundColor = ArcaTheme.subtleFill
            heroIconView.image = UIImage(systemName: "iphone.gen3", withConfiguration: symCfg)
            heroIconView.tintColor = ArcaTheme.secondaryText
            heroTitleLabel.text = L("Not Paired")
            heroSubtitleLabel.text = L("Import a pairing file to connect")
        }
    }

    private func syncInitialConnectionRow() {
        if environment.store.deviceState.isConnected {
            inlineTestState = .connected(iosVersion: UIDevice.current.systemVersion)
        }
    }

    private func handleStoreUpdate() {
        refreshHeroHeader()
        refreshMoreMenu()

        if let engine = environment.realEngine {
            let detail = engine.pairingDetail
            if detail.isBusy {
                if awaitingManualTestResult {
                    inlineTestState = .testing
                }
            } else if awaitingManualTestResult {
                awaitingManualTestResult = false
                if environment.store.deviceState.isConnected {
                    ArcaTheme.successNotificationHaptic()
                    inlineTestState = .connected(iosVersion: UIDevice.current.systemVersion)
                } else {
                    UINotificationFeedbackGenerator().notificationOccurred(.error)
                    let reason = detail.lastStatusText?.trimmingCharacters(in: .whitespacesAndNewlines)
                    inlineTestState = .failed(
                        reason: (reason?.isEmpty == false) ? reason! : L("Ensure LocalDevVPN or Surge loopback is active.")
                    )
                }
            } else if !detail.hasRPPairingRecord {
                inlineTestState = .none
            } else if environment.store.deviceState.isConnected {
                inlineTestState = .connected(iosVersion: UIDevice.current.systemVersion)
            }
        }

        tableView.reloadData()
    }

    // MARK: - Single Card Rows

    private func primaryRows() -> [PrimaryRow] {
        var rows: [PrimaryRow] = [.repairOrImport, .testConnection]
        if inlineTestState != .none {
            rows.append(.testResult)
        }
        return rows
    }

    override func numberOfSections(in tableView: UITableView) -> Int {
        1
    }

    override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        primaryRows().count
    }

    override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let isBusy = environment.realEngine?.pairingDetail.isBusy ?? false
        let hasPairing = environment.realEngine?.pairingDetail.hasRPPairingRecord
            ?? environment.store.deviceState.hasSavedPairing
        let row = primaryRows()[indexPath.row]

        let cell = tableView.dequeueReusableCell(withIdentifier: "PairRow", for: indexPath)
        cell.backgroundColor = ArcaTheme.groupedSurfaceBackground
        cell.accessoryType = .none
        cell.accessoryView = nil

        switch row {
        case .repairOrImport:
            cell.selectionStyle = isBusy ? .none : .default
            var cfg = UIListContentConfiguration.cell()
            cfg.text = hasPairing ? L("Re-pair") : L("Import Pairing File")
            cfg.textProperties.color = ArcaTheme.accent
            cfg.textProperties.font = ArcaTheme.font(for: .body, weight: .medium)
            cfg.image = UIImage(systemName: hasPairing ? "key.fill" : "doc.badge.plus")
            cfg.imageProperties.tintColor = ArcaTheme.accent
            cfg.imageProperties.reservedLayoutSize = CGSize(width: 24, height: 24)
            cfg.imageToTextPadding = 14
            cfg.directionalLayoutMargins = NSDirectionalEdgeInsets(top: 15, leading: 16, bottom: 15, trailing: 16)
            cell.contentConfiguration = cfg
            return cell

        case .testConnection:
            cell.selectionStyle = isBusy ? .none : .default
            var cfg = UIListContentConfiguration.cell()
            cfg.text = L("Test Connection")
            cfg.textProperties.color = ArcaTheme.accent
            cfg.textProperties.font = ArcaTheme.font(for: .body, weight: .medium)
            cfg.image = UIImage(systemName: "antenna.radiowaves.left.and.right")
            cfg.imageProperties.tintColor = ArcaTheme.accent
            cfg.imageProperties.reservedLayoutSize = CGSize(width: 24, height: 24)
            cfg.imageToTextPadding = 14
            cfg.directionalLayoutMargins = NSDirectionalEdgeInsets(top: 15, leading: 16, bottom: 15, trailing: 16)
            cell.contentConfiguration = cfg
            if case .testing = inlineTestState {
                let spinner = UIActivityIndicatorView(style: .medium)
                spinner.color = ArcaTheme.accent
                spinner.startAnimating()
                cell.accessoryView = spinner
            }
            return cell

        case .testResult:
            cell.selectionStyle = .none
            var cfg = UIListContentConfiguration.subtitleCell()
            cfg.imageProperties.reservedLayoutSize = CGSize(width: 24, height: 24)
            cfg.imageToTextPadding = 14
            cfg.textToSecondaryTextVerticalPadding = 2
            cfg.directionalLayoutMargins = NSDirectionalEdgeInsets(top: 13, leading: 16, bottom: 13, trailing: 16)

            switch inlineTestState {
            case .testing:
                cfg.text = L("Testing Connection…")
                cfg.textProperties.color = ArcaTheme.primaryText
                cfg.textProperties.font = ArcaTheme.font(for: .body, weight: .medium)
                cfg.secondaryText = environment.realEngine?.pairingDetail.hostIP ?? "10.7.0.1"
                cfg.secondaryTextProperties.color = ArcaTheme.secondaryText
                cfg.image = UIImage(systemName: "dot.radiowaves.left.and.right")
                cfg.imageProperties.tintColor = ArcaTheme.accent

            case .connected(let iosVersion):
                cfg.text = L("Connected to iPhone")
                cfg.textProperties.color = ArcaTheme.primaryText
                cfg.textProperties.font = ArcaTheme.font(for: .body, weight: .medium)
                cfg.secondaryText = "iOS \(iosVersion)"
                cfg.secondaryTextProperties.color = ArcaTheme.secondaryText
                cfg.secondaryTextProperties.font = ArcaTheme.font(for: .subheadline)
                cfg.image = UIImage(systemName: "checkmark.circle.fill")
                cfg.imageProperties.tintColor = ArcaTheme.successStatus

            case .failed(let reason):
                cfg.text = L("Connection Failed")
                cfg.textProperties.color = ArcaTheme.primaryText
                cfg.textProperties.font = ArcaTheme.font(for: .body, weight: .medium)
                cfg.secondaryText = reason
                cfg.secondaryTextProperties.color = ArcaTheme.secondaryText
                cfg.secondaryTextProperties.numberOfLines = 0
                cfg.image = UIImage(systemName: "exclamationmark.circle.fill")
                cfg.imageProperties.tintColor = ArcaTheme.errorStatus

            case .none:
                break
            }
            cell.contentConfiguration = cfg
            return cell
        }
    }

    // MARK: - UITableViewDelegate

    override func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        guard let engine = environment.realEngine, !engine.pairingDetail.isBusy else { return }

        let row = primaryRows()[indexPath.row]
        switch row {
        case .repairOrImport:
            ArcaTheme.lightImpactHaptic()
            presentPairingDocumentPicker()

        case .testConnection:
            ArcaTheme.lightImpactHaptic()
            let detail = engine.pairingDetail
            awaitingManualTestResult = true
            inlineTestState = .testing
            tableView.reloadSections(IndexSet(integer: 0), with: .fade)
            engine.verifyLoopbackConnection(host: detail.hostIP, port: detail.rpPort, forceD13: true)

        case .testResult:
            break
        }
    }

    // MARK: - Power-User Dialogs

    private func presentSelfPairConfirmation() {
        guard let engine = environment.realEngine else { return }
        let detail = engine.pairingDetail
        let alert = UIAlertController(
            title: L("Self-Pair This iPhone?"),
            message: L("Starts local loopback pairing and triggers the system Trust prompt."),
            preferredStyle: .alert
        )
        alert.addAction(UIAlertAction(title: L("Cancel"), style: .cancel))
        alert.addAction(UIAlertAction(title: L("Start Pairing"), style: .default) { _ in
            engine.runSelfPairing(host: detail.hostIP, port: detail.rpPort)
        })
        present(alert, animated: !UIAccessibility.isReduceMotionEnabled)
    }

    private func presentAdvancedEndpointAlert() {
        guard let engine = environment.realEngine else { return }
        let detail = engine.pairingDetail
        let alert = UIAlertController(
            title: L("Advanced Endpoint"),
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
            self?.refreshMoreMenu()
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
            self?.inlineTestState = .none
            self?.awaitingManualTestResult = false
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
            self.environment.realEngine?.importPairingFile(url: url, fromPicker: true)
        }
    }

    nonisolated func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) {
        Task { @MainActor in
            self.cleanupPendingExport()
        }
    }
}
