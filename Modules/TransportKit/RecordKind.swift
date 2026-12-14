import Foundation

/// Structural classification only. Does not attest keys, device or producer.
enum RecordKind: String {
    case classic = "Lockdown", remote = "RPPairing", combined = "Lockdown + RPPairing"
    static let limit = 128 * 1024

    static func inspect(_ input: Data) -> RecordKind? {
        do { return recognize(try ImportFile.decode(input).fields) }
        catch { return nil } // Only used to display an existing, unreadable Keychain record.
    }

    static func recognize(_ fields: [String:Any]) -> RecordKind? {
        guard !fields.keys.contains(where: { $0.lowercased().contains("version") }) else { return nil }
        func text(_ key: String) -> Bool {
            guard let value = fields[key] as? String else { return false }
            return !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
        let keys = ["RootPrivateKey","HostPrivateKey","RootCertificate","HostCertificate","DeviceCertificate"]
        let hasClassic = (keys + ["HostID","SystemBUID"]).contains { fields[$0] != nil }
        let hasRemote = ["identifier","public_key","private_key","alt_irk"].contains { fields[$0] != nil }
        if hasClassic {
            guard text("HostID"), text("SystemBUID"),
                  keys.allSatisfy({ (fields[$0] as? Data)?.isEmpty == false }) else { return nil }
        }
        if hasRemote {
            guard text("identifier"), (fields["public_key"] as? Data)?.count == 32,
                  (fields["private_key"] as? Data)?.count == 32,
                  fields["alt_irk"] == nil || (fields["alt_irk"] as? Data)?.count == 16 else { return nil }
            return hasClassic ? .combined : .remote
        }
        return hasClassic ? .classic : nil
    }
}

enum ImportFailure: String, Error {
    case cloud = "iCloud 文件未下载，请先在“文件”中下载"
    case unsupported = "请选择本机 plist、XML 或配对文件"
    case permission = "文件权限不足"
    case unavailable = "文件不可用或已移走"
    case coordination = "系统无法协调文件访问"
    case cleanup = "临时副本清理失败，未保存"
    case read = "文件读取失败"
    case empty = "文件为空"
    case large = "文件超过 128 KiB"
    case format = "无法解析 XML 或二进制 plist"
    case shape = "未识别配对结构"
    case storage = "钥匙串写入失败，检查签名与解锁状态"
    case verify = "已写入，但钥匙串回读不一致"

    static func classify(_ error: Error, fallback: ImportFailure) -> ImportFailure {
        if let known = error as? ImportFailure { return known }
        if let issue = error as? CocoaError {
            switch issue.code {
            case .fileReadNoPermission: return .permission
            case .fileReadNoSuchFile, .fileNoSuchFile: return .unavailable
            default: break
            }
        }
        return fallback
    }
}

enum ImportFile {
    static let extensions = ["plist", "xml", "mobiledevicepairing", "mobiledevicepair"]

    static func accepts(_ url: URL) -> Bool {
        url.isFileURL && (url.host ?? "").isEmpty && url.user == nil && url.password == nil &&
            extensions.contains(url.pathExtension.lowercased())
    }

    static func removable(_ url: URL, picker: Bool, temporary: URL) -> Bool {
        guard picker, accepts(url) else { return false }
        let parent = url.deletingLastPathComponent().resolvingSymlinksInPath().standardizedFileURL.path
        let root = temporary.resolvingSymlinksInPath().standardizedFileURL.path
        guard parent == root || parent.hasPrefix(root + "/") else { return false }
        do { return try FileManager.default.attributesOfItem(atPath:url.path)[.type] as? FileAttributeType == .typeRegular }
        catch { return false } // Never unlink an unverified URL.
    }

    static func readDocument(_ url: URL) throws -> Data {
        guard accepts(url) else { throw ImportFailure.unsupported }
        let attrs = try FileManager.default.attributesOfItem(atPath:url.path)
        guard attrs[.type] as? FileAttributeType == .typeRegular else { throw ImportFailure.unavailable }
        return try read(url)
    }

    static func checkCloud(ubiquitous: Bool, downloaded: Bool) throws {
        if ubiquitous && !downloaded { throw ImportFailure.cloud }
    }

    static func read(_ url: URL) throws -> Data {
        let handle = try FileHandle(forReadingFrom: url)
        let result = Result { () throws -> Data in
            var buffer = Data()
            while let part = try handle.read(upToCount: RecordKind.limit + 1 - buffer.count), !part.isEmpty {
                buffer.append(part)
                if buffer.count > RecordKind.limit { throw ImportFailure.large }
            }
            guard !buffer.isEmpty else { throw ImportFailure.empty }
            return buffer
        }
        try handle.close()
        return try result.get()
    }

    static func decode(_ input: Data) throws -> (fields: [String:Any], format: String) {
        guard !input.isEmpty else { throw ImportFailure.empty }
        guard input.count <= RecordKind.limit else { throw ImportFailure.large }
        var format = PropertyListSerialization.PropertyListFormat.binary
        let object: Any
        do { object = try PropertyListSerialization.propertyList(from:input, options:[], format:&format) }
        catch { throw ImportFailure.format }
        guard format == .xml || format == .binary else { throw ImportFailure.format }
        guard let fields = object as? [String:Any] else { throw ImportFailure.shape }
        return (fields, format == .xml ? "XML" : "二进制")
    }

    static func process(_ input: Data, report: (String) -> Void, save: (Data) throws -> Void) throws {
        report("解析 plist…")
        let decoded = try decode(input)
        report("解析通过 · " + decoded.format)
        guard let kind = RecordKind.recognize(decoded.fields) else { throw ImportFailure.shape }
        report("结构 · " + kind.rawValue)
        report("写入本机钥匙串…")
        try save(input)
        report("保存并回读成功 · 未认证")
    }
}
