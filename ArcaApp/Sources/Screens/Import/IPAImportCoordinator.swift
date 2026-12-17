import UIKit
import UniformTypeIdentifiers

/// Handles Phase 1 IPA import flow from the detached '+' Liquid Glass button menu.
/// Uses native UIDocumentPickerViewController (asCopy: true) and hands off to an honest preview sheet.
@MainActor
final class IPAImportCoordinator: NSObject, UIDocumentPickerDelegate, UIAdaptivePresentationControllerDelegate {

    private let environment: ArcaEnvironment
    private weak var coordinator: ArcaCoordinator?
    private weak var presenter: UIViewController?
    var onFinished: (() -> Void)?

    init(environment: ArcaEnvironment, coordinator: ArcaCoordinator? = nil) {
        self.environment = environment
        self.coordinator = coordinator
        super.init()
    }

    func start(from presenter: UIViewController) {
        self.presenter = presenter
        let ipaType = UTType("com.apple.itunes.ipa") ?? UTType(filenameExtension: "ipa") ?? .data
        let picker = UIDocumentPickerViewController(forOpeningContentTypes: [ipaType], asCopy: true)
        picker.delegate = self
        picker.allowsMultipleSelection = false
        picker.presentationController?.delegate = self
        presenter.present(picker, animated: !UIAccessibility.isReduceMotionEnabled)
    }

    // MARK: - UIDocumentPickerDelegate

    nonisolated func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
        let firstURL = urls.first
        Task { @MainActor in
            self.handlePickedURL(firstURL)
        }
    }

    nonisolated func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) {
        Task { @MainActor in
            self.onFinished?()
        }
    }

    // MARK: - UIAdaptivePresentationControllerDelegate

    nonisolated func presentationControllerDidDismiss(_ presentationController: UIPresentationController) {
        Task { @MainActor in
            self.onFinished?()
        }
    }

    // MARK: - Inspection & Handoff Sheet

    private func handlePickedURL(_ url: URL?) {
        guard let url, let presenter else {
            onFinished?()
            return
        }

        // When real P05 signing engine is active, hand off the picker copy directly to SigningPlanViewController!
        if environment.realEngine != nil, let coordinator {
            coordinator.presentSigningFlow(for: url, fromPicker: true) { [weak self] in
                self?.onFinished?()
            }
            return
        }

        let fileName = url.lastPathComponent
        let fileSize: Int64
        if let attrs = try? FileManager.default.attributesOfItem(atPath: url.path),
           let sizeNum = attrs[.size] as? NSNumber {
            fileSize = sizeNum.int64Value
        } else {
            fileSize = 0
        }

        // Remove the inbox copy once inspected so prototype does not accumulate orphaned archives.
        try? FileManager.default.removeItem(at: url)

        let summary = ImportedIPASummary(fileName: fileName, fileSizeBytes: fileSize, temporaryURL: nil)
        let previewVC = IPAImportPreviewViewController(summary: summary) { [weak self] in
            self?.onFinished?()
        }
        let nav = UINavigationController(rootViewController: previewVC)
        ArcaTheme.configureNavigationBar(nav.navigationBar, prefersLargeTitles: false)
        nav.modalPresentationStyle = .pageSheet
        if let sheet = nav.sheetPresentationController {
            sheet.detents = [.medium(), .large()]
            sheet.prefersGrabberVisible = true
        }
        nav.presentationController?.delegate = self
        presenter.present(nav, animated: !UIAccessibility.isReduceMotionEnabled)
    }
}

@MainActor
private final class IPAImportPreviewViewController: UITableViewController {
    private let summary: ImportedIPASummary
    private let onClose: () -> Void

    init(summary: ImportedIPASummary, onClose: @escaping () -> Void) {
        self.summary = summary
        self.onClose = onClose
        super.init(style: .insetGrouped)
    }

    required init?(coder: NSCoder) {
        fatalError("Programmatic UIKit only")
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        title = "导入 IPA"
        navigationItem.rightBarButtonItem = UIBarButtonItem(
            barButtonSystemItem: .close,
            target: self,
            action: #selector(closeTapped)
        )
        view.backgroundColor = ArcaTheme.canvasBackground
        tableView.backgroundColor = ArcaTheme.canvasBackground
        tableView.register(UITableViewCell.self, forCellReuseIdentifier: "ImportRow")
    }

    @objc private func closeTapped() {
        dismiss(animated: !UIAccessibility.isReduceMotionEnabled) { [onClose] in
            onClose()
        }
    }

    override func numberOfSections(in tableView: UITableView) -> Int {
        2
    }

    override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        section == 0 ? 2 : 1
    }

    override func tableView(_ tableView: UITableView, titleForHeaderInSection section: Int) -> String? {
        section == 0 ? "已选择的 IPA 文件" : "签名与安装状态"
    }

    override func tableView(_ tableView: UITableView, titleForFooterInSection section: Int) -> String? {
        guard section == 1 else { return nil }
        return "文件选择器与 IPA 元数据读取已连通。当前 D01 界面雏形尚未接入 P05 本地签名与 P06 安装引擎，因此不会执行实际签名或伪造安装成功。"
    }

    override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = tableView.dequeueReusableCell(withIdentifier: "ImportRow", for: indexPath)
        cell.backgroundColor = ArcaTheme.surfaceBackground
        cell.selectionStyle = .none
        var cfg = UIListContentConfiguration.valueCell()
        if indexPath.section == 0 {
            if indexPath.row == 0 {
                cfg.text = "文件名"
                cfg.secondaryText = summary.fileName
            } else {
                cfg.text = "大小"
                cfg.secondaryText = summary.formattedSize
            }
        } else {
            cfg.text = "本地签名与安装"
            cfg.secondaryText = "待接入 P05 / P06"
        }
        cell.contentConfiguration = cfg
        return cell
    }
}
