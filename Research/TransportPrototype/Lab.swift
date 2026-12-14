import Security
import UniformTypeIdentifiers
import UIKit
import Network

@main
final class LabApp: UIResponder, UIApplicationDelegate {}

final class LabScene: UIResponder, UIWindowSceneDelegate {
    var window: UIWindow?
    private let lab = LabController()

    func scene(_ scene: UIScene, willConnectTo session: UISceneSession,
               options connectionOptions: UIScene.ConnectionOptions) {
        guard let scene = scene as? UIWindowScene else { return }
        let window = UIWindow(windowScene: scene)
        window.rootViewController = lab
        self.window = window
        window.makeKeyAndVisible()
        if !connectionOptions.urlContexts.isEmpty {
            lab.receive(connectionOptions.urlContexts, cold: true)
        }
    }

    func scene(_ scene: UIScene, openURLContexts contexts: Set<UIOpenURLContext>) {
        lab.receive(contexts, cold: false)
    }
}

final class LabController: UIViewController {
    private let manager = TransportManager()
    private let monitor = NWPathMonitor()
    private var paths = PathChanges<NWPath>()
    private var activeTrace: ProbeTrace?
    private enum StopSource: String { case user, path, editing, background, resume }
    private var generation = 0
    private var pendingChange: Task<Void, Never>?
    private var busy = false
    private var lastGood: Endpoint?
    private var history = [String]()
    private let target = UITextField()
    private let port = UITextField()
    private let pairing = UILabel()
    private let traceLabel = UILabel()
    private let selectedName = UILabel()
    private weak var activePicker: UIDocumentPickerViewController?
    private var processingFile = false
    private var importSteps = [String]()
    private var pendingDocument: URL?
    private let confirmBox = UIStackView()
    private let status = UILabel()
    private let failure = UILabel()
    private let log = UILabel()
    private let cover = UIView()
    private let stack = UIStackView()

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemBackground
        let scroll = UIScrollView()
        scroll.keyboardDismissMode = .onDrag
        scroll.translatesAutoresizingMaskIntoConstraints = false
        stack.axis = .vertical
        stack.spacing = 14
        stack.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(scroll)
        scroll.addSubview(stack)
        NSLayoutConstraint.activate([
            scroll.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
            scroll.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            scroll.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            stack.topAnchor.constraint(equalTo: scroll.contentLayoutGuide.topAnchor, constant: 20),
            stack.leadingAnchor.constraint(equalTo: scroll.contentLayoutGuide.leadingAnchor, constant: 20),
            stack.trailingAnchor.constraint(equalTo: scroll.contentLayoutGuide.trailingAnchor, constant: -20),
            stack.bottomAnchor.constraint(equalTo: scroll.contentLayoutGuide.bottomAnchor, constant: -24),
            stack.widthAnchor.constraint(equalTo: scroll.frameLayoutGuide.widthAnchor, constant: -40)
        ])
        let title = UILabel()
        title.text = "Arca Transport Lab · D10"
        title.font = .preferredFont(forTextStyle: .title1)
        title.adjustsFontForContentSizeCategory = true
        stack.addArrangedSubview(title)
        let note = UILabel()
        note.text = "默认候选 · 10.7.0.1，端口 62078。仅在确认是本机 Device IP 后测试。自定义地址请直接修改下方输入框。L3 不验证身份。"
        note.numberOfLines = 0
        stack.addArrangedSubview(note)
        for field in [target, port] {
            field.placeholder = field === target ? "Device IPv4" : "Port"
            field.keyboardType = field === target ? .decimalPad : .numberPad
            field.borderStyle = .roundedRect
            field.autocorrectionType = .no
            field.addTarget(self, action: #selector(edited), for: .editingChanged)
            stack.addArrangedSubview(field)
        }
        target.text = "10.7.0.1"
        target.accessibilityLabel = "Device IPv4"
        port.accessibilityLabel = "Port"
        port.text = "62078"
        status.text = "等待测试 · 尚无协议结果"
        failure.text = "最近失败 · 无"
        for label in [status, failure, log] {
            label.numberOfLines = 0
            label.font = .preferredFont(forTextStyle: .body)
            label.adjustsFontForContentSizeCategory = true
        }
        stack.addArrangedSubview(status)
        stack.addArrangedSubview(failure)
        pairing.numberOfLines = 0
        stack.addArrangedSubview(pairing)
        refreshRecord()
        let hint = UILabel()
        hint.numberOfLines = 0
        hint.text = "可在这里选取，或在“文件”中长按配对文件，选择“打开方式” → Arca Transport Lab。导入成功会替换本机副本。"
        stack.addArrangedSubview(hint)
        button("本地导入配对文件", #selector(openLocalPicker))
        selectedName.lineBreakMode = .byTruncatingMiddle
        selectedName.accessibilityIdentifier = "LocalFilename"
        selectedName.isHidden = true
        stack.addArrangedSubview(selectedName)
        traceLabel.numberOfLines = 0
        traceLabel.accessibilityIdentifier = "ImportTrace"
        traceLabel.font = .preferredFont(forTextStyle: .footnote)
        traceLabel.text = "导入记录 · 等待操作"
        stack.addArrangedSubview(traceLabel)
        confirmBox.distribution = .fillEqually
        for (title, action) in [("确认导入", #selector(acceptDocument)), ("取消导入", #selector(cancelDocument))] {
            let button = UIButton(type:.system)
            button.setTitle(title, for:.normal)
            button.addTarget(self, action:action, for:.touchUpInside)
            button.heightAnchor.constraint(greaterThanOrEqualToConstant:44).isActive = true
            confirmBox.addArrangedSubview(button)
        }
        confirmBox.isHidden = true
        stack.addArrangedSubview(confirmBox)
        button("删除本地副本", #selector(deleteRecord))
        let scope = UILabel()
        scope.numberOfLines = 0
        scope.text = "仅识别文件结构，版本与来源未知。下方连接测试不使用配对文件。卸载前请删除钥匙串副本。"
        stack.addArrangedSubview(scope)
        button("Test connection", #selector(runTest))
        button("Cancel", #selector(cancel))
        button("Retry", #selector(runTest))
        button("Clear logs", #selector(clear))
        button("Copy sanitized diagnostics", #selector(copyReport))
        stack.addArrangedSubview(log)
        cover.frame = view.bounds
        cover.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        cover.backgroundColor = .systemBackground
        cover.isHidden = true
        view.addSubview(cover)
        let center = NotificationCenter.default
        center.addObserver(self, selector: #selector(pause), name: UIApplication.willResignActiveNotification, object: nil)
        center.addObserver(self, selector: #selector(resume), name: UIApplication.didBecomeActiveNotification, object: nil)
        monitor.pathUpdateHandler = { [weak self] path in
            DispatchQueue.main.async { self?.pathUpdated(path) }
        }
        monitor.start(queue: DispatchQueue(label: "LabPath"))
    }

    deinit { monitor.cancel() }

    private func button(_ title: String, _ action: Selector) {
        let b = UIButton(type: .system)
        b.setTitle(title, for: .normal)
        b.addTarget(self, action: action, for: .touchUpInside)
        b.heightAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true
        stack.addArrangedSubview(b)
    }

    private func record(_ result: Outcome, milliseconds: Int = 0, trace: ProbeTrace? = nil, source: StopSource? = nil) {
        let line = result.report(milliseconds: milliseconds)
        status.text = line + (result == .matched ? " · QueryType 匹配 com.apple.mobile.lockdown，未认证" : " · 未验证协议")
        if result != .matched { failure.text = "最近失败 · " + result.advice }
        let detail = trace?.summary ?? ""
        let stop = source.map { " cancel=" + $0.rawValue } ?? ""
        let entry = "D10 " + line + stop + (detail.isEmpty ? "" : "\n" + detail)
        history = Array((history + [entry]).suffix(12))
        log.text = history.joined(separator: "\n")
    }

    @objc private func runTest() {
        guard !busy, cover.isHidden else { return }
        view.endEditing(true)
        guard let host = target.text, !host.isEmpty else { return record(.noEndpoint) }
        guard let endpoint = Endpoint(host, port.text ?? "") else { return record(.configuration) }
        let trace = ProbeTrace()
        activeTrace = trace
        busy = true
        generation += 1
        let ticket = generation
        let existing = lastGood == endpoint ? endpoint : nil
        status.text = "L0 · 检查当前输入的候选端点…"
        let start = ProcessInfo.processInfo.systemUptime
        Task {
            await pendingChange?.value
            guard ticket == generation else { return }
            let results = await manager.run([], existing: existing, manual: endpoint, trace: trace)
            guard ticket == generation else { return }
            activeTrace = nil
            busy = false
            let result = results.last ?? .noEndpoint
            lastGood = result == .matched ? endpoint : nil
            record(result, milliseconds: Int((ProcessInfo.processInfo.systemUptime - start) * 1000), trace: trace)
        }
    }

    private func reset(_ reason: Outcome, source: StopSource, active: Bool? = nil) {
        if busy { record(reason, trace: activeTrace, source: source) }
        activeTrace = nil
        generation += 1
        lastGood = nil
        busy = false
        let previous = pendingChange
        pendingChange = Task { [manager] in
            await previous?.value
            await manager.invalidate(reason)
            if let active { await manager.setActive(active) }
        }
    }

    @objc private func edited() {
        reset(.changed, source: .editing)
        status.text = "输入已变更 · 等待测试"
    }

    private func pathUpdated(_ path: NWPath) {
        guard paths.update(path) else { return }
        reset(.changed, source: .path)
        status.text = "网络变化 · 确认目标仍属于本人后点 Retry"
    }

    @objc private func pause() {
        cover.isHidden = false
        reset(.changed, source: .background, active: false)
        status.text = "已暂停 · 返回后请重新测试"
    }

    @objc private func resume() {
        cover.isHidden = true
        reset(.changed, source: .resume, active: true)
    }

    @objc private func cancel() {
        guard busy else { return }
        reset(.cancelled, source: .user)
    }

    @objc private func clear() {
        history.removeAll()
        log.text = nil
        failure.text = "最近失败 · 无"
    }

    @objc private func copyReport() {
        guard !history.isEmpty else { return }
        UIPasteboard.general.setItems([["public.utf8-plain-text": history.joined(separator: "\n")]],
                                      options: [.localOnly: true, .expirationDate: Date().addingTimeInterval(120)])
        UIAccessibility.post(notification: .announcement, argument: "已复制脱敏诊断")
    }
}

private extension Outcome {
    var advice: String {
        switch self {
        case .noEndpoint: return "填写已确认的设备目标"
        case .configuration: return "核对 IPv4 与端口（1–65535）"
        case .refused: return "连接被拒绝，核对端口"
        case .connectTimeout: return "连接超时，核对路径"
        case .responseTimeout: return "已连接，等待协议响应超时"
        case .closedBeforeRequest: return "请求发送前连接已关闭，核对设备目标与回环路径"
        case .emptyReply: return "本地写入后未收到响应，无法判断是否需要配对"
        case .interrupted: return "连接中断，请复制下方阶段诊断"
        case .invalid, .oversized: return "响应无效或超限，核对协议"
        case .permission: return "系统拒绝访问，请检查权限"
        case .pairing: return "对端返回配对相关错误，停止测试"
        case .unreachable: return "端点不可达，核对目标与路由"
        case .cancelled: return "已取消"
        case .changed: return "路径已变更，请重新确认"
        case .unsupported: return "当前系统不支持所需连接"
        case .inactive: return "返回前台后再试"
        case .busy: return "等待当前测试结束"
        case .loopbackStopped: return "回送服务未运行"
        case .peerUnavailable: return "本地 peer 不可用"
        case .portBusy: return "端口占用，请核对已有服务"
        case .matched: return "类型匹配"
        }
    }
}

extension LabController: UIDocumentPickerDelegate, UIAdaptivePresentationControllerDelegate {
    private func refreshRecord() {
        var query = LocalRecord.query
        query[kSecReturnData as String] = true
        var item: CFTypeRef?
        let result = SecItemCopyMatching(query as CFDictionary, &item)
        if result == errSecItemNotFound {
            pairing.text = "未导入 · 未认证"
        } else if result == errSecSuccess, let bytes = item as? Data, let kind = RecordKind.inspect(bytes) {
            pairing.text = "本机保存 · " + kind.rawValue + " · 未认证"
        } else {
            pairing.text = "本机记录不可读 · 未认证"
        }
    }

    private func step(_ text: String) {
        importSteps.append(text)
        traceLabel.text = importSteps.enumerated().map { "\($0.offset + 1) · \($0.element)" }.joined(separator: "\n")
        view.layoutIfNeeded()
        if let scroll = stack.superview as? UIScrollView {
            let frame = traceLabel.convert(traceLabel.bounds, to: scroll)
            scroll.scrollRectToVisible(frame, animated: false)
        }
    }

    private func beginImport() {
        view.endEditing(true)
        importSteps.removeAll()
        selectedName.text = nil
        selectedName.isHidden = true
    }

    // Files may launch us with a URL or deliver it to an existing scene.
    // Do not read or replace anything until the user explicitly accepts.
    func receive(_ contexts: Set<UIOpenURLContext>, cold: Bool) {
        loadViewIfNeeded()
        guard !processingFile, pendingDocument == nil else {
            if pendingDocument != contexts.first?.url { step("已有导入，请先完成或取消") }
            return
        }
        if presentedViewController != nil {
            activePicker = nil
            dismiss(animated:false)
        }
        beginImport()
        guard contexts.count == 1, let url = contexts.first?.url, ImportFile.accepts(url) else {
            step("请从“文件”打开一个本地配对文件")
            return
        }
        pendingDocument = url
        selectedName.text = url.lastPathComponent
        selectedName.isHidden = false
        confirmBox.isHidden = false
        step(cold ? "文件打开 · 冷启动" : "文件打开 · 已运行")
        step("确认后才会读取并替换本机副本")
        view.layoutIfNeeded()
        if let scroll = stack.superview as? UIScrollView {
            scroll.scrollRectToVisible(confirmBox.convert(confirmBox.bounds, to:scroll), animated:false)
        }
    }

    @objc private func acceptDocument() {
        guard let url = pendingDocument else { step("等待文件"); return }
        pendingDocument = nil
        confirmBox.isHidden = true
        importDocument(url, picker:false)
    }

    @objc private func cancelDocument() {
        pendingDocument = nil
        confirmBox.isHidden = true
        selectedName.text = nil
        selectedName.isHidden = true
        step("已取消 · 未更改记录")
    }

    @objc private func openLocalPicker() {
        guard pendingDocument == nil, !processingFile, presentedViewController == nil else {
            step("请先结束当前操作")
            return
        }
        beginImport()
        var types: [UTType] = [.propertyList, .xml, UTType(importedAs:"org.example.arca.mobiledevicepairing")]
        for ext in ImportFile.extensions {
            for type in UTType.types(tag:ext, tagClass:.filenameExtension, conformingTo:.data) where !types.contains(type) {
                types.append(type)
            }
        }
        let picker = UIDocumentPickerViewController(forOpeningContentTypes:types, asCopy:true)
        picker.shouldShowFileExtensions = true
        picker.delegate = self
        activePicker = picker
        step("等待选择 · 若系统未返回，请从“文件”直接打开")
        present(picker, animated:true) {
            picker.presentationController?.delegate = self
        }
    }

    func presentationControllerDidDismiss(_ presentationController: UIPresentationController) {
        if presentationController.presentedViewController === activePicker {
            step("选择器已关闭")
        }
    }

    func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) {
        guard controller === activePicker else { return }
        activePicker = nil
        step("已取消 · 未更改记录")
    }

    func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
        guard controller === activePicker else { step("过期的选择 · 未读取"); return }
        activePicker = nil
        step("已收到文件回调")
        guard urls.count == 1, let url = urls.first else { step("请选择一个文件"); return }
        importDocument(url, picker:true)
    }

    private func importDocument(_ url: URL, picker: Bool) {
        guard ImportFile.accepts(url) else { step(ImportFailure.unsupported.rawValue); return }
        selectedName.text = url.lastPathComponent
        selectedName.isHidden = false
        processingFile = true
        step("正在读取")
        // Acquire the grant before returning control to UIKit. Hold only until the read ends.
        let scoped = url.startAccessingSecurityScopedResource()
        let cleanup = ImportFile.removable(url, picker:picker, temporary:FileManager.default.temporaryDirectory)
        let read = {
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            return Result { try LocalRecord.load(url, temporary:cleanup) }
        }
        // Consume a picker copy while its lifetime is guaranteed. External URLs
        // are coordinated off the main thread, including provider downloads.
        let local = cleanup ? read() : nil
        DispatchQueue.global(qos:.userInitiated).async {
            func report(_ line: String) {
                DispatchQueue.main.async { self.step(line) }
            }
            do {
                let bytes = try (local ?? read()).get()
                report("读取成功 · \(bytes.count) 字节")
                try ImportFile.process(bytes, report:report, save:LocalRecord.save)
            } catch {
                report("停止 · " + ImportFailure.classify(error, fallback:.read).rawValue)
            }
            DispatchQueue.main.async {
                self.processingFile = false
                self.refreshRecord()
            }
        }
    }

    @objc private func deleteRecord() {
        guard !processingFile, pendingDocument == nil else { step("正在导入，请稍后删除"); return }
        let alert = UIAlertController(title:"删除钥匙串副本？", message:"原文件不受影响。", preferredStyle:.alert)
        alert.addAction(UIAlertAction(title:"取消",style:.cancel))
        alert.addAction(UIAlertAction(title:"删除",style:.destructive) { _ in
            let status = SecItemDelete(LocalRecord.query as CFDictionary)
            if status == errSecSuccess || status == errSecItemNotFound {
                self.selectedName.text = nil
                self.selectedName.isHidden = true
                self.importSteps.removeAll()
                self.step("本机副本已删除")
                self.refreshRecord()
            }
            else { self.pairing.text = "删除失败，请解锁后重试" }
        })
        present(alert,animated:true)
    }
}

private enum LocalRecord {
    static var query: [String:Any] {
        [kSecClass as String:kSecClassGenericPassword,
         kSecAttrService as String:"Arca.TransportLab.local",
         kSecAttrAccount as String:"record",
         kSecAttrSynchronizable as String:false]
    }

    static func load(_ url: URL, temporary: Bool) throws -> Data {
        if temporary {
            let result = Result { try ImportFile.readDocument(url) }
            let fm = FileManager.default
            if ImportFile.removable(url, picker:true, temporary:fm.temporaryDirectory) {
                do { try fm.removeItem(at:url) }
                catch {
                    if case .success = result { throw ImportFailure.cleanup }
                }
            }
            return try result.get()
        }
        let info = try url.resourceValues(forKeys:[.isRegularFileKey, .isSymbolicLinkKey, .isUbiquitousItemKey, .ubiquitousItemDownloadingStatusKey])
        guard info.isSymbolicLink != true, info.isRegularFile == true else { throw ImportFailure.unavailable }
        try ImportFile.checkCloud(ubiquitous:info.isUbiquitousItem == true,
            downloaded:info.ubiquitousItemDownloadingStatus == .current || info.ubiquitousItemDownloadingStatus == .downloaded)
        var issue: NSError?
        var result: Result<Data,Error>?
        NSFileCoordinator().coordinate(readingItemAt:url, options:.withoutChanges, error:&issue) { target in
            result = Result { try ImportFile.readDocument(target) }
        }
        if let issue { throw ImportFailure.classify(issue, fallback:.coordination) }
        guard let result else { throw ImportFailure.coordination }
        return try result.get()
    }

    static func save(_ bytes: Data) throws {
        let attributes: [String:Any] = [kSecValueData as String:bytes,
            kSecAttrAccessible as String:kSecAttrAccessibleWhenUnlockedThisDeviceOnly]
        var status = SecItemUpdate(query as CFDictionary, attributes as CFDictionary)
        if status == errSecItemNotFound {
            status = SecItemAdd(query.merging(attributes){_,new in new} as CFDictionary,nil)
        }
        guard status == errSecSuccess else { throw ImportFailure.storage }
        var check = query
        check[kSecReturnData as String] = true
        var stored: CFTypeRef?
        guard SecItemCopyMatching(check as CFDictionary,&stored) == errSecSuccess,
              (stored as? Data) == bytes else { throw ImportFailure.verify }
    }
}
