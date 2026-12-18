import UIKit

enum GeneralPreferences {
    static let sessionStart = Date()
    enum Key: String, CaseIterable {
        case startTab, haptics, downloadTimeout, archiveNewApps, confirmInstall, blockDuplicates
        var name: String { "arca.general." + rawValue }
    }

    static let timeouts = [15, 30, 60, 120]
    static var startTab: String { UserDefaults.standard.string(forKey: Key.startTab.name) ?? "library" }
    static var downloadTimeout: Int {
        let value = UserDefaults.standard.integer(forKey: Key.downloadTimeout.name)
        return timeouts.contains(value) ? value : 30
    }
    private static func enabled(_ key: Key) -> Bool {
        UserDefaults.standard.object(forKey: key.name) as? Bool ?? true
    }
    static var haptics: Bool { enabled(.haptics) }
    static var confirmInstall: Bool { enabled(.confirmInstall) }
    static var archiveNewApps: Bool { enabled(.archiveNewApps) }
    static var blockDuplicates: Bool { UserDefaults.standard.bool(forKey: Key.blockDuplicates.name) }

    static func reset() {
        for key in Key.allCases { UserDefaults.standard.removeObject(forKey: key.name) }
    }
}

@MainActor
final class GeneralSettingsViewController: UITableViewController {
    private let environment: ArcaEnvironment
    private weak var coordinator: ArcaCoordinator?
    private enum Row {
        case language, start, haptic, server, timeout, archive, confirm, duplicate, storage, reset
    }
    private let groups: [[Row]]
    private var tabs: [(String, String)] {
        var options = [("library", L("Library"))]
        if environment.featureFlags.showSpacesTab { options.append(("spaces", L("Spaces"))) }
        options.append(("settings", L("Settings")))
        return options
    }

    init(environment: ArcaEnvironment, coordinator: ArcaCoordinator?) {
        self.environment = environment
        self.coordinator = coordinator
        groups = [[.language, .start, .haptic], [.server, .timeout], [.archive, .confirm, .duplicate], [.storage], [.reset]]
        super.init(style: .insetGrouped)
    }

    required init?(coder: NSCoder) { fatalError("Programmatic UIKit only") }

    override func viewDidLoad() {
        super.viewDidLoad()
        title = L("General")
        navigationItem.largeTitleDisplayMode = .never
        tableView.backgroundColor = ArcaTheme.canvasBackground
        tableView.separatorColor = ArcaTheme.separator
        tableView.register(UITableViewCell.self, forCellReuseIdentifier: "General")
        tableView.register(UITableViewCell.self, forCellReuseIdentifier: "GeneralSwitch")
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        // Never reloadData() inside a cancelled interactive swipe-back transition;
        // refresh only the dynamic server row once the transition completes.
        if let tc = transitionCoordinator {
            tc.animate(alongsideTransition: nil) { [weak self] ctx in
                guard let self, !ctx.isCancelled, self.viewIfLoaded?.window != nil else { return }
                self.refreshDynamicValueRows()
            }
        } else {
            refreshDynamicValueRows()
        }
    }

    private func refreshDynamicValueRows() {
        let serverPath = IndexPath(row: 0, section: 1)
        if tableView.indexPathsForVisibleRows?.contains(serverPath) == true {
            tableView.reconfigureRows(at: [serverPath])
        }
    }

    override func numberOfSections(in tableView: UITableView) -> Int { groups.count }
    override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        groups[section].count
    }
    override func tableView(_ tableView: UITableView, titleForHeaderInSection section: Int) -> String? {
        let titles: [String?] = [L("Basics"), L("Network & Services"), L("Import & Installation"), L("Storage"), nil]
        return titles[section]
    }
    override func tableView(_ tableView: UITableView, titleForFooterInSection section: Int) -> String? {
        switch section {
        case 0: return L("Language is managed in iOS Settings. The default tab applies on the next launch.")
        case 1: return L("The timeout applies only to inactivity during IPA downloads from links.")
        case 2: return L("New apps may need the original IPA for renewal. Existing archives stay managed. Account changes, permission changes and replacements still require confirmation.")
        default: return nil
        }
    }

    override func tableView(_ tableView: UITableView, cellForRowAt path: IndexPath) -> UITableViewCell {
        let row = groups[path.section][path.row]
        let isSwitchRow = (row == .haptic || row == .archive || row == .confirm)
        let cell = tableView.dequeueReusableCell(withIdentifier: isSwitchRow ? "GeneralSwitch" : "General", for: path)
        cell.backgroundColor = ArcaTheme.groupedSurfaceBackground
        cell.selectionStyle = isSwitchRow ? .none : .default
        if !isSwitchRow {
            cell.accessoryView = nil
            cell.accessoryType = .disclosureIndicator
        } else {
            cell.accessoryType = .none
        }
        var cfg = UIListContentConfiguration.valueCell()
        cfg.textProperties.numberOfLines = 0
        cfg.textProperties.color = ArcaTheme.primaryText
        cfg.secondaryTextProperties.color = ArcaTheme.secondaryText
        func configureToggle(_ label: String, _ key: GeneralPreferences.Key, _ value: Bool, tag: Int) {
            cfg.text = label
            let control = ArcaTheme.reusableSwitch(in: cell)
            control.accessibilityLabel = label
            control.tag = tag
            control.isOn = value
            control.addTarget(self, action: #selector(generalSwitchChanged(_:)), for: .valueChanged)
        }
        switch row {
        case .language:
            cfg.text = L("Language")
            cfg.secondaryText = Bundle.main.preferredLocalizations.first.flatMap { Locale.current.localizedString(forIdentifier: $0) } ?? L("System")
        case .start:
            cfg.text = L("Default Tab")
            cfg.secondaryText = tabs.first { $0.0 == GeneralPreferences.startTab }?.1 ?? L("Library")
        case .haptic: configureToggle(L("Haptic Feedback"), .haptics, GeneralPreferences.haptics, tag: 1)
        case .server:
            cfg.text = L("Anisette Server")
            if let engine = environment.realEngine {
                cfg.secondaryText = engine.manualAnisetteServerName ?? L("Auto")
            } else {
                cfg.secondaryText = L("Not Linked")
                cell.accessoryType = .none
                cell.selectionStyle = .none
            }
        case .timeout:
            cfg.text = L("IPA Download Timeout")
            cfg.secondaryText = L("%lld seconds", GeneralPreferences.downloadTimeout)
        case .archive: configureToggle(L("Keep Original IPA for New Apps"), .archiveNewApps, GeneralPreferences.archiveNewApps, tag: 2)
        case .confirm: configureToggle(L("Confirm Before Installing"), .confirmInstall, GeneralPreferences.confirmInstall, tag: 3)
        case .duplicate:
            cfg.text = L("Duplicate Installs")
            cfg.secondaryText = GeneralPreferences.blockDuplicates ? L("Block") : L("Ask Each Time")
        case .storage: cfg.text = L("Manage Storage")
        case .reset:
            cfg.text = L("Reset General Settings")
            cfg.textProperties.color = ArcaTheme.errorStatus
            cell.accessoryType = .none
        }
        cell.contentConfiguration = cfg
        return cell
    }

    @objc private func generalSwitchChanged(_ sender: UISwitch) {
        let key: GeneralPreferences.Key
        switch sender.tag {
        case 1: key = .haptics
        case 2: key = .archiveNewApps
        case 3: key = .confirmInstall
        default: return
        }
        UserDefaults.standard.set(sender.isOn, forKey: key.name)
        ArcaTheme.selectionHaptic()
    }

    override func tableView(_ tableView: UITableView, didSelectRowAt path: IndexPath) {
        tableView.deselectRow(at: path, animated: true)
        switch groups[path.section][path.row] {
        case .language:
            if let url = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(url) }
        case .start: choose(L("Default Tab"), key: .startTab, options: tabs, selected: GeneralPreferences.startTab, at: path)
        case .server:
            if environment.realEngine != nil { coordinator?.showAnisetteSettings(from: navigationController) }
        case .timeout:
            let options = GeneralPreferences.timeouts.map { ($0, L("%lld seconds", $0)) }
            choose(L("IPA Download Timeout"), key: .downloadTimeout, options: options, selected: GeneralPreferences.downloadTimeout, at: path)
        case .duplicate:
            choose(L("Duplicate Installs"), key: .blockDuplicates, options: [(false, L("Ask Each Time")), (true, L("Block"))], selected: GeneralPreferences.blockDuplicates, at: path)
        case .storage:
            navigationController?.pushViewController(ArcaStorageViewController(style: .insetGrouped), animated: !UIAccessibility.isReduceMotionEnabled)
        case .reset:
            let alert = UIAlertController(title: L("Reset General Settings"), message: L("Reset the default tab, haptics, download timeout and install preferences only. No files or accounts will be removed."), preferredStyle: .alert)
            alert.addAction(UIAlertAction(title: L("Cancel"), style: .cancel))
            alert.addAction(UIAlertAction(title: L("Reset"), style: .destructive) { [weak self] _ in
                GeneralPreferences.reset()
                self?.reloadTableSafelyAfterTransition()
            })
            present(alert, animated: true)
        default: break
        }
    }

    private func choose<T: Equatable>(_ title: String, key: GeneralPreferences.Key, options: [(T, String)], selected: T, at path: IndexPath) {
        let sheet = UIAlertController(title: title, message: nil, preferredStyle: .actionSheet)
        for (value, label) in options {
            sheet.addAction(UIAlertAction(title: (value == selected ? "✓ " : "") + label, style: .default) { [weak self] _ in
                UserDefaults.standard.set(value, forKey: key.name)
                self?.tableView.reloadRows(at: [path], with: .none)
            })
        }
        sheet.addAction(UIAlertAction(title: L("Cancel"), style: .cancel))
        sheet.popoverPresentationController?.sourceView = tableView
        sheet.popoverPresentationController?.sourceRect = tableView.rectForRow(at: path)
        present(sheet, animated: true)
    }
}

// Only URL imports from older sessions are eligible. Never traverse or delete managed sources.
private struct ArcaStorageSnapshot: Sendable {
    let managed: Int64?
    let icons: Int64?
    let expired: [URL: Int64]

    private static func size(_ directory: URL?) -> Int64? {
        guard let directory else { return nil }
        let fm = FileManager.default
        guard fm.fileExists(atPath: directory.path) else { return 0 }
        let keys: Set<URLResourceKey> = [.isRegularFileKey, .fileSizeKey, .isSymbolicLinkKey]
        guard let files = fm.enumerator(at: directory, includingPropertiesForKeys: Array(keys)) else { return nil }
        var total: Int64 = 0
        for case let file as URL in files {
            guard let values = try? file.resourceValues(forKeys: keys) else { return nil }
            if values.isRegularFile == true && values.isSymbolicLink == false { total += Int64(values.fileSize ?? 0) }
        }
        return total
    }

    private static func oldDownloads() throws -> [URL: Int64] {
        let fm = FileManager.default
        let cutoff = min(Date().addingTimeInterval(-86400), GeneralPreferences.sessionStart)
        let dirs = try fm.contentsOfDirectory(at: fm.temporaryDirectory, includingPropertiesForKeys: nil)
        var eligible: [URL: Int64] = [:]
        for dir in dirs {
            guard dir.lastPathComponent.range(of: "^arca-url-ipa-[0-9A-Fa-f]{8}$", options: .regularExpression) != nil,
                  let meta = try? dir.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey, .creationDateKey]),
                  meta.isDirectory == true, meta.isSymbolicLink == false,
                  let created = meta.creationDate, created < cutoff,
                  let files = try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil) else { continue }
            for file in files where file.pathExtension.lowercased() == "ipa" {
                guard let info = try? file.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .contentModificationDateKey, .fileSizeKey]),
                      info.isRegularFile == true, info.isSymbolicLink == false,
                      let modified = info.contentModificationDate, modified < cutoff else { continue }
                eligible[file] = Int64(info.fileSize ?? 0)
            }
        }
        return eligible
    }

    static func read(removing confirmed: Set<URL>) throws -> ArcaStorageSnapshot {
        let fm = FileManager.default
        var downloads = try oldDownloads()
        for file in confirmed where downloads[file] != nil {
            try fm.removeItem(at: file)
            downloads[file] = nil
        }
        let support = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
        let caches = fm.urls(for: .cachesDirectory, in: .userDomainMask).first
        return Self(managed: size(support?.appendingPathComponent("Arca/ManagedApps")),
                    icons: size(caches?.appendingPathComponent("ArcaIcons")), expired: downloads)
    }
}

@MainActor
private final class ArcaStorageViewController: UITableViewController {
    private var snapshot: ArcaStorageSnapshot?
    private var errorMessage: String?
    private var scanning = false

    override func viewDidLoad() {
        super.viewDidLoad()
        title = L("Manage Storage")
        navigationItem.largeTitleDisplayMode = .never
        tableView.backgroundColor = ArcaTheme.canvasBackground
        tableView.separatorColor = ArcaTheme.separator
        tableView.register(UITableViewCell.self, forCellReuseIdentifier: "Storage")
        scan()
    }

    private func scan(removing files: Set<URL> = []) {
        guard !scanning else { return }
        scanning = true
        errorMessage = nil
        tableView.reloadData()
        Task { [weak self] in
            let result = await Task.detached(priority: .utility) {
                Result { try ArcaStorageSnapshot.read(removing: files) }
            }.value
            guard let self else { return }
            self.scanning = false
            switch result {
            case .success(let value): self.snapshot = value
            case .failure:
                self.snapshot = nil
                self.errorMessage = L("Could not read or clear all temporary downloads. Tap Retry.")
            }
            self.tableView.reloadData()
        }
    }

    override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int { 4 }
    override func tableView(_ tableView: UITableView, titleForFooterInSection section: Int) -> String? {
        errorMessage ?? L("Only temporary IPA downloads older than 24 hours can be cleared. Renewal archives, icons, pairing and signing data are kept.")
    }
    override func tableView(_ tableView: UITableView, cellForRowAt path: IndexPath) -> UITableViewCell {
        let cell = tableView.dequeueReusableCell(withIdentifier: "Storage", for: path)
        cell.backgroundColor = ArcaTheme.groupedSurfaceBackground
        var cfg = UIListContentConfiguration.valueCell()
        cfg.textProperties.numberOfLines = 0
        cell.selectionStyle = .none
        if path.row == 3 {
            let available = !scanning && (errorMessage != nil || snapshot?.expired.isEmpty == false)
            cfg.text = errorMessage == nil ? L("Clear Temporary Downloads") : L("Retry")
            cfg.textProperties.color = available ? ArcaTheme.accent : ArcaTheme.secondaryText
            cell.selectionStyle = available ? .default : .none
        } else {
            cfg.text = [L("Renewal Archives"), L("App Icons"), L("Temporary Downloads")][path.row]
            let sizes: [Int64?] = [snapshot?.managed, snapshot?.icons, snapshot.map { $0.expired.values.reduce(0, +) }]
            cfg.secondaryText = scanning ? "…" : sizes[path.row].map { ByteCountFormatter.string(fromByteCount: $0, countStyle: .file) } ?? L("Unavailable")
        }
        cell.contentConfiguration = cfg
        return cell
    }
    override func tableView(_ tableView: UITableView, didSelectRowAt path: IndexPath) {
        tableView.deselectRow(at: path, animated: true)
        guard path.row == 3, !scanning else { return }
        if errorMessage != nil {
            scan()
            return
        }
        guard let snapshot, !snapshot.expired.isEmpty else { return }
        let files = Set(snapshot.expired.keys)
        let alert = UIAlertController(title: L("Clear Temporary Downloads"), message: L("Remove %lld old temporary IPA file(s)?", files.count), preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: L("Cancel"), style: .cancel))
        alert.addAction(UIAlertAction(title: L("Clear"), style: .destructive) { [weak self] _ in self?.scan(removing: files) })
        present(alert, animated: true)
    }
}
