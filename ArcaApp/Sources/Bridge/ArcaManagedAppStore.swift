#if ARCA_REAL_ENGINE
import CryptoKit
import Foundation

/// Local archive of Arca-installed IPA sources (`Application Support/Arca/ManagedApps/`).
/// Required for genuine 7-day in-place full-resign renewal because iOS sandboxes `/var/containers/Bundle`.
/// Marks all archived folders `isExcludedFromBackup = true` so iCloud backup is never bloated.
struct ArcaManagedAppArchive: Codable, Equatable, Sendable {
    let mappedBundleID: String
    let originalBundleID: String
    let displayName: String
    let excludedExtensionFolders: [String]
    let allowDegradations: Bool
    let archivedAt: Date
    var generation: UUID?
    var sha256: String?
}

/// Sidecar signing receipt (`receipt.v2.json`) stored beside `manifest.json` without breaking `1317a40` v1 compatibility.
/// Records provenance, Team/Prefix, installed version/build, and signing leaf certificate SHA-256
/// to prevent silent version downgrades or cross-account overwrites.
struct ArcaSigningReceiptV2: Codable, Equatable, Sendable {
    let schemaVersion: Int
    let mappedBundleID: String
    let teamID: String
    let appIDPrefix: String
    let accountFingerprint: String
    let leafCertSHA256: String
    let installedVersion: String
    let installedBuild: String
    let archiveSHA256: String?
    let signedAt: Date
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

    private static let archiveLock = NSLock()

    private static func folder(forBundleID bundleID: String) -> URL {
        let safe = bundleID.map { ch -> Character in
            (ch.isASCII && (ch.isLetter || ch.isNumber || ch == "." || ch == "-" || ch == "_")) ? ch : "_"
        }
        let name = String(safe)
        let sanitized = ["", ".", ".."].contains(name) ? "_invalid" : name
        return rootDir.appendingPathComponent(sanitized, isDirectory: true)
    }

    static func sha256Hex(of url: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var hasher = SHA256()
        while let chunk = try handle.read(upToCount: 1_048_576), !chunk.isEmpty {
            hasher.update(data: chunk)
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    private static func manifestURL(forBundleID bundleID: String) -> URL {
        folder(forBundleID: bundleID).appendingPathComponent("manifest.json")
    }

    private static func receiptURL(forBundleID bundleID: String) -> URL {
        folder(forBundleID: bundleID).appendingPathComponent("receipt.v2.json")
    }

    private static func loadArchiveUnlocked(forBundleID bundleID: String) -> (manifest: ArcaManagedAppArchive, ipaURL: URL)? {
        let mURL = manifestURL(forBundleID: bundleID)
        guard let data = try? Data(contentsOf: mURL),
              let manifest = try? JSONDecoder().decode(ArcaManagedAppArchive.self, from: data),
              manifest.mappedBundleID == bundleID else {
            return nil
        }
        let filename = manifest.generation.map { "\($0.uuidString).ipa" } ?? "source.ipa"
        let iURL = folder(forBundleID: bundleID).appendingPathComponent(filename)
        guard FileManager.default.fileExists(atPath: iURL.path) else {
            return nil
        }
        return (manifest, iURL)
    }

    static func hasArchive(forBundleID bundleID: String) -> Bool {
        archiveLock.lock()
        defer { archiveLock.unlock() }
        return loadArchiveUnlocked(forBundleID: bundleID) != nil
    }

    static func loadArchive(forBundleID bundleID: String) -> (manifest: ArcaManagedAppArchive, ipaURL: URL)? {
        archiveLock.lock()
        defer { archiveLock.unlock() }
        return loadArchiveUnlocked(forBundleID: bundleID)
    }

    /// Verifies that the archived IPA still exists and matches its recorded SHA-256 digest (when present).
    static func verifyArchiveIntegrity(
        archive: (manifest: ArcaManagedAppArchive, ipaURL: URL)
    ) throws -> String {
        let actual = try sha256Hex(of: archive.ipaURL)
        if let expected = archive.manifest.sha256, !expected.isEmpty, expected != actual {
            throw Issue(L("Local renewal IPA archive failed integrity verification. Please re-import the original IPA."))
        }
        return actual
    }

    static func saveReceipt(_ receipt: ArcaSigningReceiptV2) {
        archiveLock.lock()
        defer { archiveLock.unlock() }
        let fm = FileManager.default
        let dir = folder(forBundleID: receipt.mappedBundleID)
        try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        var mutableDir = dir
        try? mutableDir.setResourceValues(values)
        if let data = try? JSONEncoder().encode(receipt) {
            try? data.write(to: receiptURL(forBundleID: receipt.mappedBundleID), options: [.atomic, .completeFileProtectionUnlessOpen])
        }
    }

    static func loadReceipt(forBundleID bundleID: String) -> ArcaSigningReceiptV2? {
        archiveLock.lock()
        defer { archiveLock.unlock() }
        guard let data = try? Data(contentsOf: receiptURL(forBundleID: bundleID)),
              let receipt = try? JSONDecoder().decode(ArcaSigningReceiptV2.self, from: data),
              receipt.mappedBundleID == bundleID else {
            return nil
        }
        return receipt
    }

    /// Atomically publishes a new IPA archive generation with free-space preflight check:
    /// copies to `<generation>.ipa`, verifies streaming SHA-256 matches the source,
    /// atomically swaps `manifest.json`, and ONLY THEN deletes the previous IPA generation.
    static func saveArchive(
        fromIPA sourceIPA: URL,
        mappedBundleID: String,
        originalBundleID: String,
        displayName: String,
        excludedExtensionFolders: Set<String>,
        allowDegradations: Bool
    ) throws {
        archiveLock.lock()
        defer { archiveLock.unlock() }

        let fm = FileManager.default
        let dir = folder(forBundleID: mappedBundleID)
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)

        if let attrs = try? fm.attributesOfItem(atPath: sourceIPA.path),
           let fileSize = attrs[.size] as? UInt64,
           let fsAttrs = try? fm.attributesOfFileSystem(forPath: dir.path),
           let freeBytes = fsAttrs[.systemFreeSize] as? UInt64 {
            let required = fileSize.saturatingMultiply(2).saturatingAdd(50 * 1024 * 1024)
            if freeBytes < required {
                throw Issue(L("Not enough free storage on this iPhone to save the renewal IPA archive."))
            }
        }

        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        var mutableDir = dir
        try? mutableDir.setResourceValues(values)

        let sourceDigest = try sha256Hex(of: sourceIPA)
        let previous = loadArchiveUnlocked(forBundleID: mappedBundleID)
        let generation = UUID()
        let destIPA = dir.appendingPathComponent("\(generation.uuidString).ipa")

        var published = false
        defer {
            if !published {
                try? fm.removeItem(at: destIPA)
            }
        }

        try fm.copyItem(at: sourceIPA, to: destIPA)
        let copiedDigest = try sha256Hex(of: destIPA)
        guard copiedDigest == sourceDigest else {
            throw Issue(L("Archive integrity check failed after copy. Please keep the original IPA."))
        }

        let manifest = ArcaManagedAppArchive(
            mappedBundleID: mappedBundleID,
            originalBundleID: originalBundleID,
            displayName: displayName,
            excludedExtensionFolders: Array(excludedExtensionFolders).sorted(),
            allowDegradations: allowDegradations,
            archivedAt: Date(),
            generation: generation,
            sha256: copiedDigest
        )
        let data = try JSONEncoder().encode(manifest)
        try data.write(to: manifestURL(forBundleID: mappedBundleID), options: [.atomic, .completeFileProtectionUnlessOpen])
        published = true

        if let previous, previous.ipaURL != destIPA {
            try? fm.removeItem(at: previous.ipaURL)
        }
    }

    static func removeArchive(forBundleID bundleID: String) {
        archiveLock.lock()
        defer { archiveLock.unlock() }
        let dir = folder(forBundleID: bundleID)
        if let existing = loadArchiveUnlocked(forBundleID: bundleID), existing.manifest.mappedBundleID != bundleID {
            return
        }
        try? FileManager.default.removeItem(at: dir)
    }

    static func removeCachedIcon(for bundleID: String) {
        let base = sanitizedIconBase(for: bundleID)
        let png = ArcaP06DeviceBridge.iconCacheDirectory.appendingPathComponent("\(base).png")
        let ver = ArcaP06DeviceBridge.iconCacheDirectory.appendingPathComponent("\(base).ver")
        try? FileManager.default.removeItem(at: png)
        try? FileManager.default.removeItem(at: ver)
    }

    private static func sanitizedIconBase(for bundleID: String) -> String {
        String(bundleID.unicodeScalars.map { scalar -> Character in
            let c = Character(scalar)
            return scalar.isASCII && (c.isLetter || c.isNumber || "._-".contains(c)) ? c : "_"
        })
    }

    // MARK: - Cold-Start Real Installed Apps Cache (Never Fabricated)

    static func cachedIcon(for bundleID: String) -> AppIconDescriptor {
        let url = ArcaP06DeviceBridge.iconCacheDirectory.appendingPathComponent(sanitizedIconBase(for: bundleID) + ".png")
        if FileManager.default.fileExists(atPath: url.path) {
            return .iconFile(path: url.path)
        }
        return .unavailable
    }

    static func saveCachedInstalledApps(_ items: [InstalledAppItem]) {
        archiveLock.lock()
        defer { archiveLock.unlock() }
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
            try? data.write(to: installedCacheURL, options: [.atomic, .completeFileProtectionUnlessOpen])
        }
    }

    static func loadCachedInstalledApps() -> ArcaCachedInstalledAppsSnapshot? {
        archiveLock.lock()
        defer { archiveLock.unlock() }
        guard let data = try? Data(contentsOf: installedCacheURL),
              let snap = try? JSONDecoder().decode(ArcaCachedInstalledAppsSnapshot.self, from: data) else {
            return nil
        }
        return snap
    }

    static func clearCachedInstalledApps() {
        archiveLock.lock()
        defer { archiveLock.unlock() }
        try? FileManager.default.removeItem(at: installedCacheURL)
    }

    // MARK: - Cold-Start Real Developer Resources Cache (App IDs & Certificates, Never Fabricated)

    static func saveCachedDevResources(
        adsidHash: String,
        quota: AppIDQuotaSnapshot,
        certificates: [CertificateSummary]
    ) {
        archiveLock.lock()
        defer { archiveLock.unlock() }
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
            try? data.write(to: devResourcesCacheURL, options: [.atomic, .completeFileProtectionUnlessOpen])
        }
    }

    static func loadCachedDevResources(adsidHash: String) -> (quota: AppIDQuotaSnapshot, certificates: [CertificateSummary])? {
        archiveLock.lock()
        defer { archiveLock.unlock() }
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
        archiveLock.lock()
        defer { archiveLock.unlock() }
        try? FileManager.default.removeItem(at: devResourcesCacheURL)
    }
}

private extension UInt64 {
    func saturatingMultiply(_ rhs: UInt64) -> UInt64 {
        let (val, overflow) = multipliedReportingOverflow(by: rhs)
        return overflow ? UInt64.max : val
    }

    func saturatingAdd(_ rhs: UInt64) -> UInt64 {
        let (val, overflow) = addingReportingOverflow(rhs)
        return overflow ? UInt64.max : val
    }
}
#endif
