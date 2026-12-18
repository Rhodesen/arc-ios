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

enum ArcaManagedAppStore {
    private static var rootDir: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
        return base.appendingPathComponent("Arca/ManagedApps", isDirectory: true)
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
}
#endif
