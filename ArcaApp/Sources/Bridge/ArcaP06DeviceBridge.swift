#if ARCA_REAL_ENGINE
import CryptoKit
import Foundation
import UIKit

// MARK: - P06 C FFI Wrapper for InstallationProxy, AFC, Misagent & SpringBoardServices

struct ArcaDeviceListedApp {
    let bundleID: String
    let name: String
    let version: String
    let signer: String
    let teamID: String
    let iconPath: String?
    var inferredTeam = false
}

struct ArcaDeviceProfileSummary: Codable, Sendable {
    let uuid: String
    let bundleID: String
    let teamID: String
    let expirationDate: Date
    let certFingerprints: Set<Data>
}

struct ArcaDeviceListResult {
    let apps: [ArcaDeviceListedApp]
    let expiryByBundleID: [String: Date]
    let profilesByBundleID: [String: [ArcaDeviceProfileSummary]]
}

final class ArcaP06ProgressBridge: @unchecked Sendable {
    private let lock = NSLock()
    private var cancelled = false
    private let onProgress: (Int32, Int32) -> Void

    init(onProgress: @escaping (Int32, Int32) -> Void) {
        self.onProgress = onProgress
    }

    func cancel() {
        lock.lock()
        cancelled = true
        lock.unlock()
    }

    fileprivate func report(phase: Int32, percent: Int32) -> Bool {
        lock.lock()
        let stopped = cancelled
        lock.unlock()
        if stopped { return false }
        DispatchQueue.main.async {
            self.onProgress(phase, percent)
        }
        return true
    }
}

enum ArcaP06DeviceBridge {

    static var iconCacheDirectory: URL {
        let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
        return caches.appendingPathComponent("ArcaIcons", isDirectory: true)
    }

    /// Queries user sideloaded apps, real `.mobileprovision` expirations via `misagent` + `p5_profile`,
    /// and caches real PNG icons via `SpringBoardServices` over a single reused D13 CDTunnel + RSD session.
    static func listInstalledApps(record: Data, ip: UInt32, port: UInt16) throws -> ArcaDeviceListResult {
        let cachePath = iconCacheDirectory.path
        let rawPtr: UnsafeMutablePointer<CChar>? = record.withUnsafeBytes { raw in
            cachePath.withCString { dirPtr in
                arca_p6_list_apps(
                    raw.bindMemory(to: UInt8.self).baseAddress,
                    raw.count,
                    ip,
                    port,
                    dirPtr
                )
            }
        }
        guard let rawPtr else {
            throw Issue("无法连接本机安装服务，请确认 LocalDevVPN / Surge 回环已开启。")
        }
        defer { arca_free(rawPtr) }
        let jsonData = Data(bytes: rawPtr, count: strlen(rawPtr))
        guard let obj = try JSONSerialization.jsonObject(with: jsonData) as? Dict else {
            throw Issue("本机应用列表响应解析失败。")
        }
        if let errCode = obj["error"] as? Int {
            throw Issue(errorMessage(for: Int32(errCode)))
        }

        // Parse real `.mobileprovision` profiles via verified `profile(_:)` (p5_profile CMS validator)
        var expiryByBundleID: [String: Date] = [:]
        var teamIDByBundleID: [String: String] = [:]
        var profilesByBundleID: [String: [ArcaDeviceProfileSummary]] = [:]
        if let profileB64s = obj["profiles"] as? [String] {
            for b64 in profileB64s {
                guard let rawProf = Data(base64Encoded: b64),
                      let meta = parseProfileMetadata(rawProf) else {
                    continue
                }
                let bid = meta.bundleID
                if bid != "*" {
                    profilesByBundleID[bid, default: []].append(meta)
                    if let existing = expiryByBundleID[bid] {
                        if meta.expirationDate >= existing {
                            expiryByBundleID[bid] = meta.expirationDate
                            if !meta.teamID.isEmpty { teamIDByBundleID[bid] = meta.teamID }
                        }
                    } else {
                        expiryByBundleID[bid] = meta.expirationDate
                        if !meta.teamID.isEmpty { teamIDByBundleID[bid] = meta.teamID }
                    }
                }
            }
        }

        let rawApps = obj["apps"] as? [Dict] ?? []
        let apps: [ArcaDeviceListedApp] = rawApps.compactMap { row in
            guard let bid = row["bundleId"] as? String, !bid.isEmpty else { return nil }
            let rawTeam = (row["teamId"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let resolvedTeam = !rawTeam.isEmpty ? rawTeam : (teamIDByBundleID[bid] ?? "")
            return ArcaDeviceListedApp(
                bundleID: bid,
                name: (row["name"] as? String) ?? bid,
                version: (row["version"] as? String) ?? "",
                signer: (row["signer"] as? String) ?? "",
                teamID: resolvedTeam,
                iconPath: row["iconPath"] as? String,
                inferredTeam: rawTeam.isEmpty
            )
        }.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }

        return ArcaDeviceListResult(
            apps: apps,
            expiryByBundleID: expiryByBundleID,
            profilesByBundleID: profilesByBundleID
        )
    }

    /// Parses a raw `.mobileprovision` CMS container via verified `p5_profile` and computes
    /// SHA-256 fingerprints of all embedded `DeveloperCertificates` for AMFI safety matching.
    static func parseProfileMetadata(_ rawProf: Data) -> ArcaDeviceProfileSummary? {
        guard let plist = try? profile(rawProf),
              let exp = plist["ExpirationDate"] as? Date,
              let ents = plist["Entitlements"] as? Dict,
              let appIdentifier = ents["application-identifier"] as? String,
              let dotIdx = appIdentifier.firstIndex(of: ".") else {
            return nil
        }
        let teamID = (plist["TeamIdentifier"] as? [String])?.first ?? (ents["com.apple.developer.team-identifier"] as? String) ?? ""
        let bundleID = String(appIdentifier[appIdentifier.index(after: dotIdx)...])
        let uuid = (plist["UUID"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        var hashes = Set<Data>()
        if let certs = plist["DeveloperCertificates"] as? [Data] {
            for cert in certs where !cert.isEmpty {
                hashes.insert(Data(SHA256.hash(data: cert)))
            }
        }
        return ArcaDeviceProfileSummary(
            uuid: uuid,
            bundleID: bundleID,
            teamID: teamID,
            expirationDate: exp,
            certFingerprints: hashes
        )
    }

    static func installIPA(
        record: Data,
        ip: UInt32,
        port: UInt16,
        ipaURL: URL,
        isUpgrade: Bool,
        bridge: ArcaP06ProgressBridge
    ) -> Int32 {
        record.withUnsafeBytes { raw in
            ipaURL.path.withCString { pathPtr in
                arca_p6_install(
                    raw.bindMemory(to: UInt8.self).baseAddress,
                    raw.count,
                    ip,
                    port,
                    pathPtr,
                    isUpgrade ? 1 : 0,
                    Unmanaged.passUnretained(bridge).toOpaque(),
                    { ctx, phase, pct in
                        guard let ctx else { return false }
                        return Unmanaged<ArcaP06ProgressBridge>.fromOpaque(ctx)
                            .takeUnretainedValue()
                            .report(phase: phase, percent: pct)
                    }
                )
            }
        }
    }

    static func uninstallApp(
        record: Data,
        ip: UInt32,
        port: UInt16,
        bundleID: String,
        bridge: ArcaP06ProgressBridge
    ) -> Int32 {
        record.withUnsafeBytes { raw in
            bundleID.withCString { bidPtr in
                arca_p6_uninstall(
                    raw.bindMemory(to: UInt8.self).baseAddress,
                    raw.count,
                    ip,
                    port,
                    bidPtr,
                    Unmanaged.passUnretained(bridge).toOpaque(),
                    { ctx, phase, pct in
                        guard let ctx else { return false }
                        return Unmanaged<ArcaP06ProgressBridge>.fromOpaque(ctx)
                            .takeUnretainedValue()
                            .report(phase: phase, percent: pct)
                    }
                )
            }
        }
    }

    static func installProfile(
        record: Data,
        ip: UInt32,
        port: UInt16,
        profile: Data
    ) -> Int32 {
        record.withUnsafeBytes { recRaw in
            profile.withUnsafeBytes { profRaw in
                arca_p6_install_profile(
                    recRaw.bindMemory(to: UInt8.self).baseAddress,
                    recRaw.count,
                    ip,
                    port,
                    profRaw.bindMemory(to: UInt8.self).baseAddress,
                    profRaw.count
                )
            }
        }
    }

    static func replaceProfiles(
        record: Data,
        ip: UInt32,
        port: UInt16,
        profilesToInstall: [Data],
        uuidsToRemove: [String]
    ) -> Int32 {
        guard !profilesToInstall.isEmpty else { return 4 }
        let payload: [String: Any] = [
            "install": profilesToInstall.map { $0.base64EncodedString() },
            "remove": uuidsToRemove,
        ]
        guard let jsonData = try? JSONSerialization.data(withJSONObject: payload),
              let jsonStr = String(data: jsonData, encoding: .utf8) else {
            return 4
        }
        return record.withUnsafeBytes { recRaw in
            jsonStr.withCString { jsonPtr in
                arca_p6_replace_profiles(
                    recRaw.bindMemory(to: UInt8.self).baseAddress,
                    recRaw.count,
                    ip,
                    port,
                    jsonPtr
                )
            }
        }
    }

    static func errorMessage(for code: Int32) -> String {
        switch code {
        case 0: return "完成"
        case 2: return "设备安装通道超时，请确认回环 VPN 在线后重试"
        case 3: return "已取消"
        case 13: return "无法读取本机已装应用列表（installation_proxy 连接失败）"
        case 14: return "无法读取本地已签名 IPA 文件"
        case 15: return "AFC 文件传输到设备 PublicStaging 失败，请检查剩余空间与回环连接"
        case 16: return "系统 installd 拒绝安装（请检查是否已达免费账户 3 个激活应用上限、开发者模式是否开启或描述文件是否有效）"
        case 17: return "系统 misagent 拒绝更新描述文件（可能原证书已失效或已彻底过期，建议导入原 IPA 重新签名安装）"
        default: return RPEndpoint.message(for: code, isPairing: false)
        }
    }
}
#endif
