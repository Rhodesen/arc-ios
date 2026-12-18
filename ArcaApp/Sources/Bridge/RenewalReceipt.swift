#if ARCA_REAL_ENGINE
import Foundation
import CryptoKit

/// Only a locally signed install can establish the signing leaf. Profile allowlists
/// alone cannot establish which certificate signed an installed executable.
struct RenewalReceipt: Codable {
    var proof: RenewalProof
    let sourceDigest: String
    let fromURL: Bool
    var sourceHost: String?
    let permissions: [String: Data]
    var pending = true
    var transaction = UUID()

    static func permissions(_ plan: SigningPlan) throws -> [String: Data] {
        var result: [String: Data] = [:]
        for component in plan.entitlementReport.componentPlans {
            for (key, value) in component.originalRaw {
                let bytes = try PropertyListSerialization.data(fromPropertyList: [value], format: .xml, options: 0)
                result[component.componentBundleID + " · " + key] = Data(SHA256.hash(data: bytes))
            }
        }
        return result
    }

    static func signed(_ plan: SigningPlan, _ materials: ResolvedSigningMaterials, _ pkg: Package,
                       digest: String, fromURL: Bool) throws -> Self {
        let info = pkg.parts.first?.info
        let version = (info?["CFBundleShortVersionString"] ?? info?["CFBundleVersion"]) as? String ?? ""
        let proof = RenewalProof(root: plan.plans.first?.mapped ?? "", team: plan.team, version: version,
            leaf: Data(SHA256.hash(data: materials.identity.cert)),
            profiles: materials.profiles.compactMap { ArcaP06DeviceBridge.parseProfileMetadata($0) })
        guard !materials.identity.cert.isEmpty, materials.profiles.count == plan.plans.count,
              proof.valid(for: Set(plan.plans.map(\.mapped))) else {
            throw Issue("签名证书或组件描述文件不匹配，请重新预检")
        }
        return Self(proof: proof, sourceDigest: digest, fromURL: fromURL, permissions: try permissions(plan))
    }

    private static let lock = NSLock()
    private static func file(_ id: String) -> URL {
        let name = SHA256.hash(data: Data(id.utf8)).map { String(format: "%02x", $0) }.joined()
        return FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Arca/Receipts").appendingPathComponent(name + ".json")
    }

    static func load(_ id: String) -> Self? {
        guard let bytes = try? Data(contentsOf: file(id)),
              let result = try? JSONDecoder().decode(Self.self, from: bytes), result.proof.root == id else { return nil }
        return result
    }

    static func forget(_ id: String) {
        lock.lock()
        defer { lock.unlock() }
        try? FileManager.default.removeItem(at: file(id))
    }

    private func save() throws {
        let url = Self.file(proof.root)
        var directory = url.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try directory.setResourceValues(values)
        try JSONEncoder().encode(self).write(to: url, options: .atomic)
    }

    mutating func begin() throws {
        Self.lock.lock()
        defer { Self.lock.unlock() }
        pending = true
        transaction = UUID()
        try save()
    }

    static let uncertain = "写入结果未确认，部分组件可能已更新。请检查配对和 VPN，重新读取资源库。仍未确认时请导入原 IPA 核对后安装。"

    func confirm(_ device: ArcaDeviceListResult) throws {
        guard proof.matches(device) else { throw Issue(Self.uncertain) }
        Self.lock.lock()
        defer { Self.lock.unlock() }
        guard Self.load(proof.root)?.transaction == transaction else { throw Issue(Self.uncertain) }
        var confirmed = self
        confirmed.pending = false
        try confirmed.save()
    }

    func verify(record: Data, ip: UInt32, port: UInt16) throws -> ArcaDeviceListResult {
        do {
            let device = try ArcaP06DeviceBridge.listInstalledApps(record: record, ip: ip, port: port)
            try confirm(device)
            return device
        } catch { throw Issue(Self.uncertain) }
    }
}

struct RenewalEvent: Codable {
    let date: Date
    let result: String
    let expiry: Date?

    // Store only a bounded set of recovery instructions. Raw errors may contain account data.
    static func recovery(_ reason: String, pending: Bool) -> String {
        if pending { return "Check pairing and VPN, then reload the library." }
        if reason.contains("取消") { return "Cancelled" }
        if reason.contains("有效期") { return "Validity did not increase. Try again later." }
        if reason.contains("登录") || reason.contains("会话") { return "Sign in again." }
        if ["配对", "VPN", "端口", "回环"].contains(where: reason.contains) {
            return "Check pairing and VPN, then reload the library."
        }
        if reason.contains("证书") { return "Full re-sign or import the current IPA." }
        if reason.contains("IPA") || reason.contains("预检") { return "Review the original IPA and reinstall." }
        return "Review the renewal log before trying again."
    }

    static func history(_ id: String) -> [Self] {
        guard let bytes = UserDefaults.standard.data(forKey: "renewal.history." + id) else { return [] }
        return (try? JSONDecoder().decode([Self].self, from: bytes)) ?? []
    }

    @MainActor static func record(_ id: String, result: String, expiry: Date? = nil) {
        let entry = Self(date: Date(), result: result, expiry: expiry)
        let events = [entry] + history(id).prefix(29)
        if let data = try? JSONEncoder().encode(Array(events)) {
            UserDefaults.standard.set(data, forKey: "renewal.history." + id)
        }
    }
}
#endif
