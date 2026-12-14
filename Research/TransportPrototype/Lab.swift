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

// Ephemeral presentation only. A completed read closes its transport.
struct LabState {
    var record = "正在读取配对状态"
    var stage: Int32 = 0
    private var finished = false
    var text: String {
        let auth = (4...10).contains(stage) ? "本次已认证" : "未认证"
        let link = stage < 2 ? "未连接" : (finished ? "连接已结束" : "已连接")
        return record + "\n" + auth + " · " + link
    }
    mutating func reset() { stage = 0; finished = false }
    mutating func finish() { finished = true }
    func shouldDiscover(_ result: Int32, manual: Bool, retried: Bool) -> Bool {
        !manual && !retried && (1...2).contains(stage) && [1,2,9].contains(result)
    }
}

final class LabController: UIViewController {
    private let monitor = NWPathMonitor()
    private var paths = PathChanges<NWPath>()
    private enum StopSource: String { case user, path, editing, background, resume }
    private var generation = 0
    private var busy = false
    private var history = [String]()
    private let target = UITextField()
    private let port = UITextField()
    private let pairing = UILabel()
    private var display = LabState() {
        didSet { pairing.text = display.text }
    }
    private var manualPort = false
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
        title.text = "Arca Transport Lab · D13"
        title.font = .preferredFont(forTextStyle: .title1)
        title.adjustsFontForContentSizeCategory = true
        stack.addArrangedSubview(title)
        let note = UILabel()
        note.text = "RPPairing · 49152 仅为候选。请先确认地址由当前代理回送到本机。只读测试，不自动配对。"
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
        port.text = "49152"
        status.text = "等待测试 · 尚无协议结果"
        failure.text = "最近失败 · 无"
        for label in [status, failure, log] {
            label.numberOfLines = 0
            label.font = .preferredFont(forTextStyle: .body)
            label.adjustsFontForContentSizeCategory = true
        }
        stack.addArrangedSubview(status)
        stack.addArrangedSubview(failure)
        pairing.accessibilityIdentifier = "PairingState"
        pairing.numberOfLines = 0
        stack.addArrangedSubview(pairing)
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
        refreshRecord()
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
        scope.text = "先测回环，再验证配对。已有记录无需重新配对。"
        stack.addArrangedSubview(scope)
#if ARCA_RP
        button("查找本机 RP 端口（可选）", #selector(discover))
#endif
        button("1 · 测试回环", #selector(runTest))
#if ARCA_RP
        button("2 · 验证配对与只读服务", #selector(readService))
        button("本机配对（无记录时）", #selector(createPair))
#endif
        button("Cancel", #selector(cancel))
        button("Clear logs", #selector(clear))
        button("Copy sanitized diagnostics", #selector(copyReport))
        stack.addArrangedSubview(log)
        cover.frame = view.bounds
        cover.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        cover.backgroundColor = .systemBackground
        cover.isHidden = true
        view.addSubview(cover)
        let center = NotificationCenter.default
        center.addObserver(self, selector: #selector(unlocked), name: UIApplication.protectedDataDidBecomeAvailableNotification, object: nil)
        center.addObserver(self, selector: #selector(background), name: UIApplication.didEnterBackgroundNotification, object: nil)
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

#if ARCA_RP
    private var attempt: RPAttempt?
    private var discovery: RPDiscovery?

    @objc private func discover() { lookupPort() }

    private func lookupPort(retry: RPMode? = nil) {
        guard !busy, discovery == nil else { return }
        view.endEditing(true)
        let previous = status.text
        status.text = "正在查找本机 RP 端口…"
        let lookup = RPDiscovery()
        discovery = lookup
        lookup.find { [weak self, weak lookup] value in
            guard let self, let lookup, self.discovery === lookup else { return }
            self.discovery = nil
            guard let value, String(value) != self.port.text else {
                self.status.text = retry == nil ? "未发现其他本机端口，保留当前输入" : previous
                return
            }
            self.port.text = String(value)
            self.manualPort = false
            if let retry {
                self.runRP(retry, retried:true)
            } else {
                self.display.reset()
                self.status.text = "已填入本机候选端口，确认设备地址后再测试"
            }
        }
    }

    @objc private func readService() { runRP(.read) }

    @objc private func createPair() {
        guard !busy, presentedViewController == nil else { return }
        guard SecItemCopyMatching(LocalRecord.query as CFDictionary,nil) == errSecItemNotFound else {
            status.text = "已有记录或钥匙串不可用，不会覆盖。请直接验证只读服务。"
            return
        }
        let alert = UIAlertController(title:"仅与这台 iPhone 配对",
            message:"确认当前地址由代理回送到本机。系统可能请求信任。新记录仅保存到本机钥匙串。",preferredStyle:.alert)
        alert.addAction(UIAlertAction(title:"取消",style:.cancel))
        alert.addAction(UIAlertAction(title:"开始配对",style:.default) { [weak self] _ in self?.runRP(.create) })
        present(alert,animated:true)
    }

    private func runRP(_ mode: RPMode, retried: Bool = false) {
        guard !busy, cover.isHidden, !processingFile, pendingDocument == nil else { return }
        discovery?.stop()
        discovery = nil
        view.endEditing(true)
        guard let ep = Endpoint(target.text ?? "", port.text ?? ""),
              let ip = IPv4Address(ep.host) else {
            status.text = "请核对本机回送地址和 RP 端口"
            return
        }
        display.reset()
        let bytes: Data
        if mode == .read {
            var query = LocalRecord.query
            query[kSecReturnData as String] = true
            var item: CFTypeRef?
            guard SecItemCopyMatching(query as CFDictionary,&item) == errSecSuccess,
                  let value = item as? Data, let kind = RecordKind.inspect(value), kind != .classic else {
                refreshRecord()
                status.text = "未能加载 RPPairing，请查看配对状态"
                return
            }
            bytes = value
        } else { bytes = Data() }
        busy = true
        generation += 1
        let ticket = generation
        let ipNumber = ip.rawValue.reduce(UInt32(0)) { ($0 << 8) | UInt32($1) }
        if !retried { history = [] } else { history.append("D13 · 复核本机发现的 RP 端口") }
        log.text = ""
        failure.text = "最近失败 · 无"
        let job = RPAttempt(mode: mode, store: LocalRecord.addPaired) { [weak self] step, line in
            guard let self, self.generation == ticket else { return }
            self.display.stage = step
            self.status.text = line
            self.history.append("D13 " + line)
            self.log.text = self.history.joined(separator:"\n")
        }
        attempt = job
        status.text = "正在测试本机回送路径"
        DispatchQueue.global(qos:.userInitiated).async {
            let result = job.run(bytes, ipNumber, ep.port)
            DispatchQueue.main.async {
                guard self.generation == ticket else { return }
                self.busy = false
                self.attempt = nil
                let reason = job.message(result)
                let line = result == 0 ? reason : self.status.text.map { $0 + " · " + reason } ?? reason
                self.status.text = line
                if mode == .create { self.refreshRecord() }
                self.display.finish()
                if result != 0 { self.failure.text = "最近失败 · " + line }
                self.history.append("D13 " + line)
                self.log.text = self.history.joined(separator:"\n")
                if mode != .create && self.display.shouldDiscover(result, manual:self.manualPort, retried:retried) {
                    self.lookupPort(retry:mode)
                }
            }
        }
    }
#endif
    @objc private func runTest() {
#if ARCA_RP
        runRP(.route)
#else
        status.text = "仅导入测试构建，未链接通信组件"
#endif
    }

    private func reset(source: StopSource) {
#if ARCA_RP
        discovery?.stop()
        discovery = nil
        attempt?.stop()
        attempt = nil
        if busy {
            history.append("D13 · 中止 · " + source.rawValue)
            log.text = history.joined(separator:"\n")
            status.text = "已中止"
        }
#endif
        display.reset()
        if source == .resume { refreshRecord() }
        generation += 1
        busy = false
    }

    @objc private func unlocked() { refreshRecord() }

    @objc private func edited(_ field: UITextField) {
        if field === port { manualPort = true }
        reset(source: .editing)
        status.text = "输入已变更 · 等待测试"
    }

    private func pathUpdated(_ path: NWPath) {
        guard paths.update(path) else { return }
        reset(source: .path)
        status.text = "网络变化 · 请重新测试回环"
    }

    @objc private func pause() {
        cover.isHidden = false
        // A system consent sheet temporarily deactivates the app.
        if !busy { background() }
    }
    @objc private func background() {
        reset(source: .background)
        status.text = "已暂停 · 返回后请重新测试"
    }

    @objc private func resume() {
        cover.isHidden = true
        if !busy { reset(source: .resume) }
    }

    @objc private func cancel() {
        #if ARCA_RP
        guard busy || discovery != nil else { return }
#endif
        reset(source: .user)
        status.text = "已取消"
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

extension LabController: UIDocumentPickerDelegate, UIAdaptivePresentationControllerDelegate {
    private func refreshRecord() {
        var query = LocalRecord.query
        query[kSecReturnData as String] = true
        var item: CFTypeRef?
        let result = SecItemCopyMatching(query as CFDictionary, &item)
        if result == errSecItemNotFound {
            display.record = "未找到配对记录 · 请导入或配对"
        } else if result == errSecSuccess, let bytes = item as? Data, let kind = RecordKind.inspect(bytes) {
            display.record = "已有配对记录 · " + kind.rawValue + " · 已保存 · 已加载"
        } else if result == errSecSuccess {
            display.record = "已有配对记录 · 已保存 · 格式无法加载"
        } else if result == errSecMissingEntitlement {
            display.record = "钥匙串权限不足，请核对重签身份"
        } else {
            display.record = "钥匙串暂不可读 · 解锁后重试"
        }
        if importSteps.isEmpty && pendingDocument == nil && !processingFile {
            traceLabel.text = nil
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
        reset(source: .editing)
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
                self.reset(source: .user)
                self.selectedName.text = nil
                self.selectedName.isHidden = true
                self.importSteps.removeAll()
                self.step("本机副本已删除")
                self.refreshRecord()
            }
            else { self.status.text = "删除失败，请解锁后重试" }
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

#if ARCA_RP
private extension LocalRecord {
    // Only an explicit new pairing may add a record. Never replace an imported one.
    static func addPaired(_ bytes: Data) -> Bool {
        guard RecordKind.inspect(bytes) == .remote else { return false }
        var add = query
        add[kSecValueData as String] = bytes
        add[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        guard SecItemAdd(add as CFDictionary,nil) == errSecSuccess else { return false }
        var check = query
        check[kSecReturnData as String] = true
        var stored: CFTypeRef?
        return SecItemCopyMatching(check as CFDictionary,&stored) == errSecSuccess && (stored as? Data) == bytes
    }
}

private enum RPMode: UInt8 { case route = 0, read = 1, create = 2 }
// The worker owns the callback context for exactly one synchronous FFI call.
private final class RPAttempt: @unchecked Sendable {
    private let lock = NSLock()
    private var cancelled = false
    private let update: (Int32, String) -> Void
    let mode: RPMode
    private let store: (Data) -> Bool
    init(mode:RPMode, store:@escaping (Data)->Bool, update: @escaping (Int32, String) -> Void) {
        self.mode = mode
        self.store = store
        self.update = update
    }
    private func accept(_ bytes: Data) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return !cancelled && mode == .create && store(bytes)
    }
    func stop() { lock.lock(); cancelled = true; lock.unlock() }
    private func progress(_ step: Int32) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        if cancelled { return false }
        if step == 0 { return true }
        let stages = [
            "连接 RP 端点", "TCP 已连接，等待 RP 握手", "RP 握手通过，验证配对",
            "配对验证通过，请求隧道端口", "连接协商的隧道端口", "建立 TLS-PSK / CDTunnel",
            "隧道已建立，发现 RSD 服务", "RSD 已响应，连接受信任服务",
            "服务已接入，只读查询系统版本", "只读响应有效", "等待系统配对确认", "保存并回读配对记录"
        ]
        guard (1...stages.count).contains(Int(step)) else { return false }
        let line = stages[Int(step)-1]
        DispatchQueue.main.async { self.update(step,line) }
        return true
    }
    func run(_ data:Data, _ ip:UInt32, _ port:UInt16) -> Int32 {
        data.withUnsafeBytes { (buffer:UnsafeRawBufferPointer) in
            arca_probe(mode.rawValue, buffer.bindMemory(to:UInt8.self).baseAddress,buffer.count,ip,port,
                       Unmanaged.passUnretained(self).toOpaque(), { context, step in
                guard let context else { return false }
                return Unmanaged<RPAttempt>.fromOpaque(context).takeUnretainedValue().progress(step)
            }, { context, bytes, count in
                guard let context, let bytes, (1...131072).contains(count) else { return false }
                return Unmanaged<RPAttempt>.fromOpaque(context).takeUnretainedValue().accept(Data(bytes:bytes,count:count))
            })
        }
    }
    func message(_ code:Int32) -> String {
        switch code {
        case 0:
            switch mode {
            case .route: return "L3 · RP 握手通过，未验证身份"
            case .read: return "配对、隧道、RSD 和只读查询通过"
            case .create: return "配对记录已保存，请验证只读服务"
            }
        case 7: return "当前端点需要额外 PIN，请使用已有配对文件"
        case 8: return "新记录未能保存或回读"
        case 9: return "连接被拒绝，请核对 RP 端口"
        case 10: return "系统拒绝连接，请核对回送对端和本地网络权限"
        case 1: return "当前步骤未通过"
        case 2: return "超时"
        case 3: return "已取消"
        case 4: return "请使用本机私有地址和 RP 高位端口，不能用 62078"
        case 5: return "RPPairing 记录或密钥不匹配"
        default: return "本机协议组件未完成"
        }
    }
}

// Browse only on loopback. Never replace the user's peer address with a Bonjour host.
private final class RPDiscovery: NSObject, NetServiceDelegate {
    private var browser: NWBrowser?
    private var service: NetService?
    private var complete: ((Int?) -> Void)?
    func find(_ done: @escaping (Int?) -> Void) {
        complete = done
        let params = NWParameters()
        params.requiredInterfaceType = .loopback
        let browser = NWBrowser(for:.bonjour(type:"_remotepairing._tcp",domain:"local."),using:params)
        self.browser = browser
        browser.browseResultsChangedHandler = { [weak self] results,_ in
            guard let self, self.complete != nil else { return }
            guard results.count == 1 else { self.finish(nil); return }
            guard self.service == nil, let result = results.first,
                  case let .service(name,type,domain,_) = result.endpoint else { return }
            let value = NetService(domain:domain,type:type,name:name)
            self.service = value
            value.delegate = self
            value.resolve(withTimeout:3)
        }
        browser.start(queue:.main)
        DispatchQueue.main.asyncAfter(deadline:.now()+5) { [weak self] in self?.finish(nil) }
    }
    func netServiceDidResolveAddress(_ sender:NetService) {
        guard sender === service else { return }
        finish((1024...65535).contains(sender.port) && sender.port != 62078 ? sender.port : nil)
    }
    private func finish(_ value:Int?) {
        let done = complete
        stop()
        done?(value)
    }
    func stop() {
        complete = nil
        browser?.cancel()
        service?.stop()
        service = nil
        browser = nil
    }
}
#endif
