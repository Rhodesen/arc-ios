#if ARCA_REAL_ENGINE
import UIKit
import UniformTypeIdentifiers
import CryptoKit

@MainActor
final class ManagedAppViewController: UITableViewController, UIDocumentPickerDelegate {
    private let app: InstalledAppItem
    private weak var coordinator: ArcaCoordinator?
    private var pickingUpdate = false
    private var busy = false
    private var documents: [URL] = []
    private var events: [RenewalEvent] = []
    private var origin = ""
    private var archiveStatus = ""
    private var archiveManifest: ArcaManagedAppArchive?
    private var directory: URL {
        let key = SHA256.hash(data: Data(app.id.utf8)).map { String(format: "%02x", $0) }.joined()
        return FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Arca/DocumentCopies").appendingPathComponent(key)
    }

    init(app: InstalledAppItem, coordinator: ArcaCoordinator?) {
        self.app = app
        self.coordinator = coordinator
        super.init(style: .insetGrouped)
        title = app.name
    }

    required init?(coder: NSCoder) { fatalError("Programmatic UIKit only") }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        reload()
    }

    private func reload() {
        events = RenewalEvent.history(app.id)
        let receipt = RenewalReceipt.load(app.id)
        origin = receipt.map { $0.pending ? L("Pending verification") : ($0.sourceHost ?? ($0.fromURL ? L("Web download") : L("Local import"))) } ?? L("Unknown")
        archiveManifest = nil
        archiveStatus = L("No archive")
        if let archive = ArcaManagedAppStore.loadArchive(forBundleID: app.id) {
            archiveManifest = archive.manifest
            let digest = archive.manifest.sha256
            archiveStatus = digest == nil ? L("Legacy archive without checksum") :
                (digest != receipt?.sourceDigest ? L("Archive from a different install") : archive.manifest.archivedAt.formatted())
        }
        let fm = FileManager.default
        let folders = (try? fm.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []
        documents = folders.compactMap {
            try? fm.contentsOfDirectory(at: $0, includingPropertiesForKeys: nil).first
        }.sorted { $0.path < $1.path }
        tableView.reloadData()
    }

    override func numberOfSections(in tableView: UITableView) -> Int { 4 }

    override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        [3, archiveManifest == nil ? 1 : 4, documents.count + 1, max(events.count, 1)][section]
    }

    override func tableView(_ tableView: UITableView, titleForHeaderInSection section: Int) -> String? {
        [L("Source and updates"), L("IPA archive"), L("Document backups"), L("Renewal history")][section]
    }

    override func tableView(_ tableView: UITableView, titleForFooterInSection section: Int) -> String? {
        section == 2 ? L("Choose a file exported by the app. Tap a copy to save it to Files, then import it in the original app. Swipe to delete. Private app data is not included.") : nil
    }

    override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = UITableViewCell(style: .subtitle, reuseIdentifier: nil)
        var content = cell.defaultContentConfiguration()
        let row = indexPath.row
        var action = false
        switch indexPath.section {
        case 0:
            content.text = [origin, L("Choose update IPA"), L("Update from HTTPS link")][row]
            content.secondaryText = row == 0 ? app.version + " · " + app.id : nil
            action = row > 0
        case 1:
            content.text = [archiveStatus, L("Review archived IPA"), L("Verify and export IPA"), L("Delete archive")][row]
            action = row != 0
        case 2:
            action = true
            if row == 0 { content.text = L("Back up a file") }
            else {
                let file = documents[row - 1]
                content.text = file.lastPathComponent
                content.secondaryText = (try? file.deletingLastPathComponent().resourceValues(forKeys: [.creationDateKey]))?.creationDate?.formatted()
            }
        default:
            content.text = L("No renewal history")
            if !events.isEmpty {
                let event = events[row]
                content.text = L(event.result) + " · " + event.date.formatted()
                content.secondaryText = event.expiry.map { L("Expires") + " " + $0.formatted() }
            }
        }
        if action { content.textProperties.color = indexPath.section == 1 && row == 3 ? .systemRed : view.tintColor }
        cell.selectionStyle = action ? .default : .none
        cell.contentConfiguration = content
        return cell
    }

    private func message(_ text: String) {
        let alert = UIAlertController(title: text, message: nil, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: L("OK"), style: .default))
        present(alert, animated: true)
    }

    override func tableView(_ tableView: UITableView, didSelectRowAt path: IndexPath) {
        tableView.deselectRow(at: path, animated: true)
        guard !busy else { return }
        switch (path.section, path.row) {
        case (0, 2):
            coordinator?.presentIPAImportFromURL(expectedID: app.id)
        case (0, 1), (2, 0):
            pickingUpdate = path.section == 0
            let type = pickingUpdate ? (UTType(filenameExtension: "ipa") ?? .data) : UTType.data
            let picker = UIDocumentPickerViewController(forOpeningContentTypes: [type], asCopy: true)
            picker.delegate = self
            present(picker, animated: true)
        case (1, 1):
            guard let archive = ArcaManagedAppStore.loadArchive(forBundleID: app.id),
                  archive.manifest == archiveManifest else { reload(); return }
            let alert = UIAlertController(title: L("Review archived IPA"),
                message: archive.manifest.sha256 == nil
                    ? L("This older archive has no checksum. Continue only if you trust the IPA and have checked its version.")
                    : L("Check the version and permissions before reinstalling. This archive may be older than the installed app."),
                preferredStyle: .alert)
            alert.addAction(UIAlertAction(title: L("Cancel"), style: .cancel))
            alert.addAction(UIAlertAction(title: L("Review"), style: .default) { [weak self] _ in
                guard let self else { return }
                self.working(true)
                Task {
                    defer { self.working(false) }
                    if let expected = archive.manifest.sha256 {
                        let valid = await Task.detached { (try? ArcaManagedAppStore.digest(archive.ipaURL)) == expected }.value
                        guard valid else { self.message(L("Archive verification failed.")); return }
                    }
                    self.coordinator?.presentSigningFlow(for: archive.ipaURL, fromPicker: false, expectedID: self.app.id) { [weak self] in self?.reload() }
                }
            })
            present(alert, animated: true)
        case (1, 2):
            guard let archive = ArcaManagedAppStore.loadArchive(forBundleID: app.id),
                  let digest = archive.manifest.sha256 else { message(L("Missing checksum. Keep the original IPA.")); return }
            working(true)
            Task {
                let valid = await Task.detached { (try? ArcaManagedAppStore.digest(archive.ipaURL)) == digest }.value
                working(false)
                guard valid else { message(L("Archive verification failed.")); return }
                present(UIDocumentPickerViewController(forExporting: [archive.ipaURL], asCopy: true), animated: true)
            }
        case (1, 3):
            guard let expected = archiveManifest else { return }
            let alert = UIAlertController(title: L("Delete archive"), message: L("Full re-signing will require the original IPA. The installed app and its data will stay."), preferredStyle: .alert)
            alert.addAction(UIAlertAction(title: L("Cancel"), style: .cancel))
            alert.addAction(UIAlertAction(title: L("Delete archive"), style: .destructive) { [weak self] _ in
                guard let self else { return }
                let id = self.app.id
                self.working(true)
                Task {
                    let removed = await Task.detached { ArcaManagedAppStore.removeArchive(forBundleID: id, expected: expected) }.value
                    if !removed { self.message(L("Could not delete the archive.")) }
                    self.working(false)
                    self.reload()
                }
            })
            present(alert, animated: true)
        case (2, _):
            present(UIDocumentPickerViewController(forExporting: [documents[path.row - 1]], asCopy: true), animated: true)
        default: break
        }
    }

    private func working(_ active: Bool) {
        busy = active
        let spinner = UIActivityIndicatorView(style: .medium)
        spinner.startAnimating()
        navigationItem.rightBarButtonItem = active ? UIBarButtonItem(customView: spinner) : nil
    }

    override func tableView(_ tableView: UITableView, canEditRowAt path: IndexPath) -> Bool {
        path.section == 2 && path.row > 0 && !busy
    }

    override func tableView(_ tableView: UITableView, commit editingStyle: UITableViewCell.EditingStyle, forRowAt path: IndexPath) {
        guard editingStyle == .delete else { return }
        do {
            try FileManager.default.removeItem(at: documents[path.row - 1].deletingLastPathComponent())
            reload()
        } catch { message(L("Could not delete the backup.")) }
    }

    func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
        guard let source = urls.first else { return }
        if pickingUpdate {
            coordinator?.presentSigningFlow(for: source, fromPicker: true, expectedID: app.id) { [weak self] in self?.reload() }
            return
        }
        let folder = directory.appendingPathComponent(UUID().uuidString)
        working(true)
        Task {
            defer { working(false); reload() }
            do {
                try await Task.detached {
                    let fm = FileManager.default
                    guard try source.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true else { throw CocoaError(.fileReadUnsupportedScheme) }
                    var target = folder
                    try fm.createDirectory(at: target, withIntermediateDirectories: true)
                    do {
                        var values = URLResourceValues()
                        values.isExcludedFromBackup = true
                        try target.setResourceValues(values)
                        let copy = target.appendingPathComponent(source.lastPathComponent)
                        try fm.copyItem(at: source, to: copy)
                        try fm.setAttributes([.protectionKey: FileProtectionType.complete], ofItemAtPath: copy.path)
                        guard try ArcaManagedAppStore.digest(source) == ArcaManagedAppStore.digest(copy) else { throw CocoaError(.fileReadCorruptFile) }
                    } catch {
                        try? fm.removeItem(at: folder)
                        throw error
                    }
                }.value
            } catch { message(L("Could not back up this file.")) }
        }
    }
}
#endif
