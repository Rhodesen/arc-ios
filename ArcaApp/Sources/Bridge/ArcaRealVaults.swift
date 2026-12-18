#if ARCA_REAL_ENGINE
import Foundation
import Network
import Security
import UIKit

// MARK: - Keychain Vaults (Preserving Exact P04 / D13 / P05 Schemas & Security Invariants)

struct ArcaSigningVault: Vault {
    private func query(_ id: String) -> Dict {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: "arca.signing.v1",
            kSecAttrAccount as String: id,
            kSecAttrSynchronizable as String: false,
        ]
    }

    func read(_ id: String) throws -> Data? {
        var q = query(id)
        q[kSecReturnData as String] = true
        var value: CFTypeRef?
        let status = SecItemCopyMatching(q as CFDictionary, &value)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data = value as? Data else {
            throw Issue("签名钥匙串读取失败")
        }
        return data
    }

    func store(_ data: Data, _ id: String) throws {
        let q = query(id)
        let attrs: Dict = [
            kSecAttrAccessible as String: kSecAttrAccessibleWhenUnlockedThisDeviceOnly,
            kSecValueData as String: data,
        ]
        var code = SecItemAdd(q.merging(attrs) { _, v in v } as CFDictionary, nil)
        // Strict invariant: NEVER silently overwrite an existing private key (.key)!
        if code == errSecDuplicateItem && !id.hasSuffix(".key") {
            code = SecItemUpdate(q as CFDictionary, attrs as CFDictionary)
        }
        try check(code == errSecSuccess, "签名材料未安全存储，已停止")
    }
}

enum ArcaCredentialStore {
    enum Failure: Error {
        case malformed
        case keychain(OSStatus)
    }

    private static var query: [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: "arca.auth.session.v1",
            kSecAttrAccount as String: "single",
            kSecAttrSynchronizable as String: false,
        ]
    }

    static func load() throws -> [String: Any]? {
        var q = query
        q[kSecReturnData as String] = true
        var item: CFTypeRef?
        let status = SecItemCopyMatching(q as CFDictionary, &item)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess else {
            throw Failure.keychain(status)
        }
        guard let data = item as? Data,
              let dict = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              Set(dict.keys) == ["origin", "token", "adsid", "record"] else {
            throw Failure.malformed
        }
        return dict
    }

    static func save(_ dict: [String: Any]) throws {
        guard Set(dict.keys) == ["origin", "token", "adsid", "record"] else {
            throw Failure.malformed
        }
        let encoded = try JSONSerialization.data(withJSONObject: dict)
        let changes: [String: Any] = [
            kSecValueData as String: encoded,
            kSecAttrAccessible as String: kSecAttrAccessibleWhenUnlockedThisDeviceOnly,
        ]
        let status = SecItemUpdate(query as CFDictionary, changes as CFDictionary)
        if status == errSecItemNotFound {
            let addStatus = SecItemAdd(query.merging(changes) { _, v in v } as CFDictionary, nil)
            guard addStatus == errSecSuccess else { throw Failure.keychain(addStatus) }
        } else if status != errSecSuccess {
            throw Failure.keychain(status)
        }
    }

    static func remove() throws {
        let status = SecItemDelete(query as CFDictionary)
        if status != errSecSuccess && status != errSecItemNotFound {
            throw Failure.keychain(status)
        }
    }
}

enum ArcaPairingVault {
    private static var query: [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: "Arca.TransportLab.local",
            kSecAttrAccount as String: "record",
            kSecAttrSynchronizable as String: false,
        ]
    }

    static func loadRecord() -> (data: Data?, summary: String, kind: RecordKind?) {
        var q = query
        q[kSecReturnData as String] = true
        var item: CFTypeRef?
        let status = SecItemCopyMatching(q as CFDictionary, &item)
        if status == errSecItemNotFound {
            return (nil, "未找到配对记录 · 请导入或执行本机自配对", nil)
        }
        if status == errSecSuccess, let bytes = item as? Data, let kind = RecordKind.inspect(bytes) {
            if kind == .classic {
                return (nil, "已有配对记录 · Lockdown（需 RPPairing 才可用于 D13）", kind)
            }
            return (bytes, "已有配对记录 · \(kind.rawValue) · 已保存", kind)
        }
        if status == errSecSuccess {
            return (nil, "已有配对记录 · 格式无法加载", nil)
        }
        if status == errSecMissingEntitlement {
            return (nil, "钥匙串权限不足，请核对签名身份", nil)
        }
        return (nil, "配对钥匙串暂不可读 · 请解锁后重试", nil)
    }

    static func exists() -> Bool {
        let status = SecItemCopyMatching(query as CFDictionary, nil)
        return status == errSecSuccess || status == errSecInteractionNotAllowed
    }

    static func isLocked() -> Bool {
        SecItemCopyMatching(query as CFDictionary, nil) == errSecInteractionNotAllowed
    }

    static func saveImported(_ bytes: Data) throws {
        let attrs: [String: Any] = [
            kSecValueData as String: bytes,
            kSecAttrAccessible as String: kSecAttrAccessibleWhenUnlockedThisDeviceOnly,
        ]
        var status = SecItemUpdate(query as CFDictionary, attrs as CFDictionary)
        if status == errSecItemNotFound {
            status = SecItemAdd(query.merging(attrs) { _, v in v } as CFDictionary, nil)
        }
        guard status == errSecSuccess else { throw ImportFailure.storage }
        var verifyQuery = query
        verifyQuery[kSecReturnData as String] = true
        var stored: CFTypeRef?
        guard SecItemCopyMatching(verifyQuery as CFDictionary, &stored) == errSecSuccess,
              (stored as? Data) == bytes else {
            throw ImportFailure.verify
        }
    }

    static func addSelfPaired(_ bytes: Data) -> Bool {
        guard RecordKind.inspect(bytes) == .remote else { return false }
        let attrs: [String: Any] = [
            kSecValueData as String: bytes,
            kSecAttrAccessible as String: kSecAttrAccessibleWhenUnlockedThisDeviceOnly,
        ]
        var status = SecItemAdd(query.merging(attrs) { _, v in v } as CFDictionary, nil)
        if status == errSecDuplicateItem {
            status = SecItemUpdate(query as CFDictionary, attrs as CFDictionary)
        }
        guard status == errSecSuccess else { return false }
        var verifyQuery = query
        verifyQuery[kSecReturnData as String] = true
        var stored: CFTypeRef?
        return SecItemCopyMatching(verifyQuery as CFDictionary, &stored) == errSecSuccess
            && (stored as? Data) == bytes
    }

    static func delete() -> Bool {
        let status = SecItemDelete(query as CFDictionary)
        return status == errSecSuccess || status == errSecItemNotFound
    }
}

// MARK: - D13 Bonjour Loopback Discovery & Trusted Device FFI Bridge

final class ArcaLoopbackDiscovery: NSObject, NetServiceDelegate {
    private var browser: NWBrowser?
    private var service: NetService?
    private var complete: ((Int?) -> Void)?

    func find(timeout: TimeInterval = 4.5, _ done: @escaping (Int?) -> Void) {
        complete = done
        let params = NWParameters()
        params.requiredInterfaceType = .loopback
        let browser = NWBrowser(for: .bonjour(type: "_remotepairing._tcp", domain: "local."), using: params)
        self.browser = browser
        browser.browseResultsChangedHandler = { [weak self] results, _ in
            guard let self, self.complete != nil else { return }
            guard results.count == 1 else {
                if results.count > 1 { self.finish(nil) }
                return
            }
            guard self.service == nil, let result = results.first,
                  case let .service(name, type, domain, _) = result.endpoint else { return }
            let value = NetService(domain: domain, type: type, name: name)
            self.service = value
            value.delegate = self
            value.resolve(withTimeout: 3)
        }
        browser.stateUpdateHandler = { [weak self] state in
            if case .failed = state {
                self?.finish(nil)
            }
        }
        browser.start(queue: .main)
        DispatchQueue.main.asyncAfter(deadline: .now() + timeout) { [weak self] in
            self?.finish(nil)
        }
    }

    func netServiceDidResolveAddress(_ sender: NetService) {
        guard sender === service else { return }
        let valid = (1024...65535).contains(sender.port) && sender.port != 62078
        finish(valid ? sender.port : nil)
    }

    func netService(_ sender: NetService, didNotResolve errorDict: [String: NSNumber]) {
        guard sender === service else { return }
        finish(nil)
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

final class ArcaTrustedDeviceBridge: @unchecked Sendable {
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
            "连接本机 RP 端点",
            "TCP 已连接，等待 RP 握手",
            "RP 握手通过，验证配对",
            "配对验证通过，请求隧道端口",
            "连接协商的隧道端口",
            "建立 TLS-PSK / CDTunnel",
            "隧道已建立，发现 RSD 服务",
            "RSD 已响应，连接受信任服务",
            "受信任服务已接入，读取本机 UDID",
            "可信设备服务校验通过",
            "等待系统配对确认",
            "保存并回读配对记录",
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
                    raw.bindMemory(to: UInt8.self).baseAddress,
                    raw.count,
                    ip,
                    port,
                    Unmanaged.passUnretained(self).toOpaque(),
                    { context, step in
                        guard let context else { return false }
                        return Unmanaged<ArcaTrustedDeviceBridge>.fromOpaque(context)
                            .takeUnretainedValue()
                            .progress(step)
                    },
                    out.baseAddress,
                    out.count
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
            2,
            nil,
            0,
            ip,
            port,
            Unmanaged.passUnretained(self).toOpaque(),
            { context, step in
                guard let context else { return false }
                return Unmanaged<ArcaTrustedDeviceBridge>.fromOpaque(context)
                    .takeUnretainedValue()
                    .progress(step)
            },
            { context, bytes, count in
                guard let context, let bytes, (1...131072).contains(count) else { return false }
                return Unmanaged<ArcaTrustedDeviceBridge>.fromOpaque(context)
                    .takeUnretainedValue()
                    .accept(Data(bytes: bytes, count: count))
            }
        )
    }
}

// MARK: - Helpers (Host Profile, UDID Masking, App Icon Extraction, Error Formatting)

enum ArcaHostProfileInspector {
    static func inspectHostProfile() -> HostProfileDevices {
        guard let url = Bundle.main.url(forResource: "embedded", withExtension: "mobileprovision"),
              let data = try? Data(contentsOf: url),
              let dict = try? profile(data) else {
            return .missing
        }
        return HostProfileDevices.inspect(profileDict: dict)
    }
}

enum ArcaUDIDMasker {
    static func mask(_ udid: String) -> String {
        guard udid.count >= 12 else { return "••••" }
        let prefix = udid.prefix(6)
        let suffix = udid.suffix(4)
        return "\(prefix)••••\(suffix)"
    }
}

enum ArcaAppIconExtractor {
    /// Extracts the highest-resolution real PNG icon from an unpacked `.app` directory.
    /// Never fabricates SF Symbols; returns nil if the app bundle has no readable PNG icon.
    static func extractIconPath(from appURL: URL, info: Dict, outputDir: URL) -> String? {
        var candidates: [String] = []
        if let icons = info["CFBundleIcons"] as? Dict,
           let primary = icons["CFBundlePrimaryIcon"] as? Dict,
           let files = primary["CFBundleIconFiles"] as? [String] {
            candidates.append(contentsOf: files.reversed())
        }
        if let files = info["CFBundleIconFiles"] as? [String] {
            candidates.append(contentsOf: files.reversed())
        }
        if let single = info["CFBundleIconFile"] as? String {
            candidates.append(single)
        }

        let fileManager = FileManager.default
        let rootEntries = (try? fileManager.contentsOfDirectory(at: appURL, includingPropertiesForKeys: nil)) ?? []
        let pngURLs = rootEntries.filter { $0.pathExtension.lowercased() == "png" }

        var matchedURLs: [URL] = []
        for prefix in candidates {
            let matching = pngURLs.filter {
                $0.deletingPathExtension().lastPathComponent.hasPrefix(prefix)
            }
            matchedURLs.append(contentsOf: matching)
        }
        if matchedURLs.isEmpty {
            matchedURLs = pngURLs.filter {
                $0.lastPathComponent.lowercased().contains("appicon")
                    || $0.lastPathComponent.lowercased().contains("icon")
            }
        }

        // Prefer highest pixel resolution readable by UIImage (UIKit decodes both standard and CgBI PNGs)
        var bestImage: UIImage?
        var bestArea: CGFloat = 0
        for url in matchedURLs {
            guard let img = UIImage(contentsOfFile: url.path) else { continue }
            let area = img.size.width * img.scale * img.size.height * img.scale
            if area > bestArea {
                bestArea = area
                bestImage = img
            }
        }
        guard let image = bestImage, let pngData = image.pngData() else {
            return nil
        }
        let dest = outputDir.appendingPathComponent("extracted-app-icon.png")
        do {
            try pngData.write(to: dest, options: .atomic)
            return dest.path
        } catch {
            return nil
        }
    }
}

enum ArcaEngineErrorFormatter {
    static func message(for error: Error) -> String {
        if let issue = error as? Issue { return issue.text }
        if let portal = error as? PortalError { return portal.userMessage }
        if error is CertificateQuota {
            return "Apple 拒绝签发证书（证书额度已满）。未撤销任何已有证书，请检查其他工具占用情况。"
        }
        if let imp = error as? ImportFailure { return imp.rawValue }
        return error.localizedDescription
    }
}
#endif
