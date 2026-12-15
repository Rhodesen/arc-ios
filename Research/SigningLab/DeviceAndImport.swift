import Foundation

enum DeviceUDID {
    /// Accepts only genuine Apple device UDIDs:
    /// - Legacy 40-char hexadecimal UDID
    /// - Modern 8-hex + '-' + 16-hex (25-char) UDID
    /// Explicitly rejects UUIDs (8-4-4-4-12), ECIDs, serial numbers, whitespace, and empty strings.
    static func isValid(_ raw: String) -> Bool {
        let bytes = Array(raw.utf8)
        func isHex(_ b: UInt8) -> Bool {
            (48...57).contains(b) || (65...70).contains(b) || (97...102).contains(b)
        }
        if bytes.count == 40 {
            return bytes.allSatisfy(isHex)
        }
        if bytes.count == 25 {
            return bytes[8] == 45 && bytes[0..<8].allSatisfy(isHex) && bytes[9..<25].allSatisfy(isHex)
        }
        return false
    }
}

enum HostProfileDevices: Equatable {
    case missing
    case noDeviceList
    case single(String)
    case multiple([String])
    case invalid(String)

    static func inspect(profileDict: Dict?) -> HostProfileDevices {
        guard let dict = profileDict else { return .missing }
        guard let devices = dict["ProvisionedDevices"] as? [String], !devices.isEmpty else {
            return .noDeviceList
        }
        if devices.count == 1 {
            return DeviceUDID.isValid(devices[0]) ? .single(devices[0]) : .invalid(devices[0])
        }
        return .multiple(devices)
    }
}

enum TrustedDeviceResult: Equatable {
    case resolved(String)
    case noPairingRecord
    case unavailable(String)
}

enum DeviceResolutionSource: Equatable {
    case trustedService
    case singleDeviceHostProfile

    var label: String {
        switch self {
        case .trustedService: return "可信设备服务（D13）"
        case .singleDeviceHostProfile: return "单设备宿主描述文件"
        }
    }
}

struct ResolvedDevice: Equatable {
    let udid: String
    let source: DeviceResolutionSource
}

enum DeviceIdentityResolver {
    static func resolve(trusted: TrustedDeviceResult, hostProfile: HostProfileDevices) throws -> ResolvedDevice {
        switch trusted {
        case .resolved(let raw):
            guard DeviceUDID.isValid(raw) else {
                throw Issue("可信设备服务返回的标识不是有效 UDID（已拒绝 ECID、序列号或配对标识）。未写入账户。")
            }
            switch hostProfile {
            case .single(let single):
                guard single.caseInsensitiveCompare(raw) == .orderedSame else {
                    throw Issue("可信设备服务返回的本机 UDID 与宿主描述文件设备不一致，请核对回送地址是否为本机。未写入账户。")
                }
            case .multiple(let list):
                guard list.contains(where: { $0.caseInsensitiveCompare(raw) == .orderedSame }) else {
                    throw Issue("可信设备服务返回的本机 UDID 不在宿主描述文件设备列表中，请核对回送地址是否为本机。未写入账户。")
                }
            case .noDeviceList, .missing, .invalid:
                break
            }
            return ResolvedDevice(udid: raw, source: .trustedService)

        case .noPairingRecord:
            if case .single(let single) = hostProfile {
                return ResolvedDevice(udid: single, source: .singleDeviceHostProfile)
            }
            throw Issue("当前宿主描述文件无法唯一确定本机（\(describe(hostProfile))），且尚未配置本机配对记录。请先导入配对文件或执行本机自配对，再通过可信设备服务确认本机 UDID。未写入账户。")

        case .unavailable(let reason):
            if case .single(let single) = hostProfile {
                return ResolvedDevice(udid: single, source: .singleDeviceHostProfile)
            }
            throw Issue("可信设备服务无法确认本机 UDID（\(reason)），且宿主描述文件无法唯一确定本机（\(describe(hostProfile))）。请确认 Surge / LocalDevVPN 回环已开启并核对设备 IP 与 RP 端口后重试。未写入账户。")
        }
    }

    private static func describe(_ profile: HostProfileDevices) -> String {
        switch profile {
        case .missing: return "未找到有效宿主描述文件"
        case .noDeviceList: return "描述文件未列出设备"
        case .single: return "单设备描述文件"
        case .multiple(let list): return "包含 \(list.count) 台设备"
        case .invalid: return "描述文件设备标识格式无效"
        }
    }
}

struct RPEndpoint: Equatable {
    let host: String
    let ip: UInt32
    let port: UInt16

    init?(_ hostRaw: String, _ portRaw: String) {
        let h = hostRaw.trimmingCharacters(in: .whitespacesAndNewlines)
        let p = portRaw.trimmingCharacters(in: .whitespacesAndNewlines)
        let parts = h.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 4 else { return nil }
        var octets = [UInt8]()
        for part in parts {
            guard !part.isEmpty, part.count <= 3, part.allSatisfy({ $0.isASCII && $0.isNumber }),
                  let v = UInt8(part) else { return nil }
            if part.count > 1 && part.first == "0" { return nil }
            octets.append(v)
        }
        let isPrivate = octets[0] == 10
            || (octets[0] == 172 && (16...31).contains(octets[1]))
            || (octets[0] == 192 && octets[1] == 168)
        let isLoopback = octets[0] == 127
        let isLinkLocal = octets[0] == 169 && octets[1] == 254
        let isShared = octets[0] == 100 && (64...127).contains(octets[1])
        guard isPrivate || isLoopback || isLinkLocal || isShared else { return nil }
        guard !p.isEmpty, p.count <= 5, p.allSatisfy({ $0.isASCII && $0.isNumber }),
              let portNum = UInt16(p), portNum > 1023, portNum != 62078 else { return nil }
        self.host = h
        self.ip = (UInt32(octets[0]) << 24) | (UInt32(octets[1]) << 16) | (UInt32(octets[2]) << 8) | UInt32(octets[3])
        self.port = portNum
    }

    static func shouldRetryDiscovery(result: Int32, stage: Int32, manualPort: Bool, retried: Bool) -> Bool {
        !manualPort && !retried && (1...2).contains(stage) && [1, 2, 9].contains(result)
    }

    static func message(for code: Int32, isPairing: Bool = false) -> String {
        switch code {
        case 0: return isPairing ? "本机配对记录已保存并回读" : "可信设备服务已确认本机 UDID"
        case 1: return "设备通信步骤未通过"
        case 2: return "连接或应答超时"
        case 3: return "已取消"
        case 4: return "请使用本机私有/回环地址和 RP 高位端口（不可用 62078）"
        case 5: return "RPPairing 记录无效或密钥不匹配"
        case 7: return "当前端点需要额外 PIN，请改用已有配对文件"
        case 8: return "新配对记录未能保存或回读"
        case 9: return "连接被拒绝，请核对回环代理与 RP 端口"
        case 10: return "系统拒绝本地网络连接，请检查本地网络权限与回环配置"
        case 11: return "可信设备服务未返回有效 UDID"
        case 12: return "RSD 与 Lockdown 返回的 UDID 不一致"
        default: return "本机设备服务组件未完成"
        }
    }
}

enum IncomingDocumentKind: Equatable {
    case ipa
    case pairing
}

enum IPAImportPolicy {
    static let maxSize = 268_435_456 // 256 MiB

    static func classify(_ url: URL) -> IncomingDocumentKind? {
        guard url.isFileURL, (url.host ?? "").isEmpty, url.user == nil, url.password == nil else {
            return nil
        }
        let ext = url.pathExtension.lowercased()
        if ext == "ipa" { return .ipa }
        if ImportFile.extensions.contains(ext) { return .pairing }
        return nil
    }

    static func acceptsIPA(_ url: URL) -> Bool {
        classify(url) == .ipa
    }

    static func removableTemporaryCopy(_ url: URL, fromPicker: Bool, temporary: URL) -> Bool {
        guard fromPicker, acceptsIPA(url) else { return false }
        let parent = url.deletingLastPathComponent().resolvingSymlinksInPath().standardizedFileURL.path
        let root = temporary.resolvingSymlinksInPath().standardizedFileURL.path
        guard parent == root || parent.hasPrefix(root + "/") else { return false }
        do {
            return try FileManager.default.attributesOfItem(atPath: url.path)[.type] as? FileAttributeType == .typeRegular
        } catch {
            return false
        }
    }

    static func checkCloud(ubiquitous: Bool, downloaded: Bool) throws {
        if ubiquitous && !downloaded {
            throw Issue("iCloud 文件尚未下载到本机，请先在“文件”中下载后再导入。")
        }
    }

    static func classifyAccessError(_ error: Error, fallback: String) -> Issue {
        if let issue = error as? Issue { return issue }
        if let cocoa = error as? CocoaError {
            switch cocoa.code {
            case .fileReadNoPermission:
                return Issue("没有读取该 IPA 文件的权限，请重试或通过“文件 → 打开方式”导入。")
            case .fileReadNoSuchFile, .fileNoSuchFile:
                return Issue("IPA 文件不可用或已被移走。")
            default:
                break
            }
        }
        return Issue(fallback)
    }

    private static func validateAndCopyRegularFile(from source: URL, to destination: URL, moveTemporary: Bool = false) throws {
        let attrs: [FileAttributeKey: Any]
        do {
            attrs = try FileManager.default.attributesOfItem(atPath: source.path)
        } catch {
            throw classifyAccessError(error, fallback: "无法读取 IPA 文件属性，请确认文件位于本机。")
        }
        guard attrs[.type] as? FileAttributeType == .typeRegular else {
            throw Issue("不支持目录或符号链接，请选择普通本地 .ipa 文件。")
        }
        guard let sizeNumber = attrs[.size] as? NSNumber else {
            throw Issue("无法获取 IPA 文件大小。")
        }
        let size = sizeNumber.int64Value
        guard size > 0 else { throw Issue("IPA 文件为空。") }
        guard size <= Int64(maxSize) else { throw Issue("IPA 文件超过 256 MiB 上限。") }
        do {
            if FileManager.default.fileExists(atPath: destination.path) {
                try FileManager.default.removeItem(at: destination)
            }
            if moveTemporary {
                do {
                    try FileManager.default.moveItem(at: source, to: destination)
                } catch {
                    try FileManager.default.copyItem(at: source, to: destination)
                }
            } else {
                try FileManager.default.copyItem(at: source, to: destination)
            }
        } catch {
            throw classifyAccessError(error, fallback: "复制 IPA 到应用工作区失败，请检查权限与可用空间。")
        }
    }

    static func copyIntoWorkspace(_ url: URL, to destination: URL, fromPicker: Bool, temporary: URL) throws {
        guard acceptsIPA(url) else {
            throw Issue("请选择扩展名为 .ipa 的本地应用包。")
        }
        let isTempCopy = removableTemporaryCopy(url, fromPicker: fromPicker, temporary: temporary)
        if isTempCopy {
            defer {
                if removableTemporaryCopy(url, fromPicker: true, temporary: temporary) {
                    _ = try? FileManager.default.removeItem(at: url)
                }
            }
            try validateAndCopyRegularFile(from: url, to: destination, moveTemporary: true)
            return
        }
        #if canImport(Darwin)
        do {
            let values = try url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .isUbiquitousItemKey, .ubiquitousItemDownloadingStatusKey])
            if values.isSymbolicLink == true || values.isRegularFile == false {
                throw Issue("不支持目录或符号链接，请选择普通本地 .ipa 文件。")
            }
            try checkCloud(
                ubiquitous: values.isUbiquitousItem == true,
                downloaded: values.ubiquitousItemDownloadingStatus == .current || values.ubiquitousItemDownloadingStatus == .downloaded
            )
        } catch let issue as Issue {
            throw issue
        } catch {
            throw classifyAccessError(error, fallback: "无法检查外部 IPA 文件状态，请确认文件位于本机。")
        }
        var coordError: NSError?
        var copyResult: Result<Void, Error>?
        NSFileCoordinator().coordinate(readingItemAt: url, options: .withoutChanges, error: &coordError) { target in
            copyResult = Result { try validateAndCopyRegularFile(from: target, to: destination) }
        }
        if let coordError {
            throw classifyAccessError(coordError, fallback: "系统无法协调读取该 IPA 文件，请确认已下载到本机后重试。")
        }
        guard let copyResult else {
            throw Issue("系统未完成文件协调读取，请重试。")
        }
        try copyResult.get()
        #else
        try validateAndCopyRegularFile(from: url, to: destination)
        #endif
    }
}

enum PickerPurpose: Equatable {
    case ipaImport
    case pairingImport
    case ipaExport
}

enum PickerEvent: Equatable {
    case picked(PickerPurpose, URL)
    case emptySelection(PickerPurpose)
    case cancelled(PickerPurpose)
    case dismissedWithoutCallback(PickerPurpose)
    case stale
}

struct PickerSession {
    private(set) var activeToken: UUID?
    private(set) var activePurpose: PickerPurpose?

    var isActive: Bool { activeToken != nil }

    mutating func begin(_ purpose: PickerPurpose) -> UUID? {
        guard activeToken == nil else { return nil }
        let token = UUID()
        activeToken = token
        activePurpose = purpose
        return token
    }

    mutating func finish(token: UUID, urls: [URL]) -> PickerEvent {
        guard let current = activeToken, current == token, let purpose = activePurpose else {
            return .stale
        }
        activeToken = nil
        activePurpose = nil
        guard let first = urls.first else {
            return .emptySelection(purpose)
        }
        return .picked(purpose, first)
    }

    mutating func cancel(token: UUID) -> PickerEvent {
        guard let current = activeToken, current == token, let purpose = activePurpose else {
            return .stale
        }
        activeToken = nil
        activePurpose = nil
        return .cancelled(purpose)
    }

    mutating func dismissedWithoutCallback(token: UUID) -> PickerEvent {
        guard let current = activeToken, current == token, let purpose = activePurpose else {
            return .stale
        }
        activeToken = nil
        activePurpose = nil
        return .dismissedWithoutCallback(purpose)
    }

    mutating func reset() {
        activeToken = nil
        activePurpose = nil
    }
}
