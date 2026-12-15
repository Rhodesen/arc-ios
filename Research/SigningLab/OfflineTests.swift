import Foundation

func rejects(_ operation: () throws -> Void) throws {
    do { try operation() } catch { return }
    throw Issue("Negative test accepted")
}

func testDeviceIdentityResolution() throws {
    let uModern = "00008110-001A2B3C4D5E6F78"
    let uModernLower = "00008110-001a2b3c4d5e6f78"
    let uModern2 = "00008110-001A2B3C4D5E6F79"
    let uLegacy = "0123456789abcdef0123456789ABCDEF01234567"

    // 1. Strict UDID format check: never confuse ECID, serial, UUID/pairing ID with UDID
    precondition(DeviceUDID.isValid(uModern))
    precondition(DeviceUDID.isValid(uModernLower))
    precondition(DeviceUDID.isValid(uLegacy))
    for bad in [
        "", " ", "12345678-1234-1234-1234-1234567890AB", // UUID / pairing ID
        "0x001A2B3C4D5E6F78", "001A2B3C4D5E6F78", "1234567890123456", // ECID forms
        "F2LZN123ABCD", // Serial number
        " 00008110-001A2B3C4D5E6F78", "00008110-001A2B3C4D5E6F7G"
    ] {
        precondition(!DeviceUDID.isValid(bad), "Should reject non-UDID: \(bad)")
    }

    // 2. Host profile inspection: single, multiple, no device list, missing, invalid
    let singleProfile = HostProfileDevices.inspect(profileDict: ["ProvisionedDevices": [uModern]])
    let multiProfile = HostProfileDevices.inspect(profileDict: ["ProvisionedDevices": [uModern, uModern2]])
    let noDevicesProfile = HostProfileDevices.inspect(profileDict: ["ProvisionsAllDevices": true])
    let emptyDevicesProfile = HostProfileDevices.inspect(profileDict: ["ProvisionedDevices": [String]()])
    let missingProfile = HostProfileDevices.inspect(profileDict: nil)
    let invalidProfile = HostProfileDevices.inspect(profileDict: ["ProvisionedDevices": ["F2LZN123ABCD"]])
    precondition(singleProfile == .single(uModern))
    precondition(multiProfile == .multiple([uModern, uModern2]))
    precondition(noDevicesProfile == .noDeviceList)
    precondition(emptyDevicesProfile == .noDeviceList)
    precondition(missingProfile == .missing)
    precondition(invalidProfile == .invalid("F2LZN123ABCD"))

    // 3. Trusted D13 UDID succeeds across single, multi, no-device-list, and missing profiles
    let r1 = try DeviceIdentityResolver.resolve(trusted: .resolved(uModernLower), hostProfile: singleProfile)
    precondition(r1 == ResolvedDevice(udid: uModernLower, source: .trustedService))
    let r2 = try DeviceIdentityResolver.resolve(trusted: .resolved(uModern2), hostProfile: multiProfile)
    precondition(r2 == ResolvedDevice(udid: uModern2, source: .trustedService))
    let r3 = try DeviceIdentityResolver.resolve(trusted: .resolved(uLegacy), hostProfile: noDevicesProfile)
    precondition(r3 == ResolvedDevice(udid: uLegacy, source: .trustedService))
    let r4 = try DeviceIdentityResolver.resolve(trusted: .resolved(uModern), hostProfile: missingProfile)
    precondition(r4 == ResolvedDevice(udid: uModern, source: .trustedService))

    // 4. Mismatch between trusted UDID and host profile must stop safely (wrong peer protection)
    try rejects { _ = try DeviceIdentityResolver.resolve(trusted: .resolved(uModern2), hostProfile: singleProfile) }
    try rejects { _ = try DeviceIdentityResolver.resolve(trusted: .resolved(uLegacy), hostProfile: multiProfile) }

    // 5. Invalid trusted identifier (ECID/serial/UUID) must always be rejected even on single-device profile
    for bad in ["12345678-1234-1234-1234-1234567890AB", "001A2B3C4D5E6F78", "F2LZN123ABCD"] {
        try rejects { _ = try DeviceIdentityResolver.resolve(trusted: .resolved(bad), hostProfile: singleProfile) }
        try rejects { _ = try DeviceIdentityResolver.resolve(trusted: .resolved(bad), hostProfile: noDevicesProfile) }
    }

    // 6. When D13 is unavailable/unpaired: single-device profile works; multi/no-list/missing/invalid MUST STOP safely
    let f1 = try DeviceIdentityResolver.resolve(trusted: .noPairingRecord, hostProfile: singleProfile)
    precondition(f1 == ResolvedDevice(udid: uModern, source: .singleDeviceHostProfile))
    let f2 = try DeviceIdentityResolver.resolve(trusted: .unavailable("连接被拒绝"), hostProfile: singleProfile)
    precondition(f2 == ResolvedDevice(udid: uModern, source: .singleDeviceHostProfile))
    for ambiguous in [multiProfile, noDevicesProfile, emptyDevicesProfile, missingProfile, invalidProfile] {
        try rejects { _ = try DeviceIdentityResolver.resolve(trusted: .noPairingRecord, hostProfile: ambiguous) }
        try rejects { _ = try DeviceIdentityResolver.resolve(trusted: .unavailable("超时"), hostProfile: ambiguous) }
    }

    // 7. RPEndpoint validation & D13 single-retry Bonjour policy
    precondition(RPEndpoint("10.7.0.1", "49152") != nil)
    precondition(RPEndpoint("127.0.0.1", "50000") != nil)
    precondition(RPEndpoint("100.64.0.1", "49152") != nil)
    precondition(RPEndpoint("192.168.1.2", "49152") != nil)
    precondition(RPEndpoint("172.16.0.2", "49152") != nil)
    precondition(RPEndpoint("169.254.1.1", "49152") != nil)
    precondition(RPEndpoint("192.0.2.1", "49152") == nil)
    precondition(RPEndpoint("8.8.8.8", "49152") == nil)
    precondition(RPEndpoint("10.7.0.1", "62078") == nil)
    precondition(RPEndpoint("10.7.0.1", "443") == nil)
    precondition(RPEndpoint("010.7.0.1", "49152") == nil)
    precondition(RPEndpoint.shouldRetryDiscovery(result: 9, stage: 1, manualPort: false, retried: false))
    precondition(!RPEndpoint.shouldRetryDiscovery(result: 9, stage: 1, manualPort: true, retried: false))
    precondition(!RPEndpoint.shouldRetryDiscovery(result: 9, stage: 1, manualPort: false, retried: true))
    precondition(!RPEndpoint.shouldRetryDiscovery(result: 1, stage: 3, manualPort: false, retried: false))
    precondition(!RPEndpoint.shouldRetryDiscovery(result: 11, stage: 9, manualPort: false, retried: false))
    print("Device UDID resolution, host profile variants and D13 endpoint rules passed")
}

func testIPAImportAndPickerSession(_ root: URL) throws {
    // 1. Incoming URL classification
    precondition(IPAImportPolicy.classify(URL(fileURLWithPath: "/tmp/App.ipa")) == .ipa)
    precondition(IPAImportPolicy.classify(URL(fileURLWithPath: "/tmp/App.IPA")) == .ipa)
    precondition(IPAImportPolicy.classify(URL(fileURLWithPath: "/tmp/dev.mobiledevicepairing")) == .pairing)
    precondition(IPAImportPolicy.classify(URL(fileURLWithPath: "/tmp/dev.mobiledevicepair")) == .pairing)
    precondition(IPAImportPolicy.classify(URL(fileURLWithPath: "/tmp/dev.plist")) == .pairing)
    precondition(IPAImportPolicy.classify(URL(fileURLWithPath: "/tmp/dev.xml")) == .pairing)
    precondition(IPAImportPolicy.classify(URL(string: "https://example.com/App.ipa")!) == nil)
    precondition(IPAImportPolicy.classify(URL(string: "file://remote-host/tmp/App.ipa")!) == nil)
    precondition(IPAImportPolicy.classify(URL(fileURLWithPath: "/tmp/App.zip")) == nil)
    precondition(IPAImportPolicy.classify(URL(fileURLWithPath: "/tmp/notes.txt")) == nil)

    // 2. iCloud download guard
    try rejects { try IPAImportPolicy.checkCloud(ubiquitous: true, downloaded: false) }
    try IPAImportPolicy.checkCloud(ubiquitous: true, downloaded: true)
    try IPAImportPolicy.checkCloud(ubiquitous: false, downloaded: false)

    // 3. Copy-mode temp cleanup vs external file preservation & invalid file rejections
    let tempArea = root.appendingPathComponent("mock-tmp")
    let externalArea = root.appendingPathComponent("mock-external")
    let workArea = root.appendingPathComponent("mock-work")
    try fm.createDirectory(at: tempArea, withIntermediateDirectories: true)
    try fm.createDirectory(at: externalArea, withIntermediateDirectories: true)
    try fm.createDirectory(at: workArea, withIntermediateDirectories: true)

    let pickerCopy = tempArea.appendingPathComponent("picked.ipa")
    try Data("PK-synthetic-ipa".utf8).write(to: pickerCopy)
    let dest1 = workArea.appendingPathComponent("out1.ipa")
    try IPAImportPolicy.copyIntoWorkspace(pickerCopy, to: dest1, fromPicker: true, temporary: tempArea)
    let got1 = try Data(contentsOf: dest1)
    precondition(got1 == Data("PK-synthetic-ipa".utf8))
    precondition(!fm.fileExists(atPath: pickerCopy.path), "Verified picker temporary copy should be cleaned up")

    let externalFile = externalArea.appendingPathComponent("shared.ipa")
    try Data("PK-external-ipa".utf8).write(to: externalFile)
    let dest2 = workArea.appendingPathComponent("out2.ipa")
    try IPAImportPolicy.copyIntoWorkspace(externalFile, to: dest2, fromPicker: false, temporary: tempArea)
    let got2 = try Data(contentsOf: dest2)
    precondition(got2 == Data("PK-external-ipa".utf8))
    precondition(fm.fileExists(atPath: externalFile.path), "External user IPA must NEVER be deleted")

    // Empty file, wrong extension, missing file, directory, symlink must all be rejected
    let emptyFile = externalArea.appendingPathComponent("empty.ipa")
    try Data().write(to: emptyFile)
    try rejects { try IPAImportPolicy.copyIntoWorkspace(emptyFile, to: workArea.appendingPathComponent("bad1.ipa"), fromPicker: false, temporary: tempArea) }

    let wrongExt = externalArea.appendingPathComponent("bad.txt")
    try Data("hello".utf8).write(to: wrongExt)
    try rejects { try IPAImportPolicy.copyIntoWorkspace(wrongExt, to: workArea.appendingPathComponent("bad2.ipa"), fromPicker: false, temporary: tempArea) }

    let missingFile = externalArea.appendingPathComponent("missing.ipa")
    try rejects { try IPAImportPolicy.copyIntoWorkspace(missingFile, to: workArea.appendingPathComponent("bad3.ipa"), fromPicker: false, temporary: tempArea) }

    let dirIPA = externalArea.appendingPathComponent("folder.ipa")
    try fm.createDirectory(at: dirIPA, withIntermediateDirectories: true)
    try rejects { try IPAImportPolicy.copyIntoWorkspace(dirIPA, to: workArea.appendingPathComponent("bad4.ipa"), fromPicker: false, temporary: tempArea) }

    let symIPA = externalArea.appendingPathComponent("link.ipa")
    try fm.createSymbolicLink(at: symIPA, withDestinationURL: externalFile)
    try rejects { try IPAImportPolicy.copyIntoWorkspace(symIPA, to: workArea.appendingPathComponent("bad5.ipa"), fromPicker: false, temporary: tempArea) }

    // 4. PickerSession lifecycle: single active picker, stale callback rejection, empty/cancel/swipe-dismiss
    var session = PickerSession()
    guard let t1 = session.begin(.ipaImport) else { throw Issue("Expected picker token") }
    precondition(session.begin(.pairingImport) == nil, "Re-entrant picker must be rejected")
    precondition(session.finish(token: UUID(), urls: [externalFile]) == .stale)
    precondition(session.finish(token: t1, urls: [externalFile]) == .picked(.ipaImport, externalFile))
    precondition(session.finish(token: t1, urls: [externalFile]) == .stale)

    guard let t2 = session.begin(.ipaImport) else { throw Issue("Expected second token") }
    precondition(session.finish(token: t2, urls: []) == .emptySelection(.ipaImport))

    guard let t3 = session.begin(.pairingImport) else { throw Issue("Expected third token") }
    precondition(session.cancel(token: t3) == .cancelled(.pairingImport))

    guard let t4 = session.begin(.ipaImport) else { throw Issue("Expected fourth token") }
    precondition(session.dismissedWithoutCallback(token: t4) == .dismissedWithoutCallback(.ipaImport))

    guard let t5 = session.begin(.ipaExport) else { throw Issue("Expected fifth token") }
    precondition(session.finish(token: t5, urls: [dest1]) == .picked(.ipaExport, dest1))
    print("IPA import policy, external URL preservation and picker lifecycle passed")
}

@main enum Suite {
    static func main() throws {
        let root = URL(fileURLWithPath: fm.currentDirectoryPath)
        try testDeviceIdentityResolution()
        try testIPAImportAndPickerSession(root)

        let identities = ["org.example.probe", "org.example.probe.share"]
        let plans = try planIDs(team: "fixture", bundles: identities, response: ["appIds": [Dict](), "availableQuantity": 2])
        let first: Dict = ["identifier": plans[0].mapped, "appIdId": "A"]
        let partial = try planIDs(team: "fixture", bundles: identities, response: ["appIds": [first], "availableQuantity": 1])
        precondition(partial[0].existing == "A" && partial[1].mapped == plans[1].mapped)
        for source: Dict in [["appIds": [Dict]()], ["appIds": [first], "availableQuantity": 0], ["appIds": [first, first], "availableQuantity": 2]] {
            try rejects { _ = try planIDs(team: "fixture", bundles: identities, response: source) }
        }
        let cert = try Data(contentsOf: root.appendingPathComponent("leaf"))
        try recovery(cert)
        var desc: Dict = ["TeamIdentifier": ["A"], "ApplicationIdentifierPrefix": ["A"], "ExpirationDate": Date().addingTimeInterval(60), "CreationDate": Date().addingTimeInterval(-60), "ProvisionedDevices": ["test"], "DeveloperCertificates": [cert], "Entitlements": ["application-identifier": "A.bundle", "com.apple.developer.team-identifier": "A", "get-task-allow": true, "keychain-access-groups": ["A.*"]] as Dict]
        _ = try validate(desc, team: "A", device: "test", bundle: "bundle", cert: cert)
        for k in Array(desc.keys) {
            var invalid = desc
            invalid.removeValue(forKey: k)
            try rejects { _ = try validate(invalid, team: "A", device: "test", bundle: "bundle", cert: cert) }
        }
        desc["ExpirationDate"] = Date().addingTimeInterval(-2)
        try rejects { _ = try validate(desc, team: "A", device: "test", bundle: "bundle", cert: cert) }
        try rejects { _ = try profile(Data(contentsOf: root.appendingPathComponent("0.profile"))) }
        print("Quota, mapping recovery and profile constraints passed")
        for i in 0...6 {
            let dir = root.appendingPathComponent("bad\(i)")
            try fm.createDirectory(at: dir, withIntermediateDirectories: false)
            precondition(p5_unpack("\(i).zip", dir.path) == 0)
        }
        print("Seven unsafe ZIP cases rejected")
        let input = root.appendingPathComponent("source.ipa")
        let original = try Data(contentsOf: input)
        let pkg = try Package(input: input, work: root)
        try pkg.checkRights()
        precondition(pkg.parts.count == 2 && pkg.images.count == 4)
        let stripped = try Package(input: input, work: root.appendingPathComponent("stripped"), remove: ["Share.appex"])
        precondition(stripped.parts.count == 1 && stripped.images.count == 3)
        let key = try Data(contentsOf: root.appendingPathComponent("bundle"))
        for _ in 1...2 {
            let done = key.withUnsafeBytes { p5_sign(pkg.app.path, root.path, 2, $0.bindMemory(to: UInt8.self).baseAddress, Int32(key.count)) }
            try check(done == 1, "zsign")
            for url in pkg.images { try Image(Data(contentsOf: url)).verify(cert) }
            let embedded = try Data(contentsOf: pkg.parts[1].folder.appendingPathComponent("embedded.mobileprovision"))
            try check(try embedded == Data(contentsOf: root.appendingPathComponent("1.profile")), "wrong extension profile")
            var data = try Data(contentsOf: pkg.parts[0].executable)
            let image = try Image(data)
            guard let ent = image.slots[5], let der = image.slots[7] else { throw Issue("missing rights") }
            try image.verify(cert, files: [1: Data(contentsOf: pkg.app.appendingPathComponent("Info.plist")), 3: Data(contentsOf: pkg.app.appendingPathComponent("_CodeSignature/CodeResources")), 5: ent, 7: der])
            data[1024] ^= 1
            try rejects { try Image(data).verify(cert) }
        }
        _ = try repack(pkg.root, root)
        try check(try Data(contentsOf: input) == original, "input changed")
        print("arm64 signed twice, CMS, page and special hashes, tamper, round trip and source preservation passed")
    }
}

final class MemoryVault: Vault {
    var values = [String: Data]()
    func read(_ id: String) throws -> Data? { values[id] }
    func store(_ data: Data, _ id: String) throws { values[id] = data }
}

final class SyntheticPortal: DeveloperAPI {
    var remaining = 2
    var writes = [String]()
    var registered = [Dict]()
    var certs = [Dict]()
    func call(_ op: String, _ team: String, _ args: Dict, _ consent: Bool) throws -> Dict {
        if consent { writes.append(op) }
        switch op {
        case "teams": return ["teams": [["teamId": "FixtureTeam"]]]
        case "ids": return ["availableQuantity": remaining, "appIds": registered]
        case "certs": return ["certificates": certs]
        case "profiles": return ["provisioningProfiles": [Dict]()]
        case "devices": return ["devices": [["deviceNumber": "fixture"]]]
        case "register":
            var row = args
            row["appIdId"] = "test"
            registered.append(row)
            remaining -= 1
            throw Issue("lost response")
        default: throw Issue("server unavailable")
        }
    }
}

func recovery(_ cert: Data) throws {
    let portal = SyntheticPortal(), vault = MemoryVault()
    let client = Materials(api: portal, vault: vault)
    func preflight() throws -> Snapshot { try client.preflight(["org.example.demo"], device: "fixture") }
    let plan = try preflight()
    precondition(portal.writes.isEmpty)
    portal.remaining = 1
    try rejects { _ = try client.confirmed(plan) }
    precondition(portal.writes.isEmpty)
    try rejects { _ = try client.confirmed(preflight()) }
    try rejects { _ = try client.confirmed(preflight()) }
    precondition(portal.writes == ["issue"])
    portal.certs = [["certContent": cert]]
    let noKey = try preflight()
    precondition(noKey.identity == nil)
    vault.values["FixtureTeam.key"] = try Data(contentsOf: URL(fileURLWithPath: "private.der"))
    let ready = try preflight()
    precondition(ready.identity != nil)
    try rejects { _ = try client.confirmed(ready) }
    let synced = try preflight()
    precondition(synced.plans[0].existing == "test")
    try rejects { _ = try client.confirmed(synced) }
    precondition(portal.writes == ["issue", "register", "profile"])
    print("No writes on drift, no double CSR, lost registration recovered and certificate reused")
}
