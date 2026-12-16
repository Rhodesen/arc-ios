import UniformTypeIdentifiers
import Network
import os.signpost

private let signingSignpostLog = OSLog(subsystem: "org.example.arca.signing", category: .pointsOfInterest)

struct SigningVault: Vault {
    func query(_ id: String) -> Dict {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: "arca.signing.v1",
         kSecAttrAccount as String: id,
         kSecAttrSynchronizable as String: false]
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
        let attrs: Dict = [
            kSecAttrAccessible as String: kSecAttrAccessibleWhenUnlockedThisDeviceOnly,
            kSecValueData as String: data
        ]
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

    func cancel() { finish(nil) }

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
    static let sharedCache = ResourceCache()
    static let sharedGuard = SubmissionGuard()
    static var authState = AuthCoordinatorState()
    static var probingAnisette = false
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

// MARK: - P04 Cold-Start Local-First Optimization (No Unconditional Network Auth on Launch)

extension Lab {
    func loadLocalSessionState() {
        let t0 = Date()
        do {
            guard let saved = try CredentialStore.load() else {
                ExternalHandoff.authState.applyLocalKeychainInspect(origin: nil, hasRecord: false, hasToken: false)
                restore.isHidden = true
                forget.isHidden = true
                status.text = ExternalHandoff.authState.formattedSummary(extraNote: "冷启动本地优先（0 次网络请求）")
                return
            }
            let origin = saved["origin"] as? String
            let token = saved["token"] as? String ?? ""
            let adsid = saved["adsid"] as? String ?? ""
            let rec = saved["record"] as? [String: Any]
            let hasId = (rec?["identifier"] as? [Any])?.count == 16
            let hasAdi = !((rec?["adi_pb"] as? [Any]) ?? []).isEmpty
            if let origin, !origin.isEmpty {
                address.text = origin
            }
            let hasRecord = hasId && hasAdi
            let hasToken = !token.isEmpty && !adsid.isEmpty
            ExternalHandoff.authState.applyLocalKeychainInspect(
                origin: origin,
                hasRecord: hasRecord,
                hasToken: hasToken
            )
            restore.isHidden = !(hasRecord && hasToken)
            forget.isHidden = false
            let ms = Int(Date().timeIntervalSince(t0) * 1000)
            status.text = ExternalHandoff.authState.formattedSummary(
                extraNote: "冷启动本地状态加载完成（\(ms) ms，未联网）。可直接进入「本地签名与资源预检」，或按需检测辅助服务 / 重新验证会话。"
            )
        } catch {
            ExternalHandoff.authState.applyLocalKeychainInspect(
                origin: nil,
                hasRecord: false,
                hasToken: false,
                corruptedReason: "钥匙串不可读或记录格式异常，请在解锁后重试"
            )
            restore.isHidden = true
            forget.isHidden = false
            status.text = ExternalHandoff.authState.formattedSummary()
        }
    }

    func handleSessionCleared() {
        ExternalHandoff.authState.applySessionCleared()
        status.text = ExternalHandoff.authState.formattedSummary(extraNote: "本机钥匙串会话已手动清除（未撤销任何证书）")
    }

    @objc func probeAnisetteService() {
        guard !busy, !ExternalHandoff.probingAnisette else {
            status.text = ExternalHandoff.authState.formattedSummary(extraNote: "当前已有认证或检测任务正在进行…")
            return
        }
        let host = (address.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !host.isEmpty else {
            status.text = "请先填写 Mac V3 辅助服务 HTTPS 地址。"
            return
        }
        ExternalHandoff.probingAnisette = true
        ExternalHandoff.authState.anisette = .checking(origin: host)
        status.text = ExternalHandoff.authState.formattedSummary(extraNote: "正在只读检测辅助服务（不发送任何 Apple 凭据）…")
        DispatchQueue.global(qos: .userInitiated).async {
            let rawPtr = host.withCString { arca_probe_anisette($0) }
            var parsedObj: Dict = [:]
            if let rawPtr {
                defer { arca_free(rawPtr) }
                let data = Data(bytes: rawPtr, count: strlen(rawPtr))
                parsedObj = (try? JSONSerialization.jsonObject(with: data) as? Dict) ?? [:]
            }
            let probe = AnisetteProbeResult.parse(origin: host, json: parsedObj)
            DispatchQueue.main.async {
                ExternalHandoff.probingAnisette = false
                ExternalHandoff.authState.applyAnisetteProbe(probe)
                self.status.text = ExternalHandoff.authState.formattedSummary(
                    extraNote: probe.reachable && probe.platformOk
                        ? "辅助服务只读检测通过（未触碰钥匙串或 Apple 账户）"
                        : "辅助服务异常不影响已保存的本地会话；未自动切换服务器。"
                )
            }
        }
    }

    func handleStructuredAuthFinish(_ data: Data?, restored: Bool, stopped: Bool) -> Bool {
        code.text = nil
        view.endEditing(true)
        let host = (address.text ?? defaultOrigin).trimmingCharacters(in: .whitespacesAndNewlines)
        // Refresh Keychain visibility truthfully (never wipe on error!)
        if let existing = try? CredentialStore.load() {
            let orig = existing["origin"] as? String ?? host
            let tok = existing["token"] as? String ?? ""
            let adsid = existing["adsid"] as? String ?? ""
            let rec = existing["record"] as? [String: Any]
            let hasRec = (rec?["identifier"] as? [Any])?.count == 16 && !((rec?["adi_pb"] as? [Any]) ?? []).isEmpty
            ExternalHandoff.authState.keychain = .present(origin: orig, hasRecord: hasRec, hasToken: !tok.isEmpty && !adsid.isEmpty)
            restore.isHidden = !(hasRec && !tok.isEmpty && !adsid.isEmpty)
            forget.isHidden = false
        } else {
            restore.isHidden = true
            forget.isHidden = true
        }

        if stopped {
            status.text = ExternalHandoff.authState.formattedSummary(extraNote: "本次在线操作已取消，未改动钥匙串。")
            return true
        }
        guard let data, let result = try? JSONSerialization.jsonObject(with: data) as? Dict else {
            ExternalHandoff.authState.applyAuthFailure(
                stageIndex: 0,
                stageName: "认证引擎",
                code: 0,
                restored: restored,
                origin: host,
                diag: nil
            )
            status.text = ExternalHandoff.authState.formattedSummary(extraNote: "认证引擎未返回有效结果。")
            return true
        }
        if result["cancelled"] != nil {
            status.text = ExternalHandoff.authState.formattedSummary(extraNote: "已取消，未改动钥匙串。")
            return true
        }
        if result["timeout"] != nil {
            ExternalHandoff.authState.applyAuthTimeout(origin: host, restored: restored)
            status.text = ExternalHandoff.authState.formattedSummary(extraNote: "请检查网络或代理设置后重试。")
            return true
        }
        let diag = AuthDiagnostic.parse(result["diag"] as? Dict)
        if let n = result["failed"] as? Int, stages.indices.contains(n) {
            let number = result["code"] as? Int ?? 0
            ExternalHandoff.authState.applyAuthFailure(
                stageIndex: n,
                stageName: stages[n],
                code: number,
                restored: restored,
                origin: host,
                diag: diag
            )
            let extra: String?
            if n == 1 {
                extra = "提示：可点击「检测 Mac 辅助服务（只读）」独立排查网络/代理/服务状态；已有钥匙串会话已保留。"
            } else if restored {
                extra = "提示：会话重验未完成，原钥匙串记录未删除。"
            } else if ExternalHandoff.authState.keychain.hasSavedSession {
                extra = "提示：本次登录未通过，原有本机钥匙串会话未改动。"
            } else {
                extra = nil
            }
            status.text = ExternalHandoff.authState.formattedSummary(extraNote: extra)
            return true
        }
        guard let saved = result["saved"] as? Dict,
              let teams = result["teams"] as? [Dict],
              let checks = result["checks"] as? [Int] else {
            status.text = ExternalHandoff.authState.formattedSummary(extraNote: "未取得完整团队响应。")
            return true
        }
        let teamSummary: String
        if teams.isEmpty {
            teamSummary = "Apple 未返回可用团队"
        } else {
            teamSummary = teams.map { team in
                let kind = ["free": "免费", "paid": "付费"][team["type"] as? String ?? ""] ?? "类型未知"
                return (team["name"] as? String ?? "未返回名称") + "·" + kind
            }.joined(separator: "，")
        }
        var savedOK = false
        do {
            try CredentialStore.save(saved)
            savedOK = true
            restore.isHidden = false
            forget.isHidden = false
        } catch {
            savedOK = false
        }
        email.text = nil
        ExternalHandoff.authState.applyAuthSuccess(
            origin: host,
            teamsSummary: teamSummary,
            checks: checks,
            diag: diag,
            savedToKeychain: savedOK
        )
        let note = savedOK
            ? (restored ? "已通过免密码重验并同步钥匙串" : "登录成功并已安全保存至本机钥匙串")
            : "钥匙串保存失败，下次启动可能需要重新登录。"
        status.text = ExternalHandoff.authState.formattedSummary(extraNote: note)
        return true
    }

    @objc func signingLab() {
        if busy {
            status.text = "正在执行认证任务，请稍候完成后再进入本地签名…"
            return
        }
        openSigningPanel(incoming: nil)
    }

    func openSigningPanel(incoming: (url: URL, kind: IncomingDocumentKind, cold: Bool)?) {
        do {
            let saved = try CredentialStore.load()
            if saved == nil && incoming?.kind != .pairing {
                throw Issue("未找到本地已保存的 Apple 会话，请先完成登录（或检查覆盖安装时的签名身份与 Bundle ID）。")
            }
            let panel = SigningPanel()
            if let saved {
                panel.portal = Portal(saved: saved) { updated in
                    _ = try? CredentialStore.save(updated)
                }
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
            status.text = "已收到外部文件（\(url.lastPathComponent)），等待当前认证完成后打开…"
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

// MARK: - Lightweight Single-Page Confirmation Panel

final class SigningPanel: UIViewController, UIDocumentPickerDelegate, UIAdaptivePresentationControllerDelegate {
    var portal: Portal?
    private let vault = SigningVault()
    private let scroll = UIScrollView()
    private let contentStack = UIStackView()
    let label = UILabel()
    let deviceStatus = UILabel()
    private let planStack = UIStackView()
    private let advancedContainer = UIStackView()
    let buttons = UIStackView()
    let ipField = UITextField()
    let portField = UITextField()
    private let forceRefreshSwitch = UISwitch()
    private var advancedExpanded = false

    private var activePackage: Package?
    private var activePlan: SigningPlan?
    private var activeBundle: SignedAppBundle?
    private var allowDegradations = false
    private var activeResolvedDevice: ResolvedDevice?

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
    let queue = DispatchQueue(label: "arca.sign.local", qos: .userInitiated)
    let sample = Bundle.main.url(forResource: "Probe", withExtension: "fixture")

    private static let savedIPKey = "arca.p05.device.ip"

    static func clearResourceCaches() {
        let v = SigningVault()
        ExternalHandoff.sharedCache.invalidate(vault: v)
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemBackground

        let rootStack = UIStackView()
        rootStack.axis = .vertical
        rootStack.spacing = 10
        rootStack.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(rootStack)

        scroll.keyboardDismissMode = .onDrag
        contentStack.axis = .vertical
        contentStack.spacing = 10
        contentStack.translatesAutoresizingMaskIntoConstraints = false
        scroll.addSubview(contentStack)

        label.numberOfLines = 0
        label.font = .preferredFont(forTextStyle: .body)
        contentStack.addArrangedSubview(label)

        planStack.axis = .vertical
        planStack.spacing = 8
        contentStack.addArrangedSubview(planStack)

        deviceStatus.numberOfLines = 0
        deviceStatus.font = .preferredFont(forTextStyle: .footnote)
        deviceStatus.textColor = .secondaryLabel

        setupAdvancedContainer()

        buttons.axis = .vertical
        buttons.spacing = 6

        rootStack.addArrangedSubview(scroll)
        rootStack.addArrangedSubview(deviceStatus)
        rootStack.addArrangedSubview(advancedContainer)
        rootStack.addArrangedSubview(buttons)

        NSLayoutConstraint.activate([
            rootStack.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 20),
            rootStack.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -20),
            rootStack.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 12),
            rootStack.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor, constant: -12),
            contentStack.widthAnchor.constraint(equalTo: scroll.frameLayoutGuide.widthAnchor),
            contentStack.topAnchor.constraint(equalTo: scroll.contentLayoutGuide.topAnchor),
            contentStack.leadingAnchor.constraint(equalTo: scroll.contentLayoutGuide.leadingAnchor),
            contentStack.bottomAnchor.constraint(equalTo: scroll.contentLayoutGuide.bottomAnchor)
        ])

        label.text = "Arca P05 · 轻量本地签名\n导入 IPA 后将单页展示扩展、权限兼容与账户资源影响，确认后直接执行最小必要操作并输出已验证签名包。"

        let center = NotificationCenter.default
        center.addObserver(self, selector: #selector(didBackground), name: UIApplication.didEnterBackgroundNotification, object: nil)
        center.addObserver(self, selector: #selector(didResume), name: UIApplication.didBecomeActiveNotification, object: nil)

        restoreCachedUDIDIfValid()
        refreshDeviceStatus()
        reset()
    }

    private func setupAdvancedContainer() {
        advancedContainer.axis = .vertical
        advancedContainer.spacing = 6
        advancedContainer.isHidden = true

        let endpointRow = UIStackView()
        endpointRow.axis = .horizontal
        endpointRow.spacing = 8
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

        let refreshRow = UIStackView()
        refreshRow.axis = .horizontal
        refreshRow.spacing = 8
        let refreshLbl = UILabel()
        refreshLbl.text = "强制在线同步 Apple 资源（跳过本地有效缓存）"
        refreshLbl.font = .preferredFont(forTextStyle: .footnote)
        refreshLbl.numberOfLines = 0
        forceRefreshSwitch.isOn = false
        refreshRow.addArrangedSubview(refreshLbl)
        refreshRow.addArrangedSubview(forceRefreshSwitch)

        advancedContainer.addArrangedSubview(endpointRow)
        advancedContainer.addArrangedSubview(refreshRow)
    }

    deinit {
        activeRP?.stop()
        activeDiscovery?.stop()
        Portal.cancelActive()
        NotificationCenter.default.removeObserver(self)
    }

    @objc private func didBackground() {
        // Stop in-flight probes cleanly, but DO NOT wipe persisted valid UDID!
        activeRP?.stop()
        activeRP = nil
        activeDiscovery?.cancel()
        activeDiscovery = nil
        if verifiedSource == .trustedService {
            verifiedSource = .cachedTrustedService
        }
        refreshDeviceStatus()
    }

    @objc private func didResume() {
        restoreCachedUDIDIfValid()
        refreshDeviceStatus()
    }

    @objc private func endpointEdited(_ field: UITextField) {
        if field === portField { manualPort = true }
        if field === ipField, let text = field.text?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty {
            UserDefaults.standard.set(text, forKey: Self.savedIPKey)
        }
        refreshDeviceStatus()
    }

    private func restoreCachedUDIDIfValid() {
        let hostProfile = inspectHostProfile()
        let pairing = PairingVault.loadRecord().data
        if let cached = DeviceIdentityCache.loadValid(pairingRecord: pairing, hostProfile: hostProfile, from: vault) {
            if verifiedUDID == nil {
                verifiedUDID = cached.udid
                verifiedSource = .cachedTrustedService
            }
        } else if verifiedSource == .cachedTrustedService {
            verifiedUDID = nil
            verifiedSource = nil
        }
    }

    func showFeedback(_ message: String) {
        DispatchQueue.main.async { self.label.text = message }
    }

    private func refreshDeviceStatus() {
        let pairing = PairingVault.loadRecord().summary
        let udidLine: String
        if verifiedUDID != nil, let source = verifiedSource {
            udidLine = "本机 UDID：已确认（\(source.label)）"
        } else {
            udidLine = "本机 UDID：尚未确认（首次预检将通过 D13 查询并持久化）"
        }
        deviceStatus.text = "设备与回环 · \(pairing)\n\(udidLine)"
    }

    func clearButtons() { buttons.arrangedSubviews.forEach { $0.removeFromSuperview() } }
    func clearPlanUI() { planStack.arrangedSubviews.forEach { $0.removeFromSuperview() } }

    @discardableResult
    func addButton(_ name: String, enabled: Bool = true, _ action: @escaping () -> Void) -> UIButton {
        let b = UIButton(type: .system)
        b.setTitle(name, for: .normal)
        b.isEnabled = enabled
        b.addAction(UIAction { _ in action() }, for: .touchUpInside)
        buttons.addArrangedSubview(b)
        return b
    }

    func reset() {
        working = false
        pendingPairingURL = nil
        activePackage = nil
        activePlan = nil
        allowDegradations = false
        activeResolvedDevice = nil
        if let bundle = activeBundle {
            bundle.cleanup()
            activeBundle = nil
        }
        clearButtons()
        clearPlanUI()
        if let folder = work {
            if fm.fileExists(atPath: folder.path) {
                do { try fm.removeItem(at: folder) }
                catch { label.text = (label.text ?? "") + "\n临时目录清理失败，请重新启动应用。" }
            }
            work = nil
        }
        restoreCachedUDIDIfValid()
        refreshDeviceStatus()

        addButton("导入 IPA") { [weak self] in self?.presentPicker(for: .ipaImport) }
        addButton("预检自有测试应用") { [weak self] in
            guard let self else { return }
            guard let sample = self.sample else {
                self.label.text = "未找到内置自有测试应用 Probe.fixture。"
                return
            }
            self.prepare(sample, fromPicker: false, builtinFixture: true, preAcquiredScope: false)
        }
        addButton(advancedExpanded ? "收起高级与设备选项 ▾" : "高级与设备选项（D13 / 配对 / 缓存）▸") { [weak self] in
            guard let self else { return }
            self.advancedExpanded.toggle()
            self.advancedContainer.isHidden = !self.advancedExpanded
            self.reset()
        }
        if advancedExpanded {
            addButton("重新校验本机 UDID（D13）") { [weak self] in self?.verifyLocalUDID() }
            addButton("导入配对文件（D13）") { [weak self] in self?.presentPicker(for: .pairingImport) }
            if !PairingVault.exists() {
                addButton("本机自配对（无记录时）") { [weak self] in self?.confirmSelfPairing() }
            } else {
                addButton("删除本机配对副本") { [weak self] in self?.confirmDeletePairing() }
            }
            addButton("清理本地团队缓存") { [weak self] in
                guard let self else { return }
                Self.clearResourceCaches()
                Portal.invalidateSession()
                self.label.text = "已清理本地会话与团队缓存（保留钥匙串私钥、证书及已确认 UDID）。"
            }
        }
        addButton("返回账户") { [weak self] in self?.dismiss(animated: true) }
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
        label.text = purpose == .ipaImport
            ? "正在打开 IPA 文件选择器…\n若系统未返回，可在“文件”中长按 .ipa 选择“共享 / 打开方式” → Arca P05。"
            : "正在打开配对文件选择器…\n若系统未返回，可在“文件”中长按配对文件选择“打开方式” → Arca P05。"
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
                if !self.working && self.activeBundle == nil { self.reset() }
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
            case .ipaImport:
                label.text = "已取消导入 IPA。"
                reset()
            case .pairingImport:
                label.text = "已取消导入配对文件，未更改钥匙串。"
                reset()
            case .ipaExport:
                if let bundle = activeBundle {
                    renderSignedBundleResult(bundle)
                    label.text = "已取消导出。已签名的 .app 产物仍保留，可再次点击导出或清理。"
                } else {
                    label.text = "已取消导出。"
                    reset()
                }
            }
        }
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
            label.text = "已导出签名 IPA（未执行安装，运行时验证属于 P06）。"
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
            label.text = "收到外部 IPA（\(tag)）：\(url.lastPathComponent)\n正在安全复制到工作区并只读分析…"
            prepare(url, fromPicker: false, builtinFixture: false, preAcquiredScope: scoped)
        case .pairing:
            pendingPairingURL = url
            clearButtons()
            clearPlanUI()
            label.text = "收到外部配对文件（\(tag)）：\(url.lastPathComponent)\n确认后才会读取并替换本机配对副本。"
            addButton("确认导入配对文件") { [weak self] in
                guard let self, let pending = self.pendingPairingURL else { return }
                self.pendingPairingURL = nil
                let scoped = pending.startAccessingSecurityScopedResource()
                self.importPairing(pending, fromPicker: false, preAcquiredScope: scoped)
            }
            addButton("取消导入") { [weak self] in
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
        clearButtons()
        clearPlanUI()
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
                DeviceIdentityCache.invalidate(in: self.vault)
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
        clearButtons()
        clearPlanUI()
        label.text = "正在发起本机自配对…"
        let bridge = TrustedDeviceBridge(store: PairingVault.addSelfPaired) { [weak self] _, line in
            self?.label.text = "本机自配对 · " + line
        }
        activeRP = bridge
        addButton("取消自配对") { [weak self] in
            self?.activeRP?.stop()
            self?.label.text = "正在取消本机自配对…"
        }
        queue.async {
            let code = bridge.createSelfPairing(ip: ep.ip, port: ep.port)
            if code == 0 { DeviceIdentityCache.invalidate(in: self.vault) }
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
        let alert = UIAlertController(title: "删除本机配对副本？", message: "原始配对文件不受影响；已缓存的 UDID 也会一并清除。", preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "取消", style: .cancel))
        alert.addAction(UIAlertAction(title: "删除", style: .destructive) { [weak self] _ in
            guard let self else { return }
            if PairingVault.delete() {
                DeviceIdentityCache.invalidate(in: self.vault)
                self.verifiedUDID = nil
                self.verifiedSource = nil
                self.label.text = "本机配对副本及 UDID 缓存已删除。"
            } else {
                self.label.text = "配对副本删除失败，请解锁后重试。"
            }
            self.reset()
        })
        present(alert, animated: true)
    }

    // MARK: - Trusted Device UDID Resolution (D13 + Persistent Fingerprint Cache)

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

    private func queryTrustedDeviceSync(ipText: String, portText: String, manualPort: Bool) -> (result: TrustedDeviceResult, record: Data?) {
        let loaded = PairingVault.loadRecord()
        guard let record = loaded.data else {
            return (.noPairingRecord, nil)
        }
        guard let ep = RPEndpoint(ipText, portText) else {
            return (.unavailable(RPEndpoint.message(for: 4)), record)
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
            return (.resolved(udid), record)
        }
        return (.unavailable(RPEndpoint.message(for: res.code)), record)
    }

    private func resolveDeviceSync(ipText: String, portText: String, manualPort: Bool, forceD13: Bool) throws -> ResolvedDevice {
        let hostProfile = inspectHostProfile()
        let pairing = PairingVault.loadRecord().data

        if !forceD13 {
            if let udid = verifiedUDID, let src = verifiedSource, DeviceUDID.isValid(udid) {
                return ResolvedDevice(udid: udid, source: src)
            }
            if let cached = DeviceIdentityCache.loadValid(pairingRecord: pairing, hostProfile: hostProfile, from: vault) {
                return ResolvedDevice(udid: cached.udid, source: .cachedTrustedService)
            }
        }

        let (trusted, record) = queryTrustedDeviceSync(ipText: ipText, portText: portText, manualPort: manualPort)
        let resolved = try DeviceIdentityResolver.resolve(trusted: trusted, hostProfile: hostProfile)
        if resolved.source == .trustedService, let record {
            try? DeviceIdentityCache.save(udid: resolved.udid, pairingRecord: record, in: vault)
        }
        return resolved
    }

    private func verifyLocalUDID() {
        view.endEditing(true)
        guard !working else { return }
        let ipText = ipField.text ?? ""
        let portText = portField.text ?? ""
        let isManual = manualPort
        working = true
        clearButtons()
        clearPlanUI()
        label.text = "正在通过 D13 可信设备服务重新校验本机 UDID…"
        addButton("取消") { [weak self] in
            self?.activeRP?.stop()
            self?.activeDiscovery?.cancel()
            self?.label.text = "正在取消本机 UDID 查询…"
        }
        queue.async {
            do {
                let resolved = try self.resolveDeviceSync(ipText: ipText, portText: portText, manualPort: isManual, forceD13: true)
                DispatchQueue.main.async {
                    self.verifiedUDID = resolved.udid
                    self.verifiedSource = resolved.source
                    self.label.text = "本机 UDID 已确认并绑定当前配对指纹（\(resolved.source.label)）。未写入 Apple 账户。"
                    self.reset()
                }
            } catch {
                DispatchQueue.main.async {
                    self.verifiedUDID = nil
                    self.verifiedSource = nil
                    DeviceIdentityCache.invalidate(in: self.vault)
                    self.label.text = self.formatError(error)
                    self.reset()
                }
            }
        }
    }

    // MARK: - Single-Unpack, Single-Page SigningPlan & Execution

    static var base: URL { fm.temporaryDirectory.appendingPathComponent("ArcaP05") }
    static func cleanup() {
        if fm.fileExists(atPath: base.path) { _ = try? fm.removeItem(at: base) }
    }

    private func formatError(_ error: Error) -> String {
        if let pErr = error as? PortalError { return pErr.userMessage }
        if let issue = error as? Issue { return issue.text }
        return "本地处理或网络操作失败，请检查格式、网络、权限与可用空间。"
    }

    func fail(_ error: Error) {
        let message = formatError(error)
        DispatchQueue.main.async {
            self.working = false
            self.label.text = message
            self.reset()
        }
    }

    private func makeProvider(forceOnline: Bool) throws -> CachedMaterialProvider {
        guard let portal else {
            throw Issue("未找到本地 Apple 会话，请先返回账户页面登录。")
        }
        let apple = AppleAccountProvider(
            api: portal,
            vault: vault,
            accountFingerprint: portal.accountFingerprint,
            cache: ExternalHandoff.sharedCache,
            guardLock: ExternalHandoff.sharedGuard,
            forceOnlineRefresh: forceOnline
        )
        return CachedMaterialProvider(upstream: apple)
    }

    func prepare(_ input: URL, fromPicker: Bool, builtinFixture: Bool, preAcquiredScope: Bool) {
        guard !working else {
            if preAcquiredScope { input.stopAccessingSecurityScopedResource() }
            label.text = "当前已有任务正在执行，请稍后再试。"
            return
        }
        guard portal != nil else {
            if preAcquiredScope { input.stopAccessingSecurityScopedResource() }
            label.text = "未找到本地 Apple 会话，请先返回账户页面完成登录。"
            reset()
            return
        }
        working = true
        allowDegradations = false
        clearButtons()
        clearPlanUI()
        label.text = builtinFixture ? "正在解包内置测试应用并生成签名计划…" : "正在安全导入并单次解包 \(input.lastPathComponent)…"
        addButton("取消") { [weak self] in
            self?.activeRP?.stop()
            self?.activeDiscovery?.cancel()
            Portal.cancelActive()
            self?.label.text = "正在取消…"
        }

        let folder = Self.base.appendingPathComponent(UUID().uuidString)
        work = folder
        let copy = folder.appendingPathComponent("input.ipa")
        let ipText = ipField.text ?? ""
        let portText = portField.text ?? ""
        let isManual = manualPort
        let forceOnline = forceRefreshSwitch.isOn

        let immediateTemp = !builtinFixture && IPAImportPolicy.removableTemporaryCopy(input, fromPicker: fromPicker, temporary: fm.temporaryDirectory)
        var stagedResult: Result<Void, Error>?
        if immediateTemp {
            defer { if preAcquiredScope { input.stopAccessingSecurityScopedResource() } }
            stagedResult = Result {
                try fm.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.protectionKey: FileProtectionType.complete])
                try IPAImportPolicy.copyIntoWorkspace(input, to: copy, fromPicker: true, temporary: fm.temporaryDirectory)
            }
        }

        queue.async {
            defer { if !immediateTemp && preAcquiredScope { input.stopAccessingSecurityScopedResource() } }
            do {
                os_signpost(.begin, log: signingSignpostLog, name: "UnpackAndPlan")
                defer { os_signpost(.end, log: signingSignpostLog, name: "UnpackAndPlan") }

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
                let resolved = try self.resolveDeviceSync(ipText: ipText, portText: portText, manualPort: isManual, forceD13: false)
                DispatchQueue.main.async {
                    self.verifiedUDID = resolved.udid
                    self.verifiedSource = resolved.source
                    self.refreshDeviceStatus()
                    self.label.text = "单次解包完成（\(pkg.unpackMs) ms），正在生成签名计划…"
                }
                let tPre = Date()
                let provider = try self.makeProvider(forceOnline: forceOnline)
                let plan = try provider.preparePlan(package: pkg, device: resolved, allowDegradations: false)
                let preMs = Int(Date().timeIntervalSince(tPre) * 1000)

                DispatchQueue.main.async {
                    self.working = false
                    self.activePackage = pkg
                    self.activeResolvedDevice = resolved
                    self.activePlan = plan
                    self.renderSinglePagePlan(plan, preflightMs: preMs)
                }
            } catch {
                self.fail(error)
            }
        }
    }

    private func rebuildPlanInPlace() {
        guard let pkg = activePackage, let resolved = activeResolvedDevice, !working else { return }
        working = true
        let allowDeg = allowDegradations
        let forceOnline = forceRefreshSwitch.isOn
        clearButtons()
        label.text = "正在按当前扩展与权限选项更新签名计划（不重复解包 IPA）…"
        queue.async {
            do {
                let tPre = Date()
                let provider = try self.makeProvider(forceOnline: forceOnline)
                let plan = try provider.preparePlan(package: pkg, device: resolved, allowDegradations: allowDeg)
                let preMs = Int(Date().timeIntervalSince(tPre) * 1000)
                DispatchQueue.main.async {
                    self.working = false
                    self.activePlan = plan
                    self.renderSinglePagePlan(plan, preflightMs: preMs)
                }
            } catch {
                self.fail(error)
            }
        }
    }

    private func renderSinglePagePlan(_ plan: SigningPlan, preflightMs: Int) {
        clearButtons()
        clearPlanUI()

        let cacheTag = plan.providerKind == .cachedMaterial ? "（本地有效缓存命中，0 次网络请求）" : "（已完成只读预检 · \(preflightMs) ms）"
        label.text = "单页签名计划 · 尚未写入\(cacheTag)\n\n" + plan.summary

        // Inline extension switches (reversible, zero re-unpack!)
        if let pkg = activePackage, !pkg.allExtensions.isEmpty {
            let header = UILabel()
            header.text = "应用扩展选择（关闭后将在签名时原地移除，不重新解包）："
            header.font = .preferredFont(forTextStyle: .subheadline)
            header.numberOfLines = 0
            planStack.addArrangedSubview(header)

            for ext in pkg.allExtensions {
                let card = UIStackView()
                card.axis = .vertical
                card.spacing = 2
                let topRow = UIStackView()
                topRow.axis = .horizontal
                topRow.spacing = 8

                let titleLbl = UILabel()
                titleLbl.text = "\(ext.displayName) · \(ext.typeLabel)\n\(ext.bundleID)"
                titleLbl.font = .preferredFont(forTextStyle: .footnote)
                titleLbl.numberOfLines = 0

                let toggle = UISwitch()
                toggle.isOn = !pkg.excludedExtensionNames.contains(ext.folderName)
                toggle.addAction(UIAction { [weak self, weak toggle] _ in
                    guard let self, let toggle, let p = self.activePackage else { return }
                    var set = p.excludedExtensionNames
                    if toggle.isOn { set.remove(ext.folderName) } else { set.insert(ext.folderName) }
                    p.setExcludedExtensions(set)
                    self.rebuildPlanInPlace()
                }, for: .valueChanged)

                topRow.addArrangedSubview(titleLbl)
                topRow.addArrangedSubview(toggle)

                let impactLbl = UILabel()
                impactLbl.text = ext.impactSummary
                impactLbl.font = .preferredFont(forTextStyle: .caption1)
                impactLbl.textColor = ext.isCoreLikely ? .systemOrange : .secondaryLabel
                impactLbl.numberOfLines = 0

                card.addArrangedSubview(topRow)
                card.addArrangedSubview(impactLbl)
                planStack.addArrangedSubview(card)
            }
        }

        // Explicit user consent toggle for optional degradations
        if plan.entitlementReport.requiresDegradationConsent {
            let degRow = UIStackView()
            degRow.axis = .horizontal
            degRow.spacing = 8
            let degLbl = UILabel()
            degLbl.text = "我已知晓上述 \(plan.entitlementReport.degradations.count) 项可选权限降级风险，确认移除未授权的可选能力以继续签名"
            degLbl.font = .preferredFont(forTextStyle: .footnote)
            degLbl.textColor = .systemOrange
            degLbl.numberOfLines = 0

            let degSwitch = UISwitch()
            degSwitch.isOn = allowDegradations
            degSwitch.addAction(UIAction { [weak self, weak degSwitch] _ in
                guard let self, let degSwitch else { return }
                self.allowDegradations = degSwitch.isOn
                self.rebuildPlanInPlace()
            }, for: .valueChanged)

            degRow.addArrangedSubview(degLbl)
            degRow.addArrangedSubview(degSwitch)
            planStack.addArrangedSubview(degRow)
        }

        let confirmTitle: String
        if plan.entitlementReport.hasBlockers {
            confirmTitle = "存在安全拦截权限（无法继续）"
        } else if plan.quotaState.blocksRegistration {
            confirmTitle = "App ID 额度不足（无法继续）"
        } else if plan.entitlementReport.requiresDegradationConsent && !allowDegradations {
            confirmTitle = "请先确认上方可选权限降级"
        } else if plan.providerKind == .cachedMaterial {
            confirmTitle = "使用本地缓存直接签名（0 网络请求）"
        } else {
            confirmTitle = "确认上述操作并开始签名"
        }

        addButton(confirmTitle, enabled: plan.canProceed) { [weak self] in
            self?.executeConfirmedPlan(plan, preflightMs: preflightMs)
        }
        addButton("取消，不写入") { [weak self] in
            self?.label.text = "已取消，未写入账户。"
            self?.reset()
        }
    }

    private func executeConfirmedPlan(_ plan: SigningPlan, preflightMs: Int) {
        guard !working, let pkg = activePackage, let portal else { return }
        working = true
        clearButtons()
        clearPlanUI()
        label.text = "正在按已确认计划获取最小必要材料并执行本地签名与完整性校验…"
        addButton("取消") { [weak self] in
            Portal.cancelActive()
            self?.label.text = "正在取消当前请求…"
        }

        let beforeMetrics = portal.metrics
        let forceOnline = forceRefreshSwitch.isOn

        queue.async {
            do {
                os_signpost(.begin, log: signingSignpostLog, name: "FulfillAndSign")
                defer { os_signpost(.end, log: signingSignpostLog, name: "FulfillAndSign") }

                let provider = try self.makeProvider(forceOnline: forceOnline)
                let materials = try provider.fulfill(plan: plan)
                let afterMetrics = portal.metrics
                var runMetrics = SigningRunMetrics()
                runMetrics.preflightMs = preflightMs
                runMetrics.portalDelta = PortalMetrics(
                    anisetteCalls: max(0, afterMetrics.anisetteCalls - beforeMetrics.anisetteCalls),
                    anisetteCacheHits: max(0, afterMetrics.anisetteCacheHits - beforeMetrics.anisetteCacheHits),
                    appleCalls: max(0, afterMetrics.appleCalls - beforeMetrics.appleCalls)
                )

                let bundle = try pkg.sign(plan: plan, materials: materials, baseMetrics: runMetrics)

                DispatchQueue.main.async {
                    self.working = false
                    self.activeBundle = bundle
                    self.activePlan = nil
                    self.activePackage = nil
                    self.renderSignedBundleResult(bundle)
                }
            } catch {
                self.fail(error)
            }
        }
    }

    private func renderSignedBundleResult(_ bundle: SignedAppBundle) {
        clearButtons()
        clearPlanUI()

        var lines = [
            "签名与完整性校验通过（已产出 SignedAppBundle，未执行安装，未验证运行）",
            "应用标识：\(bundle.mappedRootBundleID) · 团队 \(bundle.teamID)",
            "已校验 Mach-O：\(bundle.integrity.verifiedMachOCount) 个（原生零拷贝页哈希 + CMS 证书钉扎 + XML/DER 权限槽）",
            "耗时统计：解包 \(bundle.metrics.unpackMs) ms · 预检 \(bundle.metrics.preflightMs) ms · 签名 \(bundle.metrics.signMs) ms · 校验 \(bundle.metrics.verifyMs) ms",
            "网络统计：Anisette 请求 \(bundle.metrics.portalDelta.anisetteCalls)（缓存命中 \(bundle.metrics.portalDelta.anisetteCacheHits)）· Apple 请求 \(bundle.metrics.portalDelta.appleCalls)"
        ]
        if !bundle.capabilityStatuses.isEmpty {
            lines.append("特殊能力 5 阶段状态：")
            for cap in bundle.capabilityStatuses {
                lines.append("  • \(cap.key)：描述文件授权=\(cap.grantedInProfile ? "是" : "否")，签入 Mach-O=\(cap.signedIntoMachO ? "是" : "否")，运行时=\(cap.runtimeVerification)")
            }
        }
        label.text = lines.joined(separator: "\n")

        addButton("按需打包并导出签名 IPA") { [weak self] in
            self?.exportSignedBundle(bundle)
        }
        addButton("完成并清理工作区") { [weak self] in
            self?.label.text = "已清理本次签名工作区。"
            self?.reset()
        }
    }

    private func exportSignedBundle(_ bundle: SignedAppBundle) {
        guard !working else { return }
        working = true
        clearButtons()
        label.text = "正在流式封装并校验 IPA（SHA-256 + CRC32，无二次落盘解压）…"
        queue.async {
            do {
                os_signpost(.begin, log: signingSignpostLog, name: "ExportIPA")
                defer { os_signpost(.end, log: signingSignpostLog, name: "ExportIPA") }
                let t0 = Date()
                let ipaURL = try bundle.exportIPA(compressionLevel: 1)
                let packMs = Int(Date().timeIntervalSince(t0) * 1000)
                DispatchQueue.main.async {
                    self.working = false
                    self.label.text = "IPA 流式封装与校验完成（\(packMs) ms），请选择保存位置。"
                    guard let token = self.pickerSession.begin(.ipaExport) else {
                        self.label.text = "导出选择器已打开，请先完成当前导出。"
                        return
                    }
                    let picker = UIDocumentPickerViewController(forExporting: [ipaURL], asCopy: true)
                    self.activePicker = picker
                    self.activePickerToken = token
                    picker.delegate = self
                    self.present(picker, animated: true) {
                        picker.presentationController?.delegate = self
                    }
                }
            } catch {
                self.fail(error)
            }
        }
    }
}
