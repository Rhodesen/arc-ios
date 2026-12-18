#if ARCA_REAL_ENGINE
import Foundation

/// Non-invasive IPA compatibility preprocessor layered cleanly OUTSIDE frozen `Research/SigningLab/`.
/// - Automatically strips embedded `Watch/*.app` companion bundles (which otherwise trigger "nested app unsupported").
/// - Removes `UISupportedDevices` restrictions so store-decrypted IPAs install across iPhone models.
/// - Optionally applies custom display name, bundle ID suffix (for side-by-side installs), and `UIFileSharingEnabled`.
/// - Zero-copy passthrough when no modifications are required.
enum ArcaIPAPreprocessor {

    struct Output {
        let ipaURL: URL
        let didModify: Bool
        let strippedWatchApp: Bool
        let removedSupportedDevices: Bool
        let summaryNotes: [String]
    }

    static func sanitizeBundleIDSuffix(_ raw: String?) -> String? {
        guard let raw else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let filtered = String(trimmed.unicodeScalars.filter { scalar in
            guard scalar.isASCII else { return false }
            let ch = Character(scalar)
            return ch.isLetter || ch.isNumber || ch == "-"
        })
        let clean = filtered.trimmingCharacters(in: CharacterSet(charactersIn: "-"))
        guard !clean.isEmpty else { return nil }
        return String(clean.prefix(24))
    }

    static func process(
        originalIPA: URL,
        workDir: URL,
        options: ArcaSigningCustomization
    ) throws -> Output {
        let fm = FileManager.default
        let stageDir = workDir.appendingPathComponent("preprocess-\(UUID().uuidString.prefix(8))", isDirectory: true)
        defer { try? fm.removeItem(at: stageDir) }
        try fm.createDirectory(at: stageDir, withIntermediateDirectories: true)

        guard p5_unpack(originalIPA.path, stageDir.path) == 1 else {
            throw Issue(L("The IPA archive is corrupted, unsafe, or exceeds size limits."))
        }

        let payloadDir = stageDir.appendingPathComponent("Payload", isDirectory: true)
        let payloadEntries = try fm.contentsOfDirectory(
            at: payloadDir,
            includingPropertiesForKeys: nil,
            options: [.skipsHiddenFiles]
        )
        guard payloadEntries.count == 1,
              let mainApp = payloadEntries.first,
              mainApp.pathExtension == "app" else {
            // Let frozen Package.init emit its canonical validation error.
            return Output(ipaURL: originalIPA, didModify: false, strippedWatchApp: false, removedSupportedDevices: false, summaryNotes: [])
        }

        var didModify = false
        var strippedWatchApp = false
        var removedSupportedDevices = false
        var notes: [String] = []

        // 1. Strip Watch/*.app companion bundles (solves App Store decrypted IPAs rejected for nested apps)
        if options.stripWatchApp {
            let watchDir = mainApp.appendingPathComponent("Watch", isDirectory: true)
            if fm.fileExists(atPath: watchDir.path) {
                try fm.removeItem(at: watchDir)
                pruneSCInfoManifest(appDir: mainApp, removedPrefix: "Watch/")
                didModify = true
                strippedWatchApp = true
                notes.append(L("Stripped Watch companion app"))
            }
        }

        // 2. Load main Info.plist for compatibility & user customization edits
        let mainInfoURL = mainApp.appendingPathComponent("Info.plist")
        let mainInfoData = try Data(contentsOf: mainInfoURL)
        var plistFormat = PropertyListSerialization.PropertyListFormat.xml
        guard var mainInfo = try PropertyListSerialization.propertyList(
            from: mainInfoData,
            options: .mutableContainersAndLeaves,
            format: &plistFormat
        ) as? [String: Any] else {
            return Output(ipaURL: originalIPA, didModify: didModify, strippedWatchApp: strippedWatchApp, removedSupportedDevices: false, summaryNotes: notes)
        }

        var mainInfoChanged = false

        if options.removeSupportedDevices, mainInfo["UISupportedDevices"] != nil {
            mainInfo.removeValue(forKey: "UISupportedDevices")
            mainInfoChanged = true
            removedSupportedDevices = true
            notes.append(L("Removed UISupportedDevices restriction"))
        }

        if let customName = options.customDisplayName?.trimmingCharacters(in: .whitespacesAndNewlines),
           !customName.isEmpty {
            let clipped = String(customName.prefix(64))
            mainInfo["CFBundleDisplayName"] = clipped
            mainInfo["CFBundleName"] = clipped
            mainInfoChanged = true
            notes.append(L("Display name: %@", clipped))
        }

        if options.enableFileSharing {
            mainInfo["UIFileSharingEnabled"] = true
            mainInfo["LSSupportsOpeningDocumentsInPlace"] = true
            mainInfoChanged = true
            notes.append(L("Files app sharing enabled"))
        }

        if let suffix = sanitizeBundleIDSuffix(options.bundleIDSuffix),
           let origRootID = mainInfo["CFBundleIdentifier"] as? String,
           !origRootID.isEmpty {
            let newRootID = "\(origRootID).\(suffix)"
            mainInfo["CFBundleIdentifier"] = newRootID
            mainInfoChanged = true
            notes.append(L("Bundle ID suffix: .%@", suffix))

            // Keep all embedded appex bundle identifiers strictly prefixed by the new root bundle ID.
            for extContainerName in ["PlugIns", "Extensions"] {
                let containerURL = mainApp.appendingPathComponent(extContainerName, isDirectory: true)
                guard let extDirs = try? fm.contentsOfDirectory(at: containerURL, includingPropertiesForKeys: nil) else { continue }
                for extDir in extDirs where extDir.pathExtension == "appex" {
                    let extInfoURL = extDir.appendingPathComponent("Info.plist")
                    guard let extData = try? Data(contentsOf: extInfoURL),
                          var extInfo = (try? PropertyListSerialization.propertyList(from: extData, options: [], format: nil)) as? [String: Any],
                          let extID = extInfo["CFBundleIdentifier"] as? String else { continue }

                    var updatedExtID: String?
                    if extID.hasPrefix(origRootID + ".") {
                        let tail = extID.dropFirst(origRootID.count + 1)
                        updatedExtID = "\(newRootID).\(tail)"
                    } else if extID == origRootID {
                        updatedExtID = newRootID
                    }
                    if let updatedExtID {
                        extInfo["CFBundleIdentifier"] = updatedExtID
                        if extInfo["WKCompanionAppBundleIdentifier"] != nil {
                            extInfo["WKCompanionAppBundleIdentifier"] = newRootID
                        }
                        let encodedExt = try PropertyListSerialization.data(fromPropertyList: extInfo, format: .xml, options: 0)
                        try encodedExt.write(to: extInfoURL, options: .atomic)
                    }
                }
            }
        }

        if mainInfoChanged {
            let encodedMain = try PropertyListSerialization.data(fromPropertyList: mainInfo, format: .xml, options: 0)
            try encodedMain.write(to: mainInfoURL, options: .atomic)
            didModify = true
        }

        guard didModify else {
            return Output(
                ipaURL: originalIPA,
                didModify: false,
                strippedWatchApp: false,
                removedSupportedDevices: false,
                summaryNotes: []
            )
        }

        // Fast zero-compression repack into preprocessed.ipa so frozen Package.init & zsign consume it cleanly.
        let outputIPA = workDir.appendingPathComponent("preprocessed-\(UUID().uuidString.prefix(8)).ipa")
        guard p5_pack_verified(stageDir.path, outputIPA.path, 0) == 1 else {
            try? fm.removeItem(at: outputIPA)
            throw Issue(L("Failed to repack preprocessed IPA."))
        }

        return Output(
            ipaURL: outputIPA,
            didModify: true,
            strippedWatchApp: strippedWatchApp,
            removedSupportedDevices: removedSupportedDevices,
            summaryNotes: notes
        )
    }

    private static func pruneSCInfoManifest(appDir: URL, removedPrefix: String) {
        let manifestURL = appDir.appendingPathComponent("SC_Info/Manifest.plist")
        guard let data = try? Data(contentsOf: manifestURL),
              var plist = (try? PropertyListSerialization.propertyList(from: data, options: [], format: nil)) as? [String: Any],
              let sinfPaths = plist["SinfPaths"] as? [String] else {
            return
        }
        let filtered = sinfPaths.filter { !$0.contains(removedPrefix) }
        guard filtered.count != sinfPaths.count else { return }
        plist["SinfPaths"] = filtered
        if let updated = try? PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0) {
            try? updated.write(to: manifestURL, options: .atomic)
        }
    }
}
#endif
