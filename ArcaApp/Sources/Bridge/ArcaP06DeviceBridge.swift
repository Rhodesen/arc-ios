#if ARCA_REAL_ENGINE
import CryptoKit
import Foundation
import UIKit

// MARK: - P06 C FFI Wrapper for InstallationProxy, AFC, Read-Only Misagent & SpringBoardServices
// Aligned with SideStore's battle-tested full-resign architecture:
// - `misagent` is used STRICTLY read-only to inspect real device provisioning profile expiration dates.
// - All app installs and renewals go through full `zsign` + `AFC` + `installation_proxy` upgrade.

struct ArcaDeviceListedApp {
    let bundleID: String
    let name: String
    let version: String
    let build: String
    let signer: String
    let teamID: String
    let appIDPrefix: String
    let iconPath: String?
}

struct ArcaDeviceProfileSummary: Sendable {
    let uuid: String
    let bundleID: String
    let appIDPattern: String
    let isWildcard: Bool
    let teamID: String
    let appIDPrefix: String
    let expirationDate: Date
    let certFingerprints: Set<Data>
}

struct ArcaDeviceListResult {
    let apps: [ArcaDeviceListedApp]
    let totalSideloadedCount: Int
    let expiryByBundleID: [String: Date]
    let profilesByBundleID: [String: [ArcaDeviceProfileSummary]]
    let profilesOK: Bool
}

final class ArcaP06ProgressBridge: @unchecked Sendable {
    private let lock = NSLock()
    private var cancelled = false
    private var lastPhase: Int32 = 0
    private var lastPercent: Int32 = 0
    private let onProgress: (Int32, Int32) -> Void

    init(onProgress: @escaping (Int32, Int32) -> Void) {
        self.onProgress = onProgress
    }

    func cancel() {
        lock.lock()
        cancelled = true
        lock.unlock()
    }

    var reachedTransferOrInstall: Bool {
        lock.lock()
        defer { lock.unlock() }
        return lastPhase >= 1
    }

    var reachedInstalldPhase: Bool {
        lock.lock()
        defer { lock.unlock() }
        return lastPhase >= 2
    }

    fileprivate func report(phase: Int32, percent: Int32) -> Bool {
        lock.lock()
        lastPhase = max(lastPhase, phase)
        lastPercent = percent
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

    /// Queries user sideloaded apps, read-only `.mobileprovision` expirations via `misagent` + `p5_profile`,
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

        let profilesOK = (obj["profilesOk"] as? Bool) ?? true

        // Parse real `.mobileprovision` profiles via verified `profile(_:)` (p5_profile CMS validator).
        // Preserves both exact AND wildcard profiles and strictly separates `appIDPrefix` from `teamID`.
        var expiryByBundleID: [String: Date] = [:]
        var teamIDByBundleID: [String: String] = [:]
        var prefixByBundleID: [String: String] = [:]
        var profilesByBundleID: [String: [ArcaDeviceProfileSummary]] = [:]
        var wildcardProfiles: [ArcaDeviceProfileSummary] = []

        if let profileB64s = obj["profiles"] as? [String] {
            for b64 in profileB64s {
                guard let rawProf = Data(base64Encoded: b64),
                      let meta = parseProfileMetadata(rawProf) else {
                    continue
                }
                if meta.isWildcard {
                    wildcardProfiles.append(meta)
                    profilesByBundleID[meta.bundleID, default: []].append(meta)
                } else {
                    let bid = meta.bundleID
                    profilesByBundleID[bid, default: []].append(meta)
                    if let existing = expiryByBundleID[bid] {
                        if meta.expirationDate >= existing {
                            expiryByBundleID[bid] = meta.expirationDate
                            if !meta.teamID.isEmpty { teamIDByBundleID[bid] = meta.teamID }
                            if !meta.appIDPrefix.isEmpty { prefixByBundleID[bid] = meta.appIDPrefix }
                        }
                    } else {
                        expiryByBundleID[bid] = meta.expirationDate
                        if !meta.teamID.isEmpty { teamIDByBundleID[bid] = meta.teamID }
                        if !meta.appIDPrefix.isEmpty { prefixByBundleID[bid] = meta.appIDPrefix }
                    }
                }
            }
        }

        let rawApps = obj["apps"] as? [Dict] ?? []
        let apps: [ArcaDeviceListedApp] = rawApps.compactMap { row in
            guard let bid = row["bundleId"] as? String, !bid.isEmpty else { return nil }
            let rawTeam = (row["teamId"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
            let rawPrefix = (row["appIdPrefix"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
            let resolvedTeam = !rawTeam.isEmpty ? rawTeam : (teamIDByBundleID[bid] ?? "")
            let resolvedPrefix = !rawPrefix.isEmpty ? rawPrefix : (prefixByBundleID[bid] ?? resolvedTeam)

            // Fallback expiry for wildcard-signed apps when no exact profile exists
            if expiryByBundleID[bid] == nil, !resolvedTeam.isEmpty {
                let matchingWC = wildcardProfiles.filter { wc in
                    wc.teamID == resolvedTeam && wildcardMatches(pattern: wc.bundleID, bundleID: bid)
                }
                if let best = matchingWC.max(by: { $0.expirationDate < $1.expirationDate }) {
                    expiryByBundleID[bid] = best.expirationDate
                }
            }

            return ArcaDeviceListedApp(
                bundleID: bid,
                name: (row["name"] as? String) ?? bid,
                version: (row["version"] as? String) ?? "",
                build: (row["build"] as? String) ?? "",
                signer: (row["signer"] as? String) ?? "",
                teamID: resolvedTeam,
                appIDPrefix: resolvedPrefix,
                iconPath: row["iconPath"] as? String
            )
        }.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }

        return ArcaDeviceListResult(
            apps: apps,
            totalSideloadedCount: apps.count,
            expiryByBundleID: expiryByBundleID,
            profilesByBundleID: profilesByBundleID,
            profilesOK: profilesOK
        )
    }

    private static func wildcardMatches(pattern: String, bundleID: String) -> Bool {
        if pattern == "*" { return !bundleID.isEmpty }
        if pattern.hasSuffix(".*") {
            let base = String(pattern.dropLast(1))
            return bundleID.hasPrefix(base)
        }
        return pattern == bundleID
    }

    /// Parses a raw `.mobileprovision` CMS container via verified `p5_profile`, strictly separating
    /// `ApplicationIdentifierPrefix` from `TeamIdentifier` (Apple TN2311 / TN3125).
    static func parseProfileMetadata(_ rawProf: Data) -> ArcaDeviceProfileSummary? {
        guard let plist = try? profile(rawProf),
              let exp = plist["ExpirationDate"] as? Date,
              let ents = plist["Entitlements"] as? Dict,
              let appIdentifier = ents["application-identifier"] as? String,
              let dotIdx = appIdentifier.firstIndex(of: ".") else {
            return nil
        }
        let appIDPrefixFromEnt = String(appIdentifier[..<dotIdx]).trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        let appIDPrefix = ((plist["ApplicationIdentifierPrefix"] as? [String])?.first?
            .trimmingCharacters(in: .whitespacesAndNewlines).uppercased()) ?? appIDPrefixFromEnt
        let entTeam = (ents["com.apple.developer.team-identifier"] as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines).uppercased() ?? ""
        let plistTeam = ((plist["TeamIdentifier"] as? [String])?.first?
            .trimmingCharacters(in: .whitespacesAndNewlines).uppercased()) ?? ""
        let teamID = !entTeam.isEmpty ? entTeam : (!plistTeam.isEmpty ? plistTeam : appIDPrefix)

        let bundleID = String(appIdentifier[appIdentifier.index(after: dotIdx)...])
        let isWildcard = (bundleID == "*" || bundleID.hasSuffix(".*"))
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
            appIDPattern: appIdentifier,
            isWildcard: isWildcard,
            teamID: teamID,
            appIDPrefix: appIDPrefix,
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

    static func takeLastErrorDetail() -> String? {
        guard let rawPtr = arca_p6_last_error() else { return nil }
        defer { arca_free(rawPtr) }
        let text = String(cString: rawPtr).trimmingCharacters(in: .whitespacesAndNewlines)
        return text.isEmpty ? nil : text
    }

    static func errorMessage(for code: Int32, detail: String? = nil) -> String {
        let rawDetail = detail ?? takeLastErrorDetail()
        let lower = (rawDetail ?? "").lowercased()
        let safeDetail = rawDetail.map { ArcaDiagnosticRedactor.redact($0) }

        if code == 16 || code == 15, let safeDetail, !safeDetail.isEmpty {
            if lower.contains("maximumfreeapplimit")
                || lower.contains("maximum number of installed apps")
                || lower.contains("0xe800801c")
                || lower.contains("free provisioning profile has already been used") {
                return L("Free Apple Account 3-app active limit reached. Uninstall one sideloaded app and try again.")
            }
            if lower.contains("developermode") || lower.contains("developer mode") {
                return L("Developer Mode is off on this iPhone. Enable it in Settings > Privacy & Security > Developer Mode.")
            }
            if lower.contains("deviceosversiontoolow") || lower.contains("minimumosversion") {
                return L("This app requires a newer iOS version than this iPhone.")
            }
            if lower.contains("incorrectarchitecture") || lower.contains("unsupportedarchitecture") {
                return L("This IPA does not support this iPhone's CPU architecture.")
            }
            if lower.contains("insufficientspace") || lower.contains("no space left") || lower.contains("enospc") {
                return L("Not enough free storage on this iPhone to install this IPA.")
            }
            if lower.contains("mismatchedapplicationidentifierentitlement")
                || lower.contains("applicationverificationfailed")
                || lower.contains("0xe8008015")
                || lower.contains("0xe8008016")
                || lower.contains("0xe8008017")
                || lower.contains("invalid signature") {
                return L("iOS rejected the app signature or entitlements (%@). Try removing app extensions or re-signing with a fresh profile.", String(safeDetail.prefix(100)))
            }
            if lower.contains("packageinspectionfailed") || lower.contains("malformed") {
                return L("The IPA package is corrupted or incomplete (%@).", String(safeDetail.prefix(100)))
            }
            if lower.contains("bundleidentifiernotfound") {
                return L("This app is no longer installed on this iPhone.")
            }
        }

        let base: String
        switch code {
        case 0: return L("Completed")
        case 2: base = L("Device install tunnel timed out. Verify your loopback VPN is active and check device status before retrying.")
        case 3: return L("Cancelled")
        case 13: base = L("Could not read installed apps (installation_proxy connection failed).")
        case 14: base = L("Could not read the local signed IPA file.")
        case 15: base = L("AFC transfer to PublicStaging failed. Check free storage and loopback VPN.")
        case 16: base = L("iOS installd rejected the installation. Check the 3-app limit, Developer Mode, or app extensions.")
        case 18: return L("Installation was already completed by iOS before cancellation could take effect.")
        default: return RPEndpoint.message(for: code, isPairing: false)
        }
        if let safeDetail, !safeDetail.isEmpty {
            return "\(base) (\(String(safeDetail.prefix(120))))"
        }
        return base
    }
}
#endif
