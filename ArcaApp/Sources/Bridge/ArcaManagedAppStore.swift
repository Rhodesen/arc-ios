#if ARCA_REAL_ENGINE
import Foundation

/// Local archive of Arca-installed IPA sources (`Application Support/Arca/ManagedApps/`).
/// Required for genuine 7-day in-place renewal because iOS sandboxes `/var/containers/Bundle`.
/// Marks all archived folders `isExcludedFromBackup = true` so iCloud backup is never bloated.
struct ArcaManagedAppArchive: Codable, Equatable, Sendable {
    let mappedBundleID: String
    let originalBundleID: String
    let displayName: String
    let excludedExtensionFolders: [String]
    let allowDegradations: Bool
    let archivedAt: Date
}

struct ArcaCachedInstalledAppRecord: Codable, Equatable, Sendable {
    let bundleID: String
    let name: String
    let version: String
    let expirationDate: Date?
    let teamName: String
}

struct ArcaCachedInstalledAppsSnapshot: Codable, Equatable, Sendable {
    let syncedAt: Date
    let apps: [ArcaCachedInstalledAppRecord]
}

struct ArcaCachedAppIDEntry: Codable, Equatable, Sendable {
    let id: String
    let name: String
    let identifier: String
    let expirationDate: Date?
}

struct ArcaCachedCertEntry: Codable, Equatable, Sendable {
    let name: String
    let expirationDate: Date?
    let hasLocalPrivateKey: Bool
}

struct ArcaCachedDevResourcesSnapshot: Codable, Equatable, Sendable {
    let adsidHash: String
    let syncedAt: Date
    let used: Int?
    let limit: Int?
    let appIDs: [ArcaCachedAppIDEntry]
    let certs: [ArcaCachedCertEntry]
}

enum ArcaManagedAppStore {
    private static var arcaSupportDir: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
        return base.appendingPathComponent("Arca", isDirectory: true)
    }

    private static var rootDir: URL {
        arcaSupportDir.appendingPathComponent("ManagedApps", isDirectory: true)
    }

    private static var installedCacheURL: URL {
        arcaSupportDir.appendingPathComponent("installed_apps_cache.json")
    }

    private static var devResourcesCacheURL: URL {
        arcaSupportDir.appendingPathComponent("dev_resources_cache.json")
    }

    private static func folder(forBundleID bundleID: String) -> URL {
        let safe = bundleID.map { ch -> Character in
            (ch.isASCII && (ch.isLetter || ch.isNumber || ch == "." || ch == "-" || ch == "_")) ? ch : "_"
        }
        return rootDir.appendingPathComponent(String(safe), isDirectory: true)
    }

    static func ipaURL(forBundleID bundleID: String) -> URL {
        folder(forBundleID: bundleID).appendingPathComponent("source.ipa")
    }

    private static func manifestURL(forBundleID bundleID: String) -> URL {
        folder(forBundleID: bundleID).appendingPathComponent("manifest.json")
    }

    static func hasArchive(forBundleID bundleID: String) -> Bool {
        FileManager.default.fileExists(atPath: ipaURL(forBundleID: bundleID).path)
            && FileManager.default.fileExists(atPath: manifestURL(forBundleID: bundleID).path)
    }

    static func loadArchive(forBundleID bundleID: String) -> (manifest: ArcaManagedAppArchive, ipaURL: URL)? {
        let mURL = manifestURL(forBundleID: bundleID)
        let iURL = ipaURL(forBundleID: bundleID)
        guard FileManager.default.fileExists(atPath: iURL.path),
              let data = try? Data(contentsOf: mURL),
              let manifest = try? JSONDecoder().decode(ArcaManagedAppArchive.self, from: data) else {
            return nil
        }
        return (manifest, iURL)
    }

    static func saveArchive(
        fromIPA sourceIPA: URL,
        mappedBundleID: String,
        originalBundleID: String,
        displayName: String,
        excludedExtensionFolders: Set<String>,
        allowDegradations: Bool
    ) throws {
        let fm = FileManager.default
        let dir = folder(forBundleID: mappedBundleID)
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)

        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        var mutableDir = dir
        try? mutableDir.setResourceValues(values)

        let destIPA = ipaURL(forBundleID: mappedBundleID)
        if fm.fileExists(atPath: destIPA.path) {
            try fm.removeItem(at: destIPA)
        }
        try fm.copyItem(at: sourceIPA, to: destIPA)

        let manifest = ArcaManagedAppArchive(
            mappedBundleID: mappedBundleID,
            originalBundleID: originalBundleID,
            displayName: displayName,
            excludedExtensionFolders: Array(excludedExtensionFolders).sorted(),
            allowDegradations: allowDegradations,
            archivedAt: Date()
        )
        let data = try JSONEncoder().encode(manifest)
        try data.write(to: manifestURL(forBundleID: mappedBundleID), options: .atomic)
    }

    static func removeArchive(forBundleID bundleID: String) {
        try? FileManager.default.removeItem(at: folder(forBundleID: bundleID))
    }

    // MARK: - Cold-Start Real Installed Apps Cache (Never Fabricated)

    // Match p06_install.rs sanitize_icon_filename. Older snapshots may carry an
    // absolute iconPath from a previous container. Codable ignores that field.
    static func cachedIcon(for bundleID: String) -> AppIconDescriptor {
        let filename = String(bundleID.unicodeScalars.map { scalar -> Character in
            let c = Character(scalar)
            return scalar.isASCII && (c.isLetter || c.isNumber || "._-".contains(c)) ? c : "_"
        }) + ".png"
        let url = ArcaP06DeviceBridge.iconCacheDirectory.appendingPathComponent(filename)
        if FileManager.default.fileExists(atPath: url.path) {
            return .iconFile(path: url.path)
        }
        return .unavailable
    }

    static func saveCachedInstalledApps(_ items: [InstalledAppItem]) {
        let records: [ArcaCachedInstalledAppRecord] = items.map { item in
            let exp: Date? = {
                if case .expirationDate(let d) = item.validitySource { return d }
                return nil
            }()
            return ArcaCachedInstalledAppRecord(
                bundleID: item.id,
                name: item.name,
                version: item.version,
                expirationDate: exp,
                teamName: item.teamName
            )
        }
        let snapshot = ArcaCachedInstalledAppsSnapshot(syncedAt: Date(), apps: records)
        let fm = FileManager.default
        try? fm.createDirectory(at: arcaSupportDir, withIntermediateDirectories: true)
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        var mutableDir = arcaSupportDir
        try? mutableDir.setResourceValues(values)
        if let data = try? JSONEncoder().encode(snapshot) {
            try? data.write(to: installedCacheURL, options: .atomic)
        }
    }

    static func loadCachedInstalledApps() -> ArcaCachedInstalledAppsSnapshot? {
        guard let data = try? Data(contentsOf: installedCacheURL),
              let snap = try? JSONDecoder().decode(ArcaCachedInstalledAppsSnapshot.self, from: data) else {
            return nil
        }
        return snap
    }

    static func clearCachedInstalledApps() {
        try? FileManager.default.removeItem(at: installedCacheURL)
    }

    // MARK: - Cold-Start Real Developer Resources Cache (App IDs & Certificates, Never Fabricated)

    static func saveCachedDevResources(
        adsidHash: String,
        quota: AppIDQuotaSnapshot,
        certificates: [CertificateSummary]
    ) {
        let snap = ArcaCachedDevResourcesSnapshot(
            adsidHash: adsidHash,
            syncedAt: Date(),
            used: quota.used,
            limit: quota.limit,
            appIDs: quota.records.map {
                ArcaCachedAppIDEntry(id: $0.id, name: $0.name, identifier: $0.identifier, expirationDate: $0.expirationDate)
            },
            certs: certificates.map {
                ArcaCachedCertEntry(name: $0.name, expirationDate: $0.expirationDate, hasLocalPrivateKey: $0.hasLocalPrivateKey)
            }
        )
        let fm = FileManager.default
        try? fm.createDirectory(at: arcaSupportDir, withIntermediateDirectories: true)
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        var mutableDir = arcaSupportDir
        try? mutableDir.setResourceValues(values)
        if let data = try? JSONEncoder().encode(snap) {
            try? data.write(to: devResourcesCacheURL, options: .atomic)
        }
    }

    static func loadCachedDevResources(adsidHash: String) -> (quota: AppIDQuotaSnapshot, certificates: [CertificateSummary])? {
        guard let data = try? Data(contentsOf: devResourcesCacheURL),
              let snap = try? JSONDecoder().decode(ArcaCachedDevResourcesSnapshot.self, from: data),
              snap.adsidHash == adsidHash else {
            return nil
        }
        let records = snap.appIDs.map {
            AppIDRecord(id: $0.id, name: $0.name, identifier: $0.identifier, expirationDate: $0.expirationDate)
        }
        let quota = AppIDQuotaSnapshot(used: snap.used, limit: snap.limit, records: records)
        let certs = snap.certs.map {
            CertificateSummary(name: $0.name, expirationDate: $0.expirationDate, hasLocalPrivateKey: $0.hasLocalPrivateKey)
        }
        return (quota, certs)
    }

    static func clearCachedDevResources() {
        try? FileManager.default.removeItem(at: devResourcesCacheURL)
    }
}
#endif
