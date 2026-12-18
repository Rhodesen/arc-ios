#if ARCA_REAL_ENGINE
import CryptoKit
import Foundation
import Security

// MARK: - Arca Self-Signing Inspector & IPA-less Self-Repackager
// Equivalent to SideStore's "Resign SideStore" safety mechanism:
// Because iOS grants every app read-only access to its own `Bundle.main.bundleURL`,
// Arca can:
//   1. Inspect its own `embedded.mobileprovision` and Mach-O CMS signing leaf certificate directly;
//   2. Detect when Arca.app was installed with a different/expired/rotated certificate (e.g. from PC);
//   3. Repackage `Bundle.main.bundleURL` into a verified `.ipa` so Arca can ALWAYS resign itself
//      without requiring the user to manually import `Arca.ipa`.

enum ArcaSelfResignReason: Equatable, Sendable {
    case embeddedProfileExpired
    case signingCertMismatch
    case signingCertMissingPrivateKey
    case expiringSoon(daysRemaining: Int)

    var localizedReason: String {
        switch self {
        case .embeddedProfileExpired:
            return L("Arca's embedded provisioning profile has expired.")
        case .signingCertMismatch:
            return L("The signing certificate used to install Arca does not match your current active signing certificate.")
        case .signingCertMissingPrivateKey:
            return L("This iPhone does not hold the private key for the certificate that originally installed Arca.")
        case .expiringSoon(let days):
            return L("Arca's own provisioning profile expires in %lld day(s).", days)
        }
    }
}

struct ArcaSelfSigningSnapshot: Equatable, Sendable {
    let bundleID: String
    let teamID: String?
    let appIDPrefix: String?
    let embeddedExpirationDate: Date?
    let embeddedCertFingerprints: Set<Data>
    let liveBinaryLeafCertSHA256: Data?
    let needsResignReason: ArcaSelfResignReason?
}

enum ArcaSelfResignInspector {

    /// Inspects the running `Arca.app` bundle against the local signing vault.
    static func inspectSelf(
        vault: Vault,
        activeTeamID: String?,
        now: Date = Date()
    ) -> ArcaSelfSigningSnapshot {
        let bundleID = Bundle.main.bundleIdentifier ?? "com.arca.app"
        let liveLeaf = extractOwnExecutableLeafCertSHA256()

        var teamID: String? = nil
        var appIDPrefix: String? = nil
        var embeddedExp: Date? = nil
        var embeddedHashes = Set<Data>()

        if let profURL = Bundle.main.url(forResource: "embedded", withExtension: "mobileprovision"),
           let raw = try? Data(contentsOf: profURL),
           let meta = ArcaP06DeviceBridge.parseProfileMetadata(raw) {
            teamID = meta.teamID
            appIDPrefix = meta.appIDPrefix
            embeddedExp = meta.expirationDate
            embeddedHashes = meta.certFingerprints
        }

        // Load locally held active leaf certificate + matching private key from SigningVault
        var localCertSHA256: Data? = nil
        if let effectiveTeam = activeTeamID ?? teamID, !effectiveTeam.isEmpty {
            if let key = try? vault.read(effectiveTeam + ".key"),
               let cert = try? vault.read(effectiveTeam + ".leaf"),
               !key.isEmpty, !cert.isEmpty,
               validLeaf(key, cert) {
                localCertSHA256 = Data(SHA256.hash(data: cert))
            }
        }

        var reason: ArcaSelfResignReason? = nil
        if let exp = embeddedExp, exp <= now {
            reason = .embeddedProfileExpired
        } else if let activeTeamID, !activeTeamID.isEmpty,
                  let teamID, !teamID.isEmpty,
                  activeTeamID != teamID {
            reason = .signingCertMismatch
        } else if let liveLeaf {
            if let localCertSHA256, localCertSHA256 != liveLeaf {
                reason = .signingCertMismatch
            } else if localCertSHA256 == nil, let activeTeamID, !activeTeamID.isEmpty {
                reason = .signingCertMissingPrivateKey
            }
        } else if let localCertSHA256, !embeddedHashes.isEmpty, !embeddedHashes.contains(localCertSHA256) {
            reason = .signingCertMismatch
        }

        if reason == nil, let exp = embeddedExp {
            let days = Calendar.current.dateComponents([.day], from: now, to: exp).day ?? 99
            if days <= 1 {
                reason = .expiringSoon(daysRemaining: max(0, days))
            }
        }

        return ArcaSelfSigningSnapshot(
            bundleID: bundleID,
            teamID: teamID,
            appIDPrefix: appIDPrefix,
            embeddedExpirationDate: embeddedExp,
            embeddedCertFingerprints: embeddedHashes,
            liveBinaryLeafCertSHA256: liveLeaf,
            needsResignReason: reason
        )
    }

    /// Packages the currently running `Bundle.main.bundleURL` (`Arca.app`) into a clean temporary `.ipa`
    /// so Arca can resign and reinstall itself without requiring a pre-imported `Arca.ipa` archive.
    static func packageSelfAppAsIPA(workDir: URL) throws -> URL {
        let fm = FileManager.default
        let appURL = Bundle.main.bundleURL
        guard fm.fileExists(atPath: appURL.path) else {
            throw Issue(L("Unable to locate Arca's own app bundle for self-resigning."))
        }

        let stageRoot = workDir.appendingPathComponent("SelfStage", isDirectory: true)
        let payloadDir = stageRoot.appendingPathComponent("Payload", isDirectory: true)
        let destApp = payloadDir.appendingPathComponent(appURL.lastPathComponent, isDirectory: true)
        try? fm.removeItem(at: stageRoot)
        try fm.createDirectory(at: payloadDir, withIntermediateDirectories: true)

        try copyBundleExcludingSignatures(from: appURL, to: destApp)

        let outIPA = workDir.appendingPathComponent("Arca-Self.ipa")
        try? fm.removeItem(at: outIPA)
        let ok = stageRoot.path.withCString { rootPtr in
            outIPA.path.withCString { outPtr in
                p5_pack_verified(rootPtr, outPtr, 1)
            }
        }
        guard ok != 0, fm.fileExists(atPath: outIPA.path) else {
            throw Issue(L("Failed to package Arca for self-resigning."))
        }
        return outIPA
    }

    private static func copyBundleExcludingSignatures(from srcDir: URL, to dstDir: URL) throws {
        let fm = FileManager.default
        try fm.createDirectory(at: dstDir, withIntermediateDirectories: true)
        let items = try fm.contentsOfDirectory(at: srcDir, includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey], options: [])
        for item in items {
            let name = item.lastPathComponent
            if name == "_CodeSignature" || name == "embedded.mobileprovision" || name == "SC_Info" {
                continue
            }
            let vals = try item.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
            if vals.isSymbolicLink == true {
                continue
            }
            let target = dstDir.appendingPathComponent(name)
            if vals.isDirectory == true {
                try copyBundleExcludingSignatures(from: item, to: target)
            } else {
                try fm.copyItem(at: item, to: target)
            }
        }
    }

    /// Reads the running app's own Mach-O `LC_CODE_SIGNATURE` CMS blob and extracts the leaf
    /// certificate SHA-256 directly from disk (cryptographic live binary identity for Arca itself).
    static func extractOwnExecutableLeafCertSHA256() -> Data? {
        guard let execURL = Bundle.main.executableURL,
              let data = try? Data(contentsOf: execURL, options: .mappedIfSafe),
              data.count >= 32 else {
            return nil
        }
        guard let sigRange = findCodeSignatureRange(in: data),
              sigRange.upperBound <= data.count else {
            return nil
        }
        let sigBlob = data.subdata(in: sigRange)
        guard let cmsData = extractCMSSlot(fromSuperBlob: sigBlob) else {
            return nil
        }
        return extractLeafCertSHA256(fromCMS: cmsData)
    }

    private static func readUInt32LE(_ data: Data, at offset: Int) -> UInt32? {
        guard offset >= 0, offset + 4 <= data.count else { return nil }
        let base = data.startIndex + offset
        let b0 = UInt32(data[base])
        let b1 = UInt32(data[base + 1]) << 8
        let b2 = UInt32(data[base + 2]) << 16
        let b3 = UInt32(data[base + 3]) << 24
        return b0 | b1 | b2 | b3
    }

    private static func readUInt32BE(_ data: Data, at offset: Int) -> UInt32? {
        guard offset >= 0, offset + 4 <= data.count else { return nil }
        let base = data.startIndex + offset
        let b0 = UInt32(data[base]) << 24
        let b1 = UInt32(data[base + 1]) << 16
        let b2 = UInt32(data[base + 2]) << 8
        let b3 = UInt32(data[base + 3])
        return b0 | b1 | b2 | b3
    }

    private static func findCodeSignatureRange(in data: Data) -> Range<Int>? {
        guard let magic = readUInt32LE(data, at: 0), magic == 0xfeedfacf else { return nil }
        guard let ncmds = readUInt32LE(data, at: 16), ncmds <= 4096 else { return nil }
        var offset = 32 // sizeof(mach_header_64)
        for _ in 0..<ncmds {
            guard let cmd = readUInt32LE(data, at: offset),
                  let cmdsize = readUInt32LE(data, at: offset + 4),
                  cmdsize >= 8,
                  offset + Int(cmdsize) <= data.count else {
                return nil
            }
            if cmd == 0x1d /* LC_CODE_SIGNATURE */ && cmdsize >= 16 {
                guard let dataoff = readUInt32LE(data, at: offset + 8),
                      let datasize = readUInt32LE(data, at: offset + 12),
                      datasize > 12 else {
                    return nil
                }
                let start = Int(dataoff)
                let end = start + Int(datasize)
                if start >= 0 && end <= data.count {
                    return start..<end
                }
                return nil
            }
            offset += Int(cmdsize)
        }
        return nil
    }

    private static func extractCMSSlot(fromSuperBlob blob: Data) -> Data? {
        guard let magic = readUInt32BE(blob, at: 0), magic == 0xfade0cc0,
              let count = readUInt32BE(blob, at: 8), count <= 32 else {
            return nil
        }
        for i in 0..<Int(count) {
            let entryOff = 12 + i * 8
            guard let slotType = readUInt32BE(blob, at: entryOff),
                  let slotOff = readUInt32BE(blob, at: entryOff + 4) else {
                return nil
            }
            if slotType == 0x10000 /* CSSLOT_SIGNATURESLOT */ {
                let start = Int(slotOff)
                guard let bMagic = readUInt32BE(blob, at: start), bMagic == 0xfade0b01,
                      let bLen = readUInt32BE(blob, at: start + 4),
                      bLen > 8, start + Int(bLen) <= blob.count else {
                    return nil
                }
                return blob.subdata(in: (start + 8)..<(start + Int(bLen)))
            }
        }
        return nil
    }

    /// Scans DER-encoded X.509 certificates embedded inside the CMS SignedData blob and returns
    /// the leaf signing certificate's SHA-256 (first certificate whose summary is not an Apple CA).
    private static func extractLeafCertSHA256(fromCMS cms: Data) -> Data? {
        let bytes = [UInt8](cms)
        var i = 0
        var fallbackCert: Data? = nil
        while i + 4 < bytes.count {
            // X.509 Certificate starts with SEQUENCE (0x30 0x82 len_hi len_lo) followed by TBSCertificate SEQUENCE (0x30 0x82)
            if bytes[i] == 0x30 && bytes[i + 1] == 0x82 {
                let totalLen = 4 + (Int(bytes[i + 2]) << 8 | Int(bytes[i + 3]))
                if totalLen > 200 && i + totalLen <= bytes.count && i + 6 < bytes.count && bytes[i + 4] == 0x30 && bytes[i + 5] == 0x82 {
                    let cand = Data(bytes[i..<(i + totalLen)])
                    if let secCert = SecCertificateCreateWithData(nil, cand as CFData) {
                        let summary = (SecCertificateCopySubjectSummary(secCert) as String?) ?? ""
                        let lower = summary.lowercased()
                        let isCA = lower.contains("apple root") || lower.contains("certification authority")
                        let digest = Data(SHA256.hash(data: cand))
                        if !isCA {
                            return digest
                        }
                        if fallbackCert == nil {
                            fallbackCert = digest
                        }
                        i += totalLen
                        continue
                    }
                }
            }
            i += 1
        }
        return fallbackCert
    }
}
#endif
