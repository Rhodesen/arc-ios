import UniformTypeIdentifiers
import Network

struct SigningVault: Vault {
    func query(_ id: String) -> Dict {
        [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: "arca.signing.v1",
         kSecAttrAccount as String: id, kSecAttrSynchronizable as String: false]
    }
    func read(_ id: String) throws -> Data? {
        var q = query(id)
        q[kSecReturnData as String] = true
        var value: CFTypeRef?
        let s = SecItemCopyMatching(q as CFDictionary, &value)
        if s == errSecItemNotFound { return nil }
        guard s == errSecSuccess, let data = value as? Data else { throw Issue("签名钥匙串读取失败") }
        return data
    }
    func store(_ data: Data, _ id: String) throws {
        let q = query(id)
        let attrs: Dict = [kSecAttrAccessible as String: kSecAttrAccessibleWhenUnlockedThisDeviceOnly, kSecValueData as String: data]
        var code = SecItemAdd(q.merging(attrs) { _, v in v } as CFDictionary, nil)
        if code == errSecDuplicateItem && !id.hasSuffix(".key") {
            code = SecItemUpdate(q as CFDictionary, attrs as CFDictionary)
        }
        try check(code == errSecSuccess, "签名材料未安全存储，已停止")
    }
}

private enum PairingVault {
    static var query: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: "Arca.TransportLab.local",
         kSecAttrAccount as String: "record",
         kSecAttrSynchronizable as String: false]
    }

    static func loadRecord() -> (data: Data?, summary: String) {
        var q = query
        q[kSecReturnData as String] = true
        var item: CFTypeRef?
        let status = SecItemCopyMatching(q as CFDictionary, &item)
        if status == errSecItemNotFound {
            return (nil, "未找到配对记录 · 请导入或本机自配对")
        }
        if status == errSecSuccess, let bytes = item as? Data, let kind = RecordKind.inspect(bytes) {
            if kind == .classic {
                return (nil, "已有配对记录 · Lockdown（需 RPPairing 才可用于 D13）")
            }
            return (bytes, "已有配对记录 · " + kind.rawValue + " · 已保存")
        }
        if status == errSecSuccess {
            return (nil, "已有配对记录 · 格式无法加载")
        }
        if status == errSecMissingEntitlement {
            return (nil, "钥匙串权限不足，请核对签名身份")
        }
        return (nil, "配对钥匙串暂不可读 · 解锁后重试")
    }

    static func exists() -> Bool {
        SecItemCopyMatching(query as CFDictionary, nil) != errSecItemNotFound
    }

    static func saveImported(_ bytes: Data) throws {
        let attrs: [String: Any] = [
            kSecValueData as String: bytes,
            kSecAttrAccessible as String: kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        ]
        var status = SecItemUpdate(query as CFDictionary, attrs as CFDictionary)
        if status == errSecItemNotFound {
            status = SecItemAdd(query.merging(attrs) { _, v in v } as CFDictionary, nil)
        }
        guard status == errSecSuccess else { throw ImportFailure.storage }
        var check = query
        check[kSecReturnData as String] = true
        var stored: CFTypeRef?
        guard SecItemCopyMatching(check as CFDictionary, &stored) == errSecSuccess,
              (stored as? Data) == bytes else { throw ImportFailure.verify }
    }

    static func addSelfPaired(_ bytes: Data) -> Bool {
        guard RecordKind.inspect(bytes) == .remote else { return false }
        var add = query
        add[kSecValueData as String] = bytes
        add[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        guard SecItemAdd(add as CFDictionary, nil) == errSecSuccess else { return false }
        var check = query
        check[kSecReturnData as String] = true
        var stored: CFTypeRef?
        return SecItemCopyMatching(check as CFDictionary, &stored) == errSecSuccess && (stored as? Data) == bytes
    }

    static func delete() -> Bool {
        let status = SecItemDelete(query as CFDictionary)
        return status == errSecSuccess || status == errSecItemNotFound
    }
}

private final class LoopbackDiscovery: NSObject, NetServiceDelegate {
    private var browser: NWBrowser?
    private var service: NetService?
    private var complete: ((Int?) -> Void)?

    func find(_ done: @escaping (Int?) -> Void) {
        complete = done
        let params = NWParameters()
        params.requiredInterfaceType = .loopback
        let browser = NWBrowser(for: .bonjour(type: "_remotepairing._tcp", domain: "local."), using: params)
        self.browser = browser
        browser.browseResultsChangedHandler = { [weak self] results, _ in
            guard let self, self.complete != nil else { return }
            guard results.count == 1 else { self.finish(nil); return }
            guard self.service == nil, let result = results.first,
                  case let .service(name, type, domain, _) = result.endpoint else { return }
            let value = NetService(domain: domain, type: type, name: name)
            self.service = value
            value.delegate = self
            value.resolve(withTimeout: 3)
        }
        browser.start(queue: .main)
        DispatchQueue.main.asyncAfter(deadline: .now() + 5) { [weak self] in self?.finish(nil) }
    }

    func netServiceDidResolveAddress(_ sender: NetService) {
        guard sender === service else { return }
        finish((1024...65535).contains(sender.port) && sender.port != 62078 ? sender.port : nil)
    }

    private func finish(_ value: Int?) {
        let done = complete
        stop()
        done?(value)
    }

    func cancel() {
        finish(nil)
    }

    func stop() {
        complete = nil
        browser?.cancel()
        service?.stop()
        service = nil
        browser = nil
    }
}

private final class TrustedDeviceBridge: @unchecked Sendable {
    private let lock = NSLock()
    private var cancelled = false
    private(set) var lastStage: Int32 = 0
    private let onStage: (Int32, String) -> Void
    private let store: (Data) -> Bool

    init(store: @escaping (Data) -> Bool = { _ in false }, onStage: @escaping (Int32, String) -> Void) {
        self.store = store
        self.onStage = onStage
    }

    func stop() {
        lock.lock()
        cancelled = true
        lock.unlock()
    }

    private func accept(_ bytes: Data) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return !cancelled && store(bytes)
    }

    private func progress(_ step: Int32) -> Bool {
        lock.lock()
        let isCancelled = cancelled
        if !isCancelled && step > 0 { lastStage = step }
        lock.unlock()
        if isCancelled { return false }
        if step == 0 { return true }
        let stages = [
            "连接本机 RP 端点", "TCP 已连接，等待 RP 握手", "RP 握手通过，验证配对",
            "配对验证通过，请求隧道端口", "连接协商的隧道端口", "建立 TLS-PSK / CDTunnel",
            "隧道已建立，发现 RSD 服务", "RSD 已响应，连接受信任服务",
            "受信任服务已接入，读取本机 UDID", "可信设备服务校验通过", "等待系统配对确认", "保存并回读配对记录"
        ]
        guard (1...stages.count).contains(Int(step)) else { return false }
        let text = stages[Int(step) - 1]
        DispatchQueue.main.async { self.onStage(step, text) }
        return true
    }

    func fetchUDID(record: Data, ip: UInt32, port: UInt16) -> (code: Int32, udid: String?, stage: Int32) {
        var buffer = [UInt8](repeating: 0, count: 128)
        let code: Int32 = record.withUnsafeBytes { raw in
            buffer.withUnsafeMutableBufferPointer { out in
                arca_rp_udid(
                    raw.bindMemory(to: UInt8.self).baseAddress, raw.count, ip, port,
                    Unmanaged.passUnretained(self).toOpaque(),
                    { context, step in
                        guard let context else { return false }
                        return Unmanaged<TrustedDeviceBridge>.fromOpaque(context).takeUnretainedValue().progress(step)
                    },
                    out.baseAddress, out.count
                )
            }
        }
        lock.lock()
        let reached = lastStage
        lock.unlock()
        guard code == 0 else { return (code, nil, reached) }
        let end = buffer.firstIndex(of: 0) ?? buffer.count
        let value = String(decoding: buffer[0..<end], as: UTF8.self)
        guard DeviceUDID.isValid(value) else { return (11, nil, reached) }
        return (0, value, reached)
    }

    func createSelfPairing(ip: UInt32, port: UInt16) -> Int32 {
        arca_rp_probe(
            2, nil, 0, ip, port,
            Unmanaged.passUnretained(self).toOpaque(),
            { context, step in
                guard let context else { return false }
                return Unmanaged<TrustedDeviceBridge>.fromOpaque(context).takeUnretainedValue().progress(step)
            },
            { context, bytes, count in
                guard let context, let bytes, (1...131072).contains(count) else { return false }
                return Unmanaged<TrustedDeviceBridge>.fromOpaque(context).takeUnretainedValue().accept(Data(bytes: bytes, count: count))
            }
        )
    }
}

private enum ExternalHandoff {
    static var pending: (url: URL, cold: Bool)?
    static weak var activePanel: SigningPanel?
}

@objc(ArcaSigningScene)
final class SigningScene: UIResponder, UIWindowSceneDelegate {
    var window: UIWindow?
    private let root = Lab()

    func scene(_ scene: UIScene, willConnectTo session: UISceneSession, options connectionOptions: UIScene.ConnectionOptions) {
        guard let windowScene = scene as? UIWindowScene else { return }
        let win = UIWindow(windowScene: windowScene)
        win.rootViewController = root
        win.makeKeyAndVisible()
        window = win
        if !connectionOptions.urlContexts.isEmpty {
            root.receiveExternalURLs(connectionOptions.urlContexts, cold: true)
        }
    }

    func scene(_ scene: UIScene, openURLContexts URLContexts: Set<UIOpenURLContext>) {
        root.receiveExternalURLs(URLContexts, cold: false)
    }
}

extension Lab {
    @objc func signingLab() {
        if busy {
            status.text = "正在恢复或验证 P04 会话，请稍候完成后再进入本地签名…"
            return
        }
        openSigningPanel(incoming: nil)
    }

    func openSigningPanel(incoming: (url: URL, kind: IncomingDocumentKind, cold: Bool)?) {
        do {
            let saved = try CredentialStore.load()
            if saved == nil && incoming?.kind != .pairing {
                throw Issue("未找到 P04 会话，请先完成 Apple ID 登录（或检查覆盖安装时的签名身份与 Bundle ID）。")
            }
            let panel = SigningPanel()
            if let saved {
                panel.manager = Materials(api: Portal(saved: saved), vault: SigningVault())
            }
            panel.modalPresentationStyle = .fullScreen
            ExternalHandoff.activePanel = panel
            present(panel, animated: true) {
                if let incoming {
                    panel.receiveExternalURL(incoming.url, kind: incoming.kind, cold: incoming.cold)
                }
            }
        } catch {
            status.text = (error as? Issue)?.text ?? "钥匙串不可用"
        }
    }

    func receiveExternalURLs(_ contexts: Set<UIOpenURLContext>, cold: Bool) {
        loadViewIfNeeded()
        guard contexts.count == 1, let url = contexts.first?.url, let kind = IPAImportPolicy.classify(url) else {
            let msg = "仅支持从“文件”打开单个本地 .ipa 或配对文件。"
            if let panel = ExternalHandoff.activePanel, panel.presentingViewController != nil {
                panel.showFeedback(msg)
            } else {
                status.text = msg
            }
            return
        }
        if let panel = ExternalHandoff.activePanel, panel.presentingViewController != nil {
            panel.receiveExternalURL(url, kind: kind, cold: cold)
            return
        }
        if busy {
            ExternalHandoff.pending = (url, cold)
            status.text = "已收到外部文件（\(url.lastPathComponent)），等待会话恢复后打开…"
            return
        }
        openSigningPanel(incoming: (url, kind, cold))
    }

    func deliverPendingExternalIfNeeded() {
        guard !busy, let item = ExternalHandoff.pending else { return }
        ExternalHandoff.pending = nil
        guard let kind = IPAImportPolicy.classify(item.url) else {
            status.text = "外部文件类型不受支持，仅支持本地 .ipa 或配对文件。"
            return
        }
        openSigningPanel(incoming: (item.url, kind, item.cold))
    }
}

final class SigningPanel: UIViewController, UIDocumentPickerDelegate, UIAdaptivePresentationControllerDelegate {
    var manager: Materials?
    let label = UILabel(), deviceStatus = UILabel(), buttons = UIStackView()
    let ipField = UITextField(), portField = UITextField()
    var work: URL?
    var working = false
    private var manualPort = false
    private var verifiedUDID: String?
    private var verifiedSource: DeviceResolutionSource?
    private var activeRP: TrustedDeviceBridge?
    private var activeDiscovery: LoopbackDiscovery?
    private var pickerSession = PickerSession()
    private weak var activePicker: UIDocumentPickerViewController?
    private var activePickerToken: UUID?
    private var pendingPairingURL: URL?
    let queue = DispatchQueue(label: "arca.sign.local")
    let sample = Bundle.main.url(forResource: "Probe", withExtension: "fixture")

    private static let savedIPKey = "arca.p05.device.ip"

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemBackground
        let stack = UIStackView()
        stack.axis = .vertical
        stack.spacing = 10
        stack.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(stack)

        let scroll = UIScrollView()
        scroll.keyboardDismissMode = .onDrag
        label.numberOfLines = 0
        label.font = .preferredFont(forTextStyle: .body)
        label.translatesAutoresizingMaskIntoConstraints = false
        scroll.addSubview(label)

        deviceStatus.numberOfLines = 0
        deviceStatus.font = .preferredFont(forTextStyle: .footnote)
        deviceStatus.textColor = .secondaryLabel

        let endpointRow = UIStackView()
        endpointRow.axis = .horizontal
        endpointRow.spacing = 8
        endpointRow.distribution = .fill
        ipField.placeholder = "本机回环 IP"
        ipField.text = UserDefaults.standard.string(forKey: Self.savedIPKey) ?? "10.7.0.1"
        ipField.keyboardType = .decimalPad
        ipField.borderStyle = .roundedRect
        ipField.autocorrectionType = .no
        ipField.addTarget(self, action: #selector(endpointEdited(_:)), for: .editingChanged)
        portField.placeholder = "RP 端口"
        portField.text = "49152"
        portField.keyboardType = .numberPad
        portField.borderStyle = .roundedRect
        portField.autocorrectionType = .no
        portField.widthAnchor.constraint(equalToConstant: 96).isActive = true
        portField.addTarget(self, action: #selector(endpointEdited(_:)), for: .editingChanged)
        endpointRow.addArrangedSubview(ipField)
        endpointRow.addArrangedSubview(portField)

        buttons.axis = .vertical
        buttons.spacing = 6
        stack.addArrangedSubview(scroll)
        stack.addArrangedSubview(deviceStatus)
        stack.addArrangedSubview(endpointRow)
        stack.addArrangedSubview(buttons)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 20),
            stack.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -20),
            stack.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 12),
            stack.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor, constant: -12),
            label.widthAnchor.constraint(equalTo: scroll.frameLayoutGuide.widthAnchor),
            label.topAnchor.constraint(equalTo: scroll.contentLayoutGuide.topAnchor),
            label.leadingAnchor.constraint(equalTo: scroll.contentLayoutGuide.leadingAnchor),
            label.bottomAnchor.constraint(equalTo: scroll.contentLayoutGuide.bottomAnchor)
        ])
        label.text = "P05 · 本地签名\n首次建议使用自有测试应用。预检只读，确认后才可写入。支持通过 D13 可信设备服务确认本机 UDID，并支持应用内选择或“文件 → 打开方式”导入 IPA 与配对文件。"
        let center = NotificationCenter.default
        center.addObserver(self, selector: #selector(didBackground), name: UIApplication.didEnterBackgroundNotification, object: nil)
        center.addObserver(self, selector: #selector(didResume), name: UIApplication.didBecomeActiveNotification, object: nil)
        refreshDeviceStatus()
        reset()
    }

    deinit {
        activeRP?.stop()
        activeDiscovery?.stop()
        NotificationCenter.default.removeObserver(self)
    }

    @objc private func didBackground() {
        activeRP?.stop()
        activeRP = nil
        activeDiscovery?.cancel()
        activeDiscovery = nil
        verifiedUDID = nil
        verifiedSource = nil
        refreshDeviceStatus()
    }

    @objc private func didResume() {
        refreshDeviceStatus()
    }

    @objc private func endpointEdited(_ field: UITextField) {
        if field === portField { manualPort = true }
        if field === ipField, let text = field.text?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty {
            UserDefaults.standard.set(text, forKey: Self.savedIPKey)
        }
        verifiedUDID = nil
        verifiedSource = nil
        refreshDeviceStatus()
    }

    func showFeedback(_ message: String) {
        DispatchQueue.main.async {
            self.label.text = message
        }
    }

    private func refreshDeviceStatus() {
        let pairing = PairingVault.loadRecord().summary
        let udidLine: String
        if verifiedUDID != nil, let source = verifiedSource {
            udidLine = "本机 UDID：已确认（\(source.label)）"
        } else {
            udidLine = "本机 UDID：尚未确认（预检时自动通过 D13 查询）"
        }
        deviceStatus.text = "D13 设备识别 · \(pairing)\n\(udidLine)"
    }

    func clear() { buttons.arrangedSubviews.forEach { $0.removeFromSuperview() } }

    func add(_ name: String, _ action: @escaping () -> Void) {
        let b = UIButton(type: .system)
        b.setTitle(name, for: .normal)
        b.addAction(UIAction { _ in action() }, for: .touchUpInside)
        buttons.addArrangedSubview(b)
    }

    func reset() {
        working = false
        pendingPairingURL = nil
        clear()
        if let folder = work {
            do { try fm.removeItem(at: folder); work = nil }
            catch { label.text = (label.text ?? "") + "\n临时目录清理失败，请重新启动应用。" }
        }
        refreshDeviceStatus()
        add("预检自有测试应用") { [weak self] in
            guard let self else { return }
            guard let sample = self.sample else {
                self.label.text = "未找到内置自有测试应用 Probe.fixture。"
                return
            }
            self.prepare(sample, fromPicker: false, builtinFixture: true, preAcquiredScope: false)
        }
        add("导入 IPA") { [weak self] in self?.presentPicker(for: .ipaImport) }
        add("确认本机 UDID（D13）") { [weak self] in self?.verifyLocalUDID() }
        add("导入配对文件（D13）") { [weak self] in self?.presentPicker(for: .pairingImport) }
        if !PairingVault.exists() {
            add("本机自配对（无记录时）") { [weak self] in self?.confirmSelfPairing() }
        } else {
            add("删除本机配对副本") { [weak self] in self?.confirmDeletePairing() }
        }
        add("返回账户") { [weak self] in self?.dismiss(animated: true) }
    }

    // MARK: - Picker Types & Presentation (SideStore + D10 Verified Copy Mode)

    static func ipaPickerContentTypes() -> [UTType] {
        var types: [UTType] = [UTType(importedAs: "com.apple.itunes.ipa")]
        for type in UTType.types(tag: "ipa", tagClass: .filenameExtension, conformingTo: nil) where !types.contains(type) {
            types.append(type)
        }
        return types
    }

    static func pairingPickerContentTypes() -> [UTType] {
        var types: [UTType] = [.propertyList, .xml, UTType(importedAs: "org.example.arca.mobiledevicepairing")]
        for ext in ImportFile.extensions {
            for type in UTType.types(tag: ext, tagClass: .filenameExtension, conformingTo: .data) where !types.contains(type) {
                types.append(type)
            }
        }
        return types
    }

    private func presentPicker(for purpose: PickerPurpose) {
        view.endEditing(true)
        guard !working, pendingPairingURL == nil, presentedViewController == nil, !pickerSession.isActive else {
            label.text = "当前已有操作正在进行，请先完成或取消。"
            return
        }
        guard let token = pickerSession.begin(purpose) else {
            label.text = "文件选择器已处于打开状态。"
            return
        }
        let types = purpose == .ipaImport ? Self.ipaPickerContentTypes() : Self.pairingPickerContentTypes()
        let picker = UIDocumentPickerViewController(forOpeningContentTypes: types, asCopy: true)
        picker.allowsMultipleSelection = false
        picker.shouldShowFileExtensions = true
        picker.delegate = self
        activePicker = picker
        activePickerToken = token
        if purpose == .ipaImport {
            label.text = "正在打开 IPA 文件选择器…\n若系统未返回，可在“文件”中长按 .ipa 选择“共享 / 打开方式” → Arca P05。"
        } else {
            label.text = "正在打开配对文件选择器…\n若系统未返回，可在“文件”中长按配对文件选择“打开方式” → Arca P05。"
        }
        present(picker, animated: true) {
            picker.presentationController?.delegate = self
        }
    }

    func presentationControllerDidDismiss(_ presentationController: UIPresentationController) {
        guard let picker = presentationController.presentedViewController as? UIDocumentPickerViewController,
              picker === activePicker, let token = activePickerToken else { return }
        label.text = "文件选择器已关闭，等待系统回调…"
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self, weak picker] in
            guard let self, let picker, self.activePicker === picker, self.activePickerToken == token else { return }
            let event = self.pickerSession.dismissedWithoutCallback(token: token)
            self.activePicker = nil
            self.activePickerToken = nil
            if case .dismissedWithoutCallback(let purpose) = event {
                let kindName = purpose == .ipaImport ? "IPA" : (purpose == .pairingImport ? "配对文件" : "导出")
                self.label.text = "\(kindName)选择器已关闭且未收到系统回调。请重试，或在“文件”应用中使用“打开方式” → Arca P05。"
                if !self.working { self.reset() }
            }
        }
    }

    func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) {
        guard controller === activePicker, let token = activePickerToken else {
            label.text = "已忽略过期选择器的取消回调。"
            return
        }
        let event = pickerSession.cancel(token: token)
        activePicker = nil
        activePickerToken = nil
        if case .cancelled(let purpose) = event {
            switch purpose {
            case .ipaImport: label.text = "已取消导入 IPA。"
            case .pairingImport: label.text = "已取消导入配对文件，未更改钥匙串。"
            case .ipaExport: label.text = "已取消导出，签名产物已清理。"
            }
        }
        reset()
    }

    func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
        guard controller === activePicker, let token = activePickerToken else {
            label.text = "已忽略过期选择器回调，未读取文件。"
            return
        }
        let event = pickerSession.finish(token: token, urls: urls)
        activePicker = nil
        activePickerToken = nil
        switch event {
        case .picked(.ipaExport, _):
            label.text = "已导出签名 IPA。未执行安装。"
            reset()
        case .picked(.ipaImport, let url):
            let scoped = url.startAccessingSecurityScopedResource()
            label.text = "已收到 IPA 文件回调：\(url.lastPathComponent)"
            prepare(url, fromPicker: true, builtinFixture: false, preAcquiredScope: scoped)
        case .picked(.pairingImport, let url):
            let scoped = url.startAccessingSecurityScopedResource()
            label.text = "已收到配对文件回调：\(url.lastPathComponent)"
            importPairing(url, fromPicker: true, preAcquiredScope: scoped)
        case .emptySelection:
            label.text = "系统文件选择器未返回有效文件，请重试或通过“文件 → 打开方式”导入。"
            reset()
        case .stale, .cancelled, .dismissedWithoutCallback:
            label.text = "文件选择器状态已失效，请重新选择。"
            reset()
        }
    }

    // MARK: - Scene / Files External URL Import

    func receiveExternalURL(_ url: URL, kind: IncomingDocumentKind, cold: Bool) {
        view.endEditing(true)
        if working || pendingPairingURL != nil {
            label.text = "当前已有任务进行中，请先完成或取消后再从“文件”打开新文件。"
            return
        }
        if presentedViewController != nil {
            pickerSession.reset()
            activePicker = nil
            activePickerToken = nil
            dismiss(animated: false)
        }
        let tag = cold ? "冷启动" : "已运行"
        switch kind {
        case .ipa:
            let scoped = url.startAccessingSecurityScopedResource()
            label.text = "收到外部 IPA（\(tag)）：\(url.lastPathComponent)\n正在安全复制到工作区并只读检查…"
            prepare(url, fromPicker: false, builtinFixture: false, preAcquiredScope: scoped)
        case .pairing:
            pendingPairingURL = url
            clear()
            label.text = "收到外部配对文件（\(tag)）：\(url.lastPathComponent)\n确认后才会读取并替换本机配对副本。"
            add("确认导入配对文件") { [weak self] in
                guard let self, let pending = self.pendingPairingURL else { return }
                self.pendingPairingURL = nil
                let scoped = pending.startAccessingSecurityScopedResource()
                self.importPairing(pending, fromPicker: false, preAcquiredScope: scoped)
            }
            add("取消导入") { [weak self] in
                self?.pendingPairingURL = nil
                self?.label.text = "已取消导入配对文件，未更改本机记录。"
                self?.reset()
            }
        }
    }

    // MARK: - Pairing Import & Self-Pairing (D10–D13 Verified Model)

    private func importPairing(_ url: URL, fromPicker: Bool, preAcquiredScope: Bool) {
        guard !working else {
            if preAcquiredScope { url.stopAccessingSecurityScopedResource() }
            label.text = "当前有任务进行中，无法导入配对文件。"
            return
        }
        guard ImportFile.accepts(url) else {
            if preAcquiredScope { url.stopAccessingSecurityScopedResource() }
            label.text = ImportFailure.unsupported.rawValue
            reset()
            return
        }
        working = true
        clear()
        label.text = "正在读取并校验配对文件：\(url.lastPathComponent)…"
        let cleanup = ImportFile.removable(url, picker: fromPicker, temporary: fm.temporaryDirectory)
        let readBlock: () -> Result<Data, Error> = {
            defer { if preAcquiredScope { url.stopAccessingSecurityScopedResource() } }
            return Result {
                if cleanup {
                    let res = Result { try ImportFile.readDocument(url) }
                    if ImportFile.removable(url, picker: true, temporary: fm.temporaryDirectory) {
                        do { try fm.removeItem(at: url) }
                        catch { if case .success = res { throw ImportFailure.cleanup } }
                    }
                    return try res.get()
                }
                let info = try url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .isUbiquitousItemKey, .ubiquitousItemDownloadingStatusKey])
                guard info.isSymbolicLink != true, info.isRegularFile == true else { throw ImportFailure.unavailable }
                try ImportFile.checkCloud(
                    ubiquitous: info.isUbiquitousItem == true,
                    downloaded: info.ubiquitousItemDownloadingStatus == .current || info.ubiquitousItemDownloadingStatus == .downloaded
                )
                var coordError: NSError?
                var coordinated: Result<Data, Error>?
                NSFileCoordinator().coordinate(readingItemAt: url, options: .withoutChanges, error: &coordError) { target in
                    coordinated = Result { try ImportFile.readDocument(target) }
                }
                if let coordError { throw ImportFailure.classify(coordError, fallback: .coordination) }
                guard let coordinated else { throw ImportFailure.coordination }
                return try coordinated.get()
            }
        }
        // Consume temporary picker copy before UIKit reclaims it; external URLs coordinate off main thread.
        let immediate = cleanup ? readBlock() : nil
        queue.async {
            var steps = [String]()
            func append(_ line: String) {
                steps.append(line)
                DispatchQueue.main.async { self.label.text = steps.joined(separator: "\n") }
            }
            do {
                let bytes = try (immediate ?? readBlock()).get()
                append("读取成功 · \(bytes.count) 字节")
                try ImportFile.process(bytes, report: append, save: PairingVault.saveImported)
                DispatchQueue.main.async {
                    self.verifiedUDID = nil
                    self.verifiedSource = nil
                    self.reset()
                }
            } catch {
                let reason = ImportFailure.classify(error, fallback: .read).rawValue
                append("配对文件导入失败：\(reason)")
                DispatchQueue.main.async { self.reset() }
            }
        }
    }

    private func confirmSelfPairing() {
        view.endEditing(true)
        guard !working, presentedViewController == nil else { return }
        if PairingVault.exists() {
            label.text = "已有配对记录，不会覆盖。如需重新配对，请先删除当前副本。"
            reset()
            return
        }
        let alert = UIAlertController(
            title: "仅与这台 iPhone 配对",
            message: "请确认当前 IP 与端口由回环代理（Surge / LocalDevVPN）指向本机。系统可能请求信任，新记录仅保存到本机钥匙串。",
            preferredStyle: .alert
        )
        alert.addAction(UIAlertAction(title: "取消", style: .cancel))
        alert.addAction(UIAlertAction(title: "开始配对", style: .default) { [weak self] _ in
            self?.runSelfPairing()
        })
        present(alert, animated: true)
    }

    private func runSelfPairing() {
        guard !working else { return }
        guard let ep = RPEndpoint(ipField.text ?? "", portField.text ?? "") else {
            label.text = RPEndpoint.message(for: 4, isPairing: true)
            return
        }
        working = true
        clear()
        label.text = "正在发起本机自配对…"
        let bridge = TrustedDeviceBridge(store: PairingVault.addSelfPaired) { [weak self] _, line in
            self?.label.text = "本机自配对 · " + line
        }
        activeRP = bridge
        add("取消自配对") { [weak self] in
            self?.activeRP?.stop()
            self?.label.text = "正在取消本机自配对…"
        }
        queue.async {
            let code = bridge.createSelfPairing(ip: ep.ip, port: ep.port)
            DispatchQueue.main.async {
                self.activeRP = nil
                self.verifiedUDID = nil
                self.verifiedSource = nil
                self.label.text = "本机自配对：\(RPEndpoint.message(for: code, isPairing: true))"
                self.reset()
            }
        }
    }

    private func confirmDeletePairing() {
        guard !working, presentedViewController == nil else { return }
        let alert = UIAlertController(title: "删除本机配对副本？", message: "原始配对文件不受影响。", preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "取消", style: .cancel))
        alert.addAction(UIAlertAction(title: "删除", style: .destructive) { [weak self] _ in
            guard let self else { return }
            if PairingVault.delete() {
                self.verifiedUDID = nil
                self.verifiedSource = nil
                self.label.text = "本机配对副本已删除。"
            } else {
                self.label.text = "配对副本删除失败，请解锁后重试。"
            }
            self.reset()
        })
        present(alert, animated: true)
    }

    // MARK: - Trusted Device UDID Resolution (D13)

    private func inspectHostProfile() -> HostProfileDevices {
        guard let file = Bundle.main.url(forResource: "embedded", withExtension: "mobileprovision"),
              let raw = try? Data(contentsOf: file),
              let dict = try? profile(raw) else {
            return .missing
        }
        return HostProfileDevices.inspect(profileDict: dict)
    }

    private func discoverLoopbackPortSync(currentPort: UInt16) -> UInt16? {
        let sem = DispatchSemaphore(value: 0)
        var discovered: UInt16?
        DispatchQueue.main.async {
            let lookup = LoopbackDiscovery()
            self.activeDiscovery = lookup
            lookup.find { [weak self, weak lookup] found in
                if let self, let lookup, self.activeDiscovery === lookup {
                    self.activeDiscovery = nil
                }
                if let found, UInt16(found) != currentPort {
                    discovered = UInt16(found)
                    self?.portField.text = String(found)
                    self?.manualPort = false
                }
                sem.signal()
            }
        }
        _ = sem.wait(timeout: .now() + 6)
        return discovered
    }

    /// Runs off the main thread. Queries D13 trusted Lockdown UniqueDeviceID with optional single Bonjour retry.
    private func queryTrustedDeviceSync(ipText: String, portText: String, manualPort: Bool) -> TrustedDeviceResult {
        let loaded = PairingVault.loadRecord()
        guard let record = loaded.data else {
            return .noPairingRecord
        }
        guard let ep = RPEndpoint(ipText, portText) else {
            return .unavailable(RPEndpoint.message(for: 4))
        }
        func attempt(port: UInt16) -> (code: Int32, udid: String?, stage: Int32) {
            let bridge = TrustedDeviceBridge { [weak self] _, line in
                self?.label.text = "D13 设备识别 · " + line
            }
            DispatchQueue.main.async { self.activeRP = bridge }
            let result = bridge.fetchUDID(record: record, ip: ep.ip, port: port)
            DispatchQueue.main.async {
                if self.activeRP === bridge { self.activeRP = nil }
            }
            return result
        }
        var res = attempt(port: ep.port)
        if res.code != 0 && RPEndpoint.shouldRetryDiscovery(result: res.code, stage: res.stage, manualPort: manualPort, retried: false) {
            DispatchQueue.main.async { self.label.text = "默认 RP 端口未连通，正在查找本机回环 RP 端口…" }
            if let discovered = discoverLoopbackPortSync(currentPort: ep.port) {
                res = attempt(port: discovered)
            }
        }
        if res.code == 0, let udid = res.udid {
            return .resolved(udid)
        }
        return .unavailable(RPEndpoint.message(for: res.code))
    }

    private func verifyLocalUDID() {
        view.endEditing(true)
        guard !working else { return }
        let ipText = ipField.text ?? ""
        let portText = portField.text ?? ""
        let isManual = manualPort
        working = true
        clear()
        label.text = "正在通过 D13 可信设备服务确认本机 UDID…"
        add("取消") { [weak self] in
            self?.activeRP?.stop()
            self?.activeDiscovery?.cancel()
            self?.label.text = "正在取消本机 UDID 查询…"
        }
        queue.async {
            do {
                let hostProfile = self.inspectHostProfile()
                let trusted = self.queryTrustedDeviceSync(ipText: ipText, portText: portText, manualPort: isManual)
                let resolved = try DeviceIdentityResolver.resolve(trusted: trusted, hostProfile: hostProfile)
                DispatchQueue.main.async {
                    self.verifiedUDID = resolved.udid
                    self.verifiedSource = resolved.source
                    self.label.text = "本机 UDID 已确认（来源：\(resolved.source.label)）。未写入 Apple 账户。"
                    self.reset()
                }
            } catch {
                DispatchQueue.main.async {
                    self.verifiedUDID = nil
                    self.verifiedSource = nil
                    self.label.text = (error as? Issue)?.text ?? "本机 UDID 确认失败。"
                    self.reset()
                }
            }
        }
    }

    // MARK: - IPA Preparation, Preflight & Signing

    static var base: URL { fm.temporaryDirectory.appendingPathComponent("ArcaP05") }
    static func cleanup() {
        if fm.fileExists(atPath: base.path) { do { try fm.removeItem(at: base) } catch { return } }
    }

    func fail(_ error: Error) {
        let message = (error as? Issue)?.text ?? "本地文件处理失败，请检查格式、权限和可用空间。"
        DispatchQueue.main.async {
            self.label.text = message
            self.reset()
        }
    }

    func prepare(_ input: URL, fromPicker: Bool, builtinFixture: Bool, preAcquiredScope: Bool) {
        guard !working else {
            if preAcquiredScope { input.stopAccessingSecurityScopedResource() }
            label.text = "当前已有任务正在执行，请稍后再试。"
            return
        }
        guard manager != nil else {
            if preAcquiredScope { input.stopAccessingSecurityScopedResource() }
            label.text = "未找到 P04 会话，请先返回账户页面完成登录。"
            reset()
            return
        }
        working = true
        clear()
        label.text = builtinFixture ? "正在检查内置测试应用和本机签名条件…" : "正在读取并检查 IPA：\(input.lastPathComponent)…"
        let folder = Self.base.appendingPathComponent(UUID().uuidString)
        work = folder
        let copy = folder.appendingPathComponent("input.ipa")
        let immediateTemp = !builtinFixture && IPAImportPolicy.removableTemporaryCopy(input, fromPicker: fromPicker, temporary: fm.temporaryDirectory)
        var stagedResult: Result<Void, Error>?
        if immediateTemp {
            // Stage the picker's temporary Inbox copy immediately before UIKit can reclaim it.
            defer { if preAcquiredScope { input.stopAccessingSecurityScopedResource() } }
            stagedResult = Result {
                try fm.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.protectionKey: FileProtectionType.complete])
                try IPAImportPolicy.copyIntoWorkspace(input, to: copy, fromPicker: true, temporary: fm.temporaryDirectory)
            }
        }
        queue.async {
            defer { if !immediateTemp && preAcquiredScope { input.stopAccessingSecurityScopedResource() } }
            do {
                if let stagedResult {
                    try stagedResult.get()
                } else {
                    try fm.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.protectionKey: FileProtectionType.complete])
                    if builtinFixture {
                        let size = try input.resourceValues(forKeys: [.fileSizeKey]).fileSize
                        try check((size ?? Int.max) <= IPAImportPolicy.maxSize, "输入文件过大或不可用")
                        try fm.copyItem(at: input, to: copy)
                    } else {
                        try IPAImportPolicy.copyIntoWorkspace(input, to: copy, fromPicker: fromPicker, temporary: fm.temporaryDirectory)
                    }
                }
                let pkg = try Package(input: copy, work: folder)
                DispatchQueue.main.async { self.choose(pkg, copy, 1, []) }
            } catch {
                self.fail(error)
            }
        }
    }

    func choose(_ pkg: Package, _ copy: URL, _ i: Int, _ removed: Set<String>) {
        clear()
        if i < pkg.parts.count {
            let ext = pkg.parts[i]
            label.text = "扩展 \(ext.id)\n移除将禁用该扩展提供的小组件、分享等对应功能，依赖它的应用也可能异常。"
            add("保留") { [weak self] in self?.choose(pkg, copy, i + 1, removed) }
            add("仅从输出中移除") { [weak self] in self?.choose(pkg, copy, i + 1, removed.union([ext.folder.lastPathComponent])) }
            add("取消") { [weak self] in self?.reset() }
            return
        }
        guard let manager else {
            fail(Issue("未找到 P04 会话，未写入账户。"))
            return
        }
        let cachedUDID = verifiedUDID
        let cachedSource = verifiedSource
        let ipText = ipField.text ?? ""
        let portText = portField.text ?? ""
        let isManual = manualPort
        label.text = "正在确认本机 UDID 并只读同步证书、App IDs、设备与描述文件…"
        queue.async {
            do {
                var plan = pkg
                if !removed.isEmpty {
                    try fm.removeItem(at: pkg.root)
                    plan = try Package(input: copy, work: pkg.work, remove: removed)
                }
                try plan.checkRights()
                let resolved: ResolvedDevice
                if let cachedUDID, let cachedSource {
                    resolved = ResolvedDevice(udid: cachedUDID, source: cachedSource)
                } else {
                    let hostProfile = self.inspectHostProfile()
                    let trusted = self.queryTrustedDeviceSync(ipText: ipText, portText: portText, manualPort: isManual)
                    resolved = try DeviceIdentityResolver.resolve(trusted: trusted, hostProfile: hostProfile)
                    DispatchQueue.main.async {
                        self.verifiedUDID = resolved.udid
                        self.verifiedSource = resolved.source
                        self.refreshDeviceStatus()
                    }
                }
                DispatchQueue.main.async { self.label.text = "本机 UDID 已确认（\(resolved.source.label)），正在只读同步开发者资源…" }
                let final = plan
                let snapshot = try manager.preflight(final.parts.map { $0.id }, device: resolved.udid)
                DispatchQueue.main.async { self.review(final, snapshot, source: resolved.source) }
            } catch {
                self.fail(error)
            }
        }
    }

    func review(_ pkg: Package, _ snapshot: Snapshot, source: DeviceResolutionSource) {
        label.text = "预检完成 · 尚未写入\n本机识别：\(source.label)\n" + snapshot.summary + "\n只授权以上操作，失败时已完成的注册可能保留。"
        add("确认上述账户操作并签名") { [weak self] in
            guard let self, let manager = self.manager, self.buttons.arrangedSubviews.count > 0 else { return }
            self.clear()
            self.label.text = "重新核对资源、获取材料并在本机签名…"
            self.queue.async {
                do {
                    let (identity, profiles) = try manager.confirmed(snapshot)
                    let output = try pkg.sign(snapshot, identity, profiles)
                    DispatchQueue.main.async {
                        self.label.text = "签名和输出校验通过。未安装、未验证运行。"
                        self.add("保存签名 IPA") { [weak self] in
                            guard let self, let token = self.pickerSession.begin(.ipaExport) else {
                                self?.label.text = "导出选择器已打开，请先完成当前导出。"
                                return
                            }
                            let picker = UIDocumentPickerViewController(forExporting: [output], asCopy: true)
                            self.activePicker = picker
                            self.activePickerToken = token
                            picker.delegate = self
                            self.present(picker, animated: true) {
                                picker.presentationController?.delegate = self
                            }
                        }
                        self.add("丢弃输出并返回") { [weak self] in self?.reset() }
                    }
                } catch {
                    self.fail(error)
                }
            }
        }
        add("取消，不写入") { [weak self] in
            self?.label.text = "已取消，未写入账户。"
            self?.reset()
        }
    }
}
