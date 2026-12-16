import Foundation

func rejects(_ operation: () throws -> Void) throws {
    do { try operation() } catch { return }
    throw Issue("Negative test accepted")
}

final class MemoryVault: Vault {
    var values = [String: Data]()
    func read(_ id: String) throws -> Data? { values[id] }
    func store(_ data: Data, _ id: String) throws { values[id] = data }
}

// MARK: - 0. Decoupled Auth State, Anisette Isolation & Keychain Recovery (12 Scenarios)

func testAuthStateAndAnisetteIsolation() throws {
    let origin = "https://ani.sidestore.io"
    var state = AuthCoordinatorState(defaultOrigin: origin)

    // 1. Keychain absent on clean cold start
    state.applyLocalKeychainInspect(origin: nil, hasRecord: false, hasToken: false)
    precondition(state.keychain == .absent && state.appleAuth == .signedOut && state.onlineAuthCount == 0)

    // 2. Keychain corrupted -> honest error, never fabricated signed-in
    state.applyLocalKeychainInspect(origin: nil, hasRecord: false, hasToken: false, corruptedReason: "JSON decode failed")
    if case .corrupted = state.keychain { } else { throw Issue("Expected corrupted keychain state") }
    precondition(!state.keychain.hasSavedSession && state.appleAuth == .signedOut)

    // 3. Cold-start session recovery after P05 overwrite-install (0 network calls!)
    state.applyLocalKeychainInspect(origin: origin, hasRecord: true, hasToken: true)
    precondition(state.keychain.hasSavedSession)
    precondition(state.appleAuth == .savedLocallyUnverified(origin: origin))
    precondition(state.anisette == .unchecked(origin: origin))
    precondition(state.onlineAuthCount == 0)

    // 4. Repeated cold/hot launches do not trigger online re-init
    state.applyLocalKeychainInspect(origin: origin, hasRecord: true, hasToken: true)
    precondition(state.onlineAuthCount == 0 && state.appleAuth == .savedLocallyUnverified(origin: origin))

    // 5. Anisette -45061 / 503 failure MUST NOT mark saved Keychain session as signed-out!
    let diag45061 = AuthDiagnostic.parse(["substage": "get_headers", "httpCode": 200, "anisetteCode": -45061, "reprovisioned": false])
    state.applyAuthFailure(stageIndex: 1, stageName: "Mac 辅助服务", code: 0, restored: true, origin: origin, diag: diag45061)
    precondition(state.keychain.hasSavedSession, "Anisette failure must NEVER clear Keychain state")
    if case .unavailable(_, let sub, _, let ani, _) = state.anisette {
        precondition(sub == "get_headers" && ani == -45061)
    } else { throw Issue("Expected unavailable Anisette state") }
    if case .temporarilyBlockedByAnisette(let sub, _, let ani, _) = state.appleAuth {
        precondition(sub == "get_headers" && ani == -45061)
    } else { throw Issue("Expected temporarilyBlockedByAnisette, not signedOut") }

    // 6. Anisette malformed data (HTTP 200 but missing Mac platform field) -> degraded, Keychain intact
    let badProbe = AnisetteProbeResult.parse(origin: origin, json: [
        "reachable": true, "platformOk": false, "httpCode": 200, "latencyMs": 320,
        "stage": "client_info", "error": "元数据缺少有效 Mac 平台字段"
    ])
    state.applyAnisetteProbe(badProbe)
    if case .degraded = state.anisette { } else { throw Issue("Expected degraded Anisette state") }
    precondition(state.keychain.hasSavedSession)

    // 7. Anisette timeout recovery -> healthy probe restores local saved session state
    state.applyAuthTimeout(origin: origin, restored: true)
    precondition(state.keychain.hasSavedSession)
    let okProbe = AnisetteProbeResult.parse(origin: origin, json: [
        "reachable": true, "platformOk": true, "httpCode": 200, "latencyMs": 410,
        "stage": "client_info", "error": ""
    ])
    state.applyAnisetteProbe(okProbe)
    precondition(state.anisette == .healthy(origin: origin, latencyMs: 410, reprovisioned: false))
    precondition(state.appleAuth == .savedLocallyUnverified(origin: origin))

    // 8. Successful online verification (with auto-reprovisioned flag) & hot-start preservation
    let reprovDiag = AuthDiagnostic.parse(["substage": "provisioning_ws", "httpCode": 0, "anisetteCode": 0, "reprovisioned": true])
    state.applyAuthSuccess(origin: origin, teamsSummary: "Personal Team·免费", checks: [1, 1, 1], diag: reprovDiag, savedToKeychain: true)
    precondition(state.appleAuth == .verifiedOnline(teamsSummary: "Personal Team·免费"))
    precondition(state.developerPortal == .readable(certs: true, appIDs: true, profiles: true))
    precondition(state.anisette == .healthy(origin: origin, latencyMs: 0, reprovisioned: true))
    // Hot resume keeps verifiedOnline state!
    state.applyLocalKeychainInspect(origin: origin, hasRecord: true, hasToken: true)
    precondition(state.appleAuth == .verifiedOnline(teamsSummary: "Personal Team·免费"))

    // 9. Network / proxy change invalidates only Anisette reachability, NOT Keychain or session
    state.applyNetworkOrProxyChanged()
    precondition(state.keychain.hasSavedSession && state.anisette == .unchecked(origin: origin))

    // 10. Apple session expiration (401 / -80046) distinguished cleanly from Anisette failure
    state.applyAuthFailure(stageIndex: 6, stageName: "开发者团队", code: -80046, restored: true, origin: origin, diag: nil)
    precondition(state.appleAuth == .sessionExpired(code: -80046, stage: "开发者团队"))
    precondition(state.developerPortal == .authRequired(code: -80046))
    precondition(state.keychain.hasSavedSession)

    // 11. Stage 2 structured Apple diagnostics (ec / hsc / HTTP / reason) & Anisette healthy axis consistency
    var s2 = AuthCoordinatorState(defaultOrigin: origin)
    s2.applyLocalKeychainInspect(origin: origin, hasRecord: true, hasToken: true)
    precondition(s2.anisette == .unchecked(origin: origin))
    let badCredDiag = AuthDiagnostic.parse([
        "substage": "srp_complete", "httpCode": 0, "anisetteCode": 0,
        "appleEc": -22406, "appleHsc": 0, "reason": "grandslam_error",
        "reprovisioned": false, "resynced": false, "clientInfoUpgraded": true
    ])
    s2.applyAuthFailure(stageIndex: 2, stageName: "Apple 账户", code: 0, restored: false, origin: origin, diag: badCredDiag)
    precondition(s2.anisette == .healthy(origin: origin, latencyMs: 0, reprovisioned: false), "Stage 2 failure implies Stage 1 Anisette succeeded")
    precondition(s2.anisette.label.contains("本次认证已通过") && !s2.anisette.label.contains("0 ms"))
    precondition(s2.appleAuth.label.contains("Apple ID 或密码错误") && s2.appleAuth.label.contains("ec=-22406") && s2.appleAuth.label.contains("SRP 密码证明校验"))
    precondition(s2.keychain.hasSavedSession, "Failed fresh login must NEVER wipe existing Keychain session")

    let sms403Diag = AuthDiagnostic.parse(["substage": "2fa_sms_send", "httpCode": 403, "appleEc": 0, "appleHsc": 0, "reason": ""])
    s2.applyAuthFailure(stageIndex: 2, stageName: "Apple 账户", code: 0, restored: false, origin: origin, diag: sms403Diag)
    precondition(s2.appleAuth.label.contains("HTTP 403") && s2.appleAuth.label.contains("发送短信验证码"))

    let repairDiag = AuthDiagnostic.parse(["substage": "account_status", "httpCode": 0, "appleEc": 0, "appleHsc": 0, "reason": "repair_required"])
    s2.applyAuthFailure(stageIndex: 2, stageName: "Apple 账户", code: 0, restored: false, origin: origin, diag: repairDiag)
    precondition(s2.appleAuth.label.contains("repair"))

    let transportDiag = AuthDiagnostic.parse(["substage": "grandslam_lookup", "httpCode": 0, "appleEc": 0, "appleHsc": 0, "reason": "apple_transport"])
    s2.applyAuthFailure(stageIndex: 2, stageName: "Apple 账户", code: 0, restored: false, origin: origin, diag: transportDiag)
    precondition(s2.appleAuth.label.contains("无法连接 Apple 认证服务器") && s2.appleAuth.label.contains("GrandSlam 节点查找"))

    let resyncFailDiag = AuthDiagnostic.parse(["substage": "anisette_resync", "httpCode": 500, "appleHsc": 434, "resynced": true])
    s2.applyAuthFailure(stageIndex: 1, stageName: "Mac 辅助服务", code: 0, restored: false, origin: origin, diag: resyncFailDiag)
    if case .temporarilyBlockedByAnisette(let sub, let http, _, _) = s2.appleAuth {
        precondition(sub == "anisette_resync" && http == 500)
    } else { throw Issue("Expected Stage 1 anisette_resync failure to stay isolated") }

    // 12. Explicit manual session clear resets Keychain/Apple/Portal while keeping Anisette independent
    state.applyAnisetteProbe(okProbe)
    state.applySessionCleared()
    precondition(state.keychain == .absent && state.appleAuth == .signedOut && state.developerPortal == .notChecked)
    precondition(state.anisette == .healthy(origin: origin, latencyMs: 410, reprovisioned: false))

    let summary = state.formattedSummary()
    precondition(summary.contains("钥匙串会话") && summary.contains("Apple 认证") && summary.contains("Mac 辅助服务") && summary.contains("开发者服务"))
    print("[PASS] Decoupled 4-axis AuthState, Stage 2 Apple diagnostics (-22406/403/repair/434/transport), Anisette isolation & Keychain recovery")
}

// MARK: - A. Device UDID, Persistent Fingerprint Cache & Extensions

func testDeviceIdentityAndCaching() throws {
    let uModern = "00008110-001A2B3C4D5E6F78"
    let uModernLower = "00008110-001a2b3c4d5e6f78"
    let uModern2 = "00008110-001A2B3C4D5E6F79"
    let uLegacy = "0123456789abcdef0123456789ABCDEF01234567"

    precondition(DeviceUDID.isValid(uModern))
    precondition(DeviceUDID.isValid(uModernLower))
    precondition(DeviceUDID.isValid(uLegacy))
    for bad in [
        "", " ", "12345678-1234-1234-1234-1234567890AB",
        "0x001A2B3C4D5E6F78", "001A2B3C4D5E6F78", "1234567890123456",
        "F2LZN123ABCD", " 00008110-001A2B3C4D5E6F78", "00008110-001A2B3C4D5E6F7G"
    ] {
        precondition(!DeviceUDID.isValid(bad), "Should reject non-UDID: \(bad)")
    }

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

    let r1 = try DeviceIdentityResolver.resolve(trusted: .resolved(uModernLower), hostProfile: singleProfile)
    precondition(r1 == ResolvedDevice(udid: uModernLower, source: .trustedService))
    let r2 = try DeviceIdentityResolver.resolve(trusted: .resolved(uModern2), hostProfile: multiProfile)
    precondition(r2 == ResolvedDevice(udid: uModern2, source: .trustedService))
    let r3 = try DeviceIdentityResolver.resolve(trusted: .resolved(uLegacy), hostProfile: noDevicesProfile)
    precondition(r3 == ResolvedDevice(udid: uLegacy, source: .trustedService))
    let r4 = try DeviceIdentityResolver.resolve(trusted: .resolved(uModern), hostProfile: missingProfile)
    precondition(r4 == ResolvedDevice(udid: uModern, source: .trustedService))

    try rejects { _ = try DeviceIdentityResolver.resolve(trusted: .resolved(uModern2), hostProfile: singleProfile) }
    try rejects { _ = try DeviceIdentityResolver.resolve(trusted: .resolved(uLegacy), hostProfile: multiProfile) }
    for bad in ["12345678-1234-1234-1234-1234567890AB", "001A2B3C4D5E6F78", "F2LZN123ABCD"] {
        try rejects { _ = try DeviceIdentityResolver.resolve(trusted: .resolved(bad), hostProfile: singleProfile) }
        try rejects { _ = try DeviceIdentityResolver.resolve(trusted: .resolved(bad), hostProfile: noDevicesProfile) }
    }

    let f1 = try DeviceIdentityResolver.resolve(trusted: .noPairingRecord, hostProfile: singleProfile)
    precondition(f1 == ResolvedDevice(udid: uModern, source: .singleDeviceHostProfile))
    let f2 = try DeviceIdentityResolver.resolve(trusted: .unavailable("连接被拒绝"), hostProfile: singleProfile)
    precondition(f2 == ResolvedDevice(udid: uModern, source: .singleDeviceHostProfile))
    for ambiguous in [multiProfile, noDevicesProfile, emptyDevicesProfile, missingProfile, invalidProfile] {
        try rejects { _ = try DeviceIdentityResolver.resolve(trusted: .noPairingRecord, hostProfile: ambiguous) }
        try rejects { _ = try DeviceIdentityResolver.resolve(trusted: .unavailable("超时"), hostProfile: ambiguous) }
    }

    // Persistent UDID bound to pairing record fingerprint
    let vault = MemoryVault()
    let pairA = Data("pairing-record-A".utf8)
    let pairB = Data("pairing-record-B".utf8)
    try DeviceIdentityCache.save(udid: uModern, pairingRecord: pairA, in: vault)
    let loadedA = DeviceIdentityCache.loadValid(pairingRecord: pairA, hostProfile: multiProfile, from: vault)
    precondition(loadedA?.udid == uModern)
    // Pairing record change must invalidate cached UDID
    precondition(DeviceIdentityCache.loadValid(pairingRecord: pairB, hostProfile: multiProfile, from: vault) == nil)
    // Missing pairing record must not return cached UDID
    precondition(DeviceIdentityCache.loadValid(pairingRecord: nil, hostProfile: multiProfile, from: vault) == nil)
    // Host profile conflict must reject cached UDID
    precondition(DeviceIdentityCache.loadValid(pairingRecord: pairA, hostProfile: .single(uModern2), from: vault) == nil)
    // Corrupted cache data must return nil safely
    vault.values[DeviceIdentityCache.storageKey] = Data("{bad-json".utf8)
    precondition(DeviceIdentityCache.loadValid(pairingRecord: pairA, hostProfile: multiProfile, from: vault) == nil)
    // Reject saving invalid UDID
    try rejects { try DeviceIdentityCache.save(udid: "F2LZN123ABCD", pairingRecord: pairA, in: vault) }
    // Explicit invalidation
    try DeviceIdentityCache.save(udid: uModern, pairingRecord: pairA, in: vault)
    DeviceIdentityCache.invalidate(in: vault)
    precondition(DeviceIdentityCache.loadValid(pairingRecord: pairA, hostProfile: multiProfile, from: vault) == nil)

    // ExtensionDescriptor classification
    let shareDesc = ExtensionDescriptor.inspect(
        folderName: "ShareExtension.appex",
        bundleID: "com.example.app.ShareExtension",
        info: ["CFBundleDisplayName": "Share", "NSExtension": ["NSExtensionPointIdentifier": "com.apple.share-services"]]
    )
    precondition(shareDesc.typeLabel.contains("分享扩展") && !shareDesc.isCoreLikely)
    let neDesc = ExtensionDescriptor.inspect(
        folderName: "Tunnel.appex",
        bundleID: "com.example.app.Tunnel",
        info: ["NSExtension": ["NSExtensionPointIdentifier": "com.apple.networkextension.packet-tunnel"]]
    )
    precondition(neDesc.typeLabel.contains("网络扩展") && neDesc.isCoreLikely)
    let unknownDesc = ExtensionDescriptor.inspect(
        folderName: "Custom.appex",
        bundleID: "com.example.app.Custom",
        info: ["NSExtension": ["NSExtensionPointIdentifier": "com.example.custom-ext"]]
    )
    precondition(unknownDesc.typeLabel.contains("com.example.custom-ext"))

    // DiskSpaceGuard
    let tmp = URL(fileURLWithPath: fm.currentDirectoryPath)
    try DiskSpaceGuard.ensureAvailable(at: tmp, required: 64 * 1024 * 1024, availableOverride: 256 * 1024 * 1024)
    try rejects {
        try DiskSpaceGuard.ensureAvailable(at: tmp, required: 256 * 1024 * 1024, availableOverride: 32 * 1024 * 1024)
    }

    // RPEndpoint rules
    precondition(RPEndpoint("10.7.0.1", "49152") != nil)
    precondition(RPEndpoint("127.0.0.1", "50000") != nil)
    precondition(RPEndpoint("192.0.2.1", "49152") == nil)
    precondition(RPEndpoint("10.7.0.1", "62078") == nil)
    precondition(RPEndpoint.shouldRetryDiscovery(result: 9, stage: 1, manualPort: false, retried: false))
    precondition(!RPEndpoint.shouldRetryDiscovery(result: 9, stage: 1, manualPort: true, retried: false))
    print("[PASS] Device UDID, persistent fingerprint cache, ExtensionDescriptor & DiskSpaceGuard")
}

// MARK: - A. IPA Import & Picker Session

func testIPAImportAndPickerSession(_ root: URL) throws {
    precondition(IPAImportPolicy.classify(URL(fileURLWithPath: "/tmp/App.ipa")) == .ipa)
    precondition(IPAImportPolicy.classify(URL(fileURLWithPath: "/tmp/App.IPA")) == .ipa)
    precondition(IPAImportPolicy.classify(URL(fileURLWithPath: "/tmp/dev.mobiledevicepairing")) == .pairing)
    precondition(IPAImportPolicy.classify(URL(string: "https://example.com/App.ipa")!) == nil)
    precondition(IPAImportPolicy.classify(URL(fileURLWithPath: "/tmp/App.zip")) == nil)

    try rejects { try IPAImportPolicy.checkCloud(ubiquitous: true, downloaded: false) }
    try IPAImportPolicy.checkCloud(ubiquitous: true, downloaded: true)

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
    precondition(!fm.fileExists(atPath: pickerCopy.path))

    let externalFile = externalArea.appendingPathComponent("shared.ipa")
    try Data("PK-external-ipa".utf8).write(to: externalFile)
    let dest2 = workArea.appendingPathComponent("out2.ipa")
    try IPAImportPolicy.copyIntoWorkspace(externalFile, to: dest2, fromPicker: false, temporary: tempArea)
    let got2 = try Data(contentsOf: dest2)
    precondition(got2 == Data("PK-external-ipa".utf8))
    precondition(fm.fileExists(atPath: externalFile.path))

    let emptyFile = externalArea.appendingPathComponent("empty.ipa")
    try Data().write(to: emptyFile)
    try rejects { try IPAImportPolicy.copyIntoWorkspace(emptyFile, to: workArea.appendingPathComponent("bad1.ipa"), fromPicker: false, temporary: tempArea) }
    let symIPA = externalArea.appendingPathComponent("link.ipa")
    try fm.createSymbolicLink(at: symIPA, withDestinationURL: externalFile)
    try rejects { try IPAImportPolicy.copyIntoWorkspace(symIPA, to: workArea.appendingPathComponent("bad5.ipa"), fromPicker: false, temporary: tempArea) }

    var session = PickerSession()
    guard let t1 = session.begin(.ipaImport) else { throw Issue("Expected token") }
    precondition(session.begin(.pairingImport) == nil)
    precondition(session.finish(token: UUID(), urls: [externalFile]) == .stale)
    precondition(session.finish(token: t1, urls: [externalFile]) == .picked(.ipaImport, externalFile))
    guard let t2 = session.begin(.ipaImport) else { throw Issue("Expected token") }
    precondition(session.dismissedWithoutCallback(token: t2) == .dismissedWithoutCallback(.ipaImport))
    print("[PASS] IPA import policy, external URL preservation & picker lifecycle")
}

// MARK: - B. 4-State Quota Model, TeamTier & Structured PortalError

func testQuotaAndPortalErrors() throws {
    precondition(TeamTier.detect(from: ["memberships": [["name": "Free Provisioning"]]]) == .free)
    precondition(TeamTier.detect(from: ["memberships": [["name": "Apple Developer Program"]]]) == .paid)
    precondition(TeamTier.detect(from: ["memberships": [["name": "Individual"]]]) == .unknown)

    let bundles = ["org.example.probe", "org.example.probe.share"]
    // 1. Sufficient quota
    let rSuff = try planIDsWithQuota(team: "T1", bundles: bundles, response: ["appIds": [Dict](), "availableQuantity": 2], tier: .free)
    precondition(rSuff.quotaState == .sufficient(needed: 2, available: 2))

    // 2. No new registration needed (all reused)
    let existingRows: [Dict] = [
        ["identifier": rSuff.plans[0].mapped, "appIdId": "ID0"],
        ["identifier": rSuff.plans[1].mapped, "appIdId": "ID1"]
    ]
    let rReused = try planIDsWithQuota(team: "T1", bundles: bundles, response: ["appIds": existingRows], tier: .free)
    precondition(rReused.quotaState == .noNewRegistrationNeeded(reused: 2))

    // 3. Exhausted quota (explicitly returned availableQuantity < needed)
    let rExh = try planIDsWithQuota(team: "T1", bundles: bundles, response: ["appIds": [existingRows[0]], "availableQuantity": 0], tier: .free)
    precondition(rExh.quotaState == .exhausted(needed: 1, available: 0))
    precondition(rExh.quotaState.blocksRegistration)
    try rejects { _ = try planIDs(team: "T1", bundles: bundles, response: ["appIds": [existingRows[0]], "availableQuantity": 0]) }

    // 4. Unknown quota (Apple omitted availableQuantity): MUST NOT equal 0 and MUST NOT throw!
    let rUnkFree = try planIDsWithQuota(team: "T1", bundles: bundles, response: ["appIds": [existingRows[0]]], tier: .free)
    precondition(rUnkFree.quotaState == .unknown(needed: 1, activeCount: 1, tier: .free))
    precondition(!rUnkFree.quotaState.blocksRegistration)
    precondition(rUnkFree.quotaState.summary.contains("不代表剩余为 0"))

    let rUnkPaid = try planIDsWithQuota(team: "T1", bundles: bundles, response: ["appIds": [Dict]()], tier: .paid)
    precondition(rUnkPaid.quotaState == .unknown(needed: 2, activeCount: 0, tier: .paid))
    precondition(!rUnkPaid.quotaState.blocksRegistration)

    // Duplicate registration records must still be rejected
    try rejects {
        _ = try planIDsWithQuota(team: "T1", bundles: bundles, response: ["appIds": [existingRows[0], existingRows[0]], "availableQuantity": 2], tier: .free)
    }

    // Structured PortalError diagnostics (eliminating opaque "ids 未确认 (0)")
    let err37 = PortalError(op: "register", stage: .apple, code: 37, readonly: false)
    precondition(err37.isAppIDQuotaExhausted && err37.userMessage.contains("37"))
    let err401 = PortalError(op: "ids", stage: .apple, code: 401, readonly: true)
    precondition(err401.isAuthExpired && err401.userMessage.contains("401"))
    let err503 = PortalError(op: "ids", stage: .providerInfo, code: 503, readonly: true)
    precondition(err503.userMessage.contains("只读") && err503.userMessage.contains("503"))
    let errTimeoutW = PortalError(op: "register", stage: .timeout, code: 0, readonly: false)
    precondition(errTimeoutW.isUnknownWriteOutcome && errTimeoutW.userMessage.contains("服务端状态未知"))
    let errTimeoutR = PortalError(op: "ids", stage: .timeout, code: 0, readonly: true)
    precondition(!errTimeoutR.isUnknownWriteOutcome && errTimeoutR.userMessage.contains("未修改账户"))
    let err5405 = PortalError(
        op: "enroll",
        stage: .apple,
        code: 5405,
        readonly: false,
        httpCode: 200,
        resultString: "Your development team has reached the maximum number of registered iPhone devices.",
        userString: "Your development team has reached the maximum number of registered iPhone devices."
    )
    precondition(err5405.isDeviceLimitReached)
    precondition(err5405.userMessage.contains("5405") && err5405.userMessage.contains("设备数量上限") && err5405.userMessage.contains("HTTP 200"))
    let err35 = PortalError(op: "enroll", stage: .apple, code: 35, readonly: false)
    precondition(err35.isDeviceAlreadyRegistered)
    let errCancel = PortalError(op: "ids", stage: .cancelled, code: 0, readonly: true)
    precondition(errCancel.userMessage.contains("已取消"))
    print("[PASS] 4-state App ID quota model, TeamTier & structured PortalError diagnostics (incl. 5405/35)")
}

// MARK: - C. Semantic Entitlements, App Groups & SideStore #1616 5-Stage Tracking

func testEntitlementsAndAppGroups(_ cert: Data) throws {
    let udid = "00008110-001A2B3C4D5E6F78"
    let team = "TEAM123456"
    let rootBundle = "com.example.zeus"
    let mappedRoot = "org.arca.a" + shortHash(team + "|" + rootBundle)
    let mappedExt = mappedRoot + ".share"

    // 1. Multiple distinct App Groups + beta-reports-active + optional push + increased-memory-limit
    let mainEnts: Dict = [
        "application-identifier": "OLDTEAM.\(rootBundle)",
        "com.apple.developer.team-identifier": "OLDTEAM",
        "keychain-access-groups": ["OLDTEAM.\(rootBundle)", "OLDTEAM.shared.kc"],
        "beta-reports-active": true,
        "com.apple.security.application-groups": ["group.com.example.sharedA", "group.com.example.sharedB"],
        "aps-environment": "production",
        "com.apple.developer.kernel.increased-memory-limit": true
    ]
    let extEnts: Dict = [
        "application-identifier": "OLDTEAM.\(rootBundle).share",
        "com.apple.developer.team-identifier": "OLDTEAM",
        "com.apple.security.application-groups": ["group.com.example.sharedA"]
    ]

    let reportFree = EntitlementEngine.analyze(
        components: [
            (bundleID: rootBundle, name: "Zeus", isMain: true, entitlements: mainEnts),
            (bundleID: rootBundle + ".share", name: "Share", isMain: false, entitlements: extEnts)
        ],
        team: team,
        tier: .free,
        rootBundleID: rootBundle
    )
    // Distinct App Groups MUST NOT be merged!
    precondition(reportFree.appGroupMappings.count == 2)
    precondition(reportFree.appGroupMappings[0].mapped != reportFree.appGroupMappings[1].mapped)
    precondition(reportFree.appGroupMappings[0].usedByComponents == [rootBundle, rootBundle + ".share"])
    precondition(reportFree.appGroupMappings[1].usedByComponents == [rootBundle])
    // beta-reports-active auto-stripped safely, no blockers, requires degradation consent (aps-environment + increased-memory-limit)
    precondition(!reportFree.hasBlockers)
    precondition(reportFree.requiresDegradationConsent)
    precondition(reportFree.componentPlans[0].portalFeatureKeys.contains("APG3427HIY"))

    // Build profile WITHOUT increased-memory-limit (simulating free Apple account behavior per SideStore #1616)
    let mappedG0 = reportFree.appGroupMappings[0].mapped
    let mappedG1 = reportFree.appGroupMappings[1].mapped
    let freeProfileNoMem: Dict = [
        "TeamIdentifier": [team],
        "ApplicationIdentifierPrefix": [team],
        "CreationDate": Date().addingTimeInterval(-60),
        "ExpirationDate": Date().addingTimeInterval(3600),
        "ProvisionedDevices": [udid],
        "DeveloperCertificates": [cert],
        "Entitlements": [
            "application-identifier": "\(team).\(mappedRoot)",
            "com.apple.developer.team-identifier": team,
            "get-task-allow": true,
            "keychain-access-groups": ["\(team).*"],
            "com.apple.security.application-groups": [mappedG0, mappedG1]
        ] as Dict
    ]
    // Without user degradation consent -> MUST fail!
    try rejects {
        _ = try EntitlementEngine.buildSignedEntitlements(
            profileDict: freeProfileNoMem,
            team: team,
            device: udid,
            mappedBundleID: mappedRoot,
            cert: cert,
            componentPlan: reportFree.componentPlans[0],
            allowDegradations: false
        )
    }
    // With explicit user degradation consent -> succeeds, omits unauthorized aps-environment & increased-memory-limit, preserves App Groups & rewritten Keychain groups!
    let (signedEntsNoMem, lifecycleNoMem) = try EntitlementEngine.buildSignedEntitlements(
        profileDict: freeProfileNoMem,
        team: team,
        device: udid,
        mappedBundleID: mappedRoot,
        cert: cert,
        componentPlan: reportFree.componentPlans[0],
        allowDegradations: true
    )
    precondition(signedEntsNoMem["beta-reports-active"] == nil)
    precondition(signedEntsNoMem["aps-environment"] == nil)
    precondition(signedEntsNoMem["com.apple.developer.kernel.increased-memory-limit"] == nil, "MUST NEVER force-sign unauthorized entitlement")
    let signedGroups = signedEntsNoMem["com.apple.security.application-groups"] as? [String] ?? []
    precondition(signedGroups == [mappedG0, mappedG1])
    let signedKC = signedEntsNoMem["keychain-access-groups"] as? [String] ?? []
    precondition(signedKC.contains("\(team).\(mappedRoot)") && signedKC.contains("\(team).shared.kc"))
    precondition(lifecycleNoMem.count == 1)
    precondition(lifecycleNoMem[0].requestedByIPA && !lifecycleNoMem[0].grantedInProfile && !lifecycleNoMem[0].signedIntoMachO)
    precondition(lifecycleNoMem[0].runtimeVerification.contains("UNVERIFIED"))

    // When profile DOES grant increased-memory-limit -> signedIntoMachO == true, runtime still UNVERIFIED (P06)
    var freeProfileWithMem = freeProfileNoMem
    var profEntWithMem = freeProfileNoMem["Entitlements"] as! Dict
    profEntWithMem["com.apple.developer.kernel.increased-memory-limit"] = true
    freeProfileWithMem["Entitlements"] = profEntWithMem
    let (signedEntsWithMem, lifecycleWithMem) = try EntitlementEngine.buildSignedEntitlements(
        profileDict: freeProfileWithMem,
        team: team,
        device: udid,
        mappedBundleID: mappedRoot,
        cert: cert,
        componentPlan: reportFree.componentPlans[0],
        allowDegradations: true
    )
    precondition((signedEntsWithMem["com.apple.developer.kernel.increased-memory-limit"] as? Bool) == true)
    precondition(lifecycleWithMem[0].grantedInProfile && lifecycleWithMem[0].signedIntoMachO && lifecycleWithMem[0].runtimeVerification.contains("UNVERIFIED"))

    // Extension profile missing App Group authorization must fail safely
    let extProfileMissingGroup: Dict = [
        "TeamIdentifier": [team],
        "ApplicationIdentifierPrefix": [team],
        "CreationDate": Date().addingTimeInterval(-60),
        "ExpirationDate": Date().addingTimeInterval(3600),
        "ProvisionedDevices": [udid],
        "DeveloperCertificates": [cert],
        "Entitlements": [
            "application-identifier": "\(team).\(mappedExt)",
            "com.apple.developer.team-identifier": team,
            "get-task-allow": true,
            "keychain-access-groups": ["\(team).*"]
        ] as Dict
    ]
    try rejects {
        _ = try EntitlementEngine.buildSignedEntitlements(
            profileDict: extProfileMissingGroup,
            team: team,
            device: udid,
            mappedBundleID: mappedExt,
            cert: cert,
            componentPlan: reportFree.componentPlans[1],
            allowDegradations: true
        )
    }

    // 2. Private, unknown, and free-tier core VPN capabilities MUST be hard-blocked with exact diagnostics
    let blockedReport = EntitlementEngine.analyze(
        components: [(
            bundleID: "com.example.vpn",
            name: "VPN",
            isMain: true,
            entitlements: [
                "com.apple.private.security.no-sandbox": true,
                "com.apple.developer.networking.vpn.api": ["allow-vpn"],
                "com.vendor.unknown.magic-cap": true
            ]
        )],
        team: team,
        tier: .free,
        rootBundleID: "com.example.vpn"
    )
    precondition(blockedReport.hasBlockers && blockedReport.blockers.count == 3)
    precondition(blockedReport.blockers.allSatisfy { $0.componentBundleID == "com.example.vpn" && !$0.reason.isEmpty })

    // Wildcard semantic matcher
    precondition(EntitlementEngine.valueAuthorized(requested: ["TEAM.a", "TEAM.b"], granted: ["TEAM.*"]))
    precondition(!EntitlementEngine.valueAuthorized(requested: ["OTHER.a"], granted: ["TEAM.*"]))
    precondition(EntitlementEngine.valueAuthorized(requested: "applinks:sub.example.com", granted: "*"))
    print("[PASS] Semantic Entitlements, App Groups mapping, wildcards & SideStore #1616 5-stage tracking")
}

// MARK: - D. Providers, Caching (0-Network Repeat Sign), Partial-Write Recovery & Fault Injection

final class MockApplePortal: DeveloperAPI {
    let team: String
    let tierName: String
    let cert: Data
    let udid: String
    var availableQuantity: Int? = 5
    var registeredIDs = [Dict]()
    var createdGroups = [Dict]()
    var enrolledDevices = [String]()
    var certs = [Dict]()
    var callLog = [(op: String, consent: Bool)]()
    var failOnRegisterNumber: Int?
    var enrollError: PortalError?
    var deviceRowsOverride: [Dict]?
    private var registerAttempts = 0
    var profilesByAppID = [String: Data]()
    var groupCounter = 0

    init(team: String, tierName: String, cert: Data, udid: String) {
        self.team = team
        self.tierName = tierName
        self.cert = cert
        self.udid = udid
    }

    func call(_ op: String, _ team: String, _ args: Dict, _ consent: Bool) throws -> Dict {
        callLog.append((op, consent))
        switch op {
        case "teams":
            return ["teams": [["teamId": self.team, "memberships": [["name": tierName]]]]]
        case "certs":
            return ["certificates": certs]
        case "ids":
            var resp: Dict = ["appIds": registeredIDs]
            if let q = availableQuantity { resp["availableQuantity"] = q }
            return resp
        case "devices":
            if let rows = deviceRowsOverride {
                return ["devices": rows]
            }
            return ["devices": enrolledDevices.map { ["deviceNumber": $0, "deviceClass": "iphone", "status": "c"] }]
        case "enroll":
            if let err = enrollError {
                throw err
            }
            let num = args["deviceNumber"] as? String ?? ""
            enrolledDevices.append(num)
            return ["device": ["deviceNumber": num]]
        case "groups":
            return ["applicationGroupList": createdGroups]
        case "addGroup":
            groupCounter += 1
            let ident = args["identifier"] as? String ?? ""
            let row: Dict = ["identifier": ident, "applicationGroup": "GRP\(groupCounter)"]
            createdGroups.append(row)
            return ["applicationGroup": row]
        case "updateId", "assignGroup":
            return ["resultCode": 0]
        case "register":
            registerAttempts += 1
            if let failAt = failOnRegisterNumber, registerAttempts == failAt {
                throw PortalError(op: "register", stage: .timeout, code: 0, readonly: false)
            }
            let ident = args["identifier"] as? String ?? ""
            let id = "APPID_\(registeredIDs.count + 1)"
            let row: Dict = ["identifier": ident, "appIdId": id]
            registeredIDs.append(row)
            if let q = availableQuantity { availableQuantity = max(0, q - 1) }
            return ["appId": row]
        case "profiles":
            return ["provisioningProfiles": [Dict]()]
        case "profile":
            let appIdId = args["appIdId"] as? String ?? ""
            let data = profilesByAppID[appIdId] ?? Data("synthetic-profile-\(appIdId)".utf8)
            return ["provisioningProfile": ["encodedProfile": data]]
        default:
            throw PortalError(op: op, stage: .policy, code: 0, readonly: !consent)
        }
    }
}

func makeSyntheticProfileDict(team: String, udid: String, mappedBundle: String, cert: Data, appGroups: [String] = []) -> Dict {
    var ent: Dict = [
        "application-identifier": "\(team).\(mappedBundle)",
        "com.apple.developer.team-identifier": team,
        "get-task-allow": true,
        "keychain-access-groups": ["\(team).*"]
    ]
    if !appGroups.isEmpty {
        ent["com.apple.security.application-groups"] = appGroups
    }
    return [
        "TeamIdentifier": [team],
        "ApplicationIdentifierPrefix": [team],
        "CreationDate": Date().addingTimeInterval(-60),
        "ExpirationDate": Date().addingTimeInterval(7 * 24 * 3600),
        "ProvisionedDevices": [udid],
        "DeveloperCertificates": [cert],
        "Entitlements": ent
    ]
}

func testProvidersCachingAndRecovery(_ root: URL, _ input: URL, _ cert: Data, _ privKey: Data, _ keyBundle: Data) throws {
    let udid = "00008110-001A2B3C4D5E6F78"
    let team = "FIXTURE"
    let device = ResolvedDevice(udid: udid, source: .cachedTrustedService)

    // 1. Offline LocalCertificateProvider (ZERO Apple ID, ZERO VPN, ZERO Anisette, ZERO network!)
    let localWork = root.appendingPathComponent("local-cert-work")
    try fm.createDirectory(at: localWork, withIntermediateDirectories: true)
    let localPkg = try Package(input: input, work: localWork)
    precondition(localPkg.allExtensions.count == 1)
    precondition(localPkg.allExtensions[0].typeLabel.contains("分享扩展"))

    let prof0Raw = try Data(contentsOf: root.appendingPathComponent("0.profile"))
    let prof1Raw = try Data(contentsOf: root.appendingPathComponent("1.profile"))
    let localParser: (Data) throws -> Dict = { data in
        if data == prof0Raw {
            return makeSyntheticProfileDict(team: team, udid: udid, mappedBundle: "org.example.probe", cert: cert)
        }
        if data == prof1Raw {
            return makeSyntheticProfileDict(team: team, udid: udid, mappedBundle: "org.example.probe.share", cert: cert)
        }
        throw Issue("unexpected local profile")
    }
    let localProvider = LocalCertificateProvider(
        team: team,
        teamTier: .paid,
        identity: Identity(key: privKey, cert: cert, p12Data: keyBundle),
        profilesByOriginalBundleID: [
            "org.example.probe": prof0Raw,
            "org.example.probe.share": prof1Raw
        ],
        profileParser: localParser
    )
    let localPlan = try localProvider.preparePlan(package: localPkg, device: device, allowDegradations: false)
    precondition(localPlan.canProceed && localPlan.providerKind == .localCertificate)
    let localMaterials = try localProvider.fulfill(plan: localPlan)
    let signedBundle = try localPkg.sign(plan: localPlan, materials: localMaterials, profileParser: localParser)
    precondition(signedBundle.integrity.verifiedMachOCount == 4)
    precondition(signedBundle.integrity.usedNativePageHash)
    precondition(signedBundle.components.count == 2)
    // On-demand IPA export with streaming SHA-256 + CRC verification (no second disk unpack!)
    let exportedIPA = try signedBundle.exportIPA(compressionLevel: 1)
    precondition(fm.fileExists(atPath: exportedIPA.path))
    signedBundle.cleanup()
    precondition(!fm.fileExists(atPath: localWork.path))

    // 2. AppleAccountProvider: partial-write recovery + NO duplicate preflight + 0-network CachedMaterialProvider!
    let vault = MemoryVault()
    vault.values["\(team).key"] = privKey
    vault.values["\(team).leaf"] = cert

    let mock = MockApplePortal(team: team, tierName: "Free Provisioning", cert: cert, udid: udid)
    mock.certs = [["certContent": cert]]
    mock.availableQuantity = nil // Unknown quota must still work cleanly!
    mock.failOnRegisterNumber = 2 // Fail on 2nd App ID registration to test partial-write recovery!

    let appleWork1 = root.appendingPathComponent("apple-work-1")
    try fm.createDirectory(at: appleWork1, withIntermediateDirectories: true)
    let applePkg1 = try Package(input: input, work: appleWork1)

    let rootMapped = "org.arca.a" + shortHash(team + "|org.example.probe")
    let extMapped = rootMapped + ".share"
    let profMap: [String: Data] = ["APPID_1": prof0Raw, "APPID_2": prof1Raw]
    mock.profilesByAppID = profMap
    let appleParser: (Data) throws -> Dict = { data in
        if data == prof0Raw {
            return makeSyntheticProfileDict(team: team, udid: udid, mappedBundle: rootMapped, cert: cert)
        }
        if data == prof1Raw {
            return makeSyntheticProfileDict(team: team, udid: udid, mappedBundle: extMapped, cert: cert)
        }
        throw Issue("unexpected apple profile")
    }

    let cache = ResourceCache()
    let subGuard = SubmissionGuard()
    let appleProvider = AppleAccountProvider(
        api: mock,
        vault: vault,
        accountFingerprint: "acct-A",
        cache: cache,
        guardLock: subGuard,
        forceOnlineRefresh: false,
        profileParser: appleParser
    )
    let cachedProvider = CachedMaterialProvider(upstream: appleProvider)

    // First preflight (unknown quota -> allowed, does NOT hard fail)
    let plan1 = try cachedProvider.preparePlan(package: applePkg1, device: device, allowDegradations: false)
    precondition(plan1.quotaState == .unknown(needed: 2, activeCount: 0, tier: .free))
    precondition(plan1.needsDevice)
    let preflightCalls1 = mock.callLog.count

    // First fulfill fails midway on 2nd register (1st register + device enroll already succeeded!)
    try rejects { _ = try cachedProvider.fulfill(plan: plan1) }
    // Verify NO duplicate preflight read calls happened during fulfill!
    let fulfillOps1 = mock.callLog.dropFirst(preflightCalls1).map { $0.op }
    precondition(!fulfillOps1.contains("teams") && !fulfillOps1.contains("certs") && !fulfillOps1.contains("devices"))
    precondition(fulfillOps1 == ["enroll", "register", "profile", "register"])

    // Recovery run: re-preflight sees device already enrolled (from ledger -> 0 listDevices call!) and 1st App ID + profile already cached!
    mock.failOnRegisterNumber = nil
    let beforeRecovery = mock.callLog.count
    let plan2 = try cachedProvider.preparePlan(package: applePkg1, device: device, allowDegradations: false)
    let recoveryPreflightOps = mock.callLog.dropFirst(beforeRecovery).map { $0.op }
    precondition(!recoveryPreflightOps.contains("teams"), "Team should come from cache")
    precondition(!recoveryPreflightOps.contains("devices"), "Enrolled device should come from ledger")
    precondition(!plan2.needsDevice && plan2.plans[0].existing == "APPID_1" && plan2.plans[1].existing == nil)
    precondition(plan2.cachedProfiles[rootMapped] == prof0Raw)

    let beforeFulfill2 = mock.callLog.count
    let mats2 = try cachedProvider.fulfill(plan: plan2)
    let fulfillOps2 = mock.callLog.dropFirst(beforeFulfill2).map { $0.op }
    // Only registers the 2nd App ID and downloads its profile — NEVER re-registers 1st!
    precondition(fulfillOps2 == ["register", "profile"])
    precondition(mats2.profiles.count == 2)

    // Double-submit guard MUST reject re-executing the same confirmed plan ID
    try rejects { _ = try appleProvider.fulfill(plan: plan2) }

    // 3. Warm Repeat Sign via CachedMaterialProvider: ZERO Apple/Anisette network requests!
    let callsBeforeWarm = mock.callLog.count
    let warmPlan = try cachedProvider.preparePlan(package: applePkg1, device: device, allowDegradations: false)
    precondition(warmPlan.providerKind == .cachedMaterial)
    let warmMats = try cachedProvider.fulfill(plan: warmPlan)
    precondition(warmMats.usedCache)
    precondition(mock.callLog.count == callsBeforeWarm, "Warm repeat sign MUST perform 0 network requests")

    // 4. Instant reversible extension toggle + in-place removal (SINGLE unpack!)
    let appleWork2 = root.appendingPathComponent("apple-work-2")
    try fm.createDirectory(at: appleWork2, withIntermediateDirectories: true)
    let applePkg2 = try Package(input: input, work: appleWork2)
    precondition(applePkg2.parts.count == 2 && applePkg2.images.count == 4)
    applePkg2.setExcludedExtensions(["Share.appex"])
    precondition(applePkg2.parts.count == 1 && applePkg2.images.count == 3)
    // Reversible toggle back -> still on disk without re-unpacking!
    applePkg2.setExcludedExtensions([])
    precondition(applePkg2.parts.count == 2 && applePkg2.images.count == 4)
    // Now exclude and apply in-place
    applePkg2.setExcludedExtensions(["Share.appex"])
    try applePkg2.applyExcludedExtensionsInPlace()
    precondition(applePkg2.parts.count == 1 && applePkg2.images.count == 3)
    precondition(!fm.fileExists(atPath: applePkg2.app.appendingPathComponent("PlugIns/Share.appex").path))
    // 5. Error 5405 on enroll MUST stop BEFORE certificate issuance, App ID registration, or profile creation!
    let mock5405 = MockApplePortal(team: team, tierName: "Free Provisioning", cert: cert, udid: udid)
    mock5405.certs = [] // No existing cert on team -> ensures enroll runs BEFORE issue!
    mock5405.deviceRowsOverride = [
        ["deviceNumber": "00008110-1111111111111111", "deviceClass": "iphone", "status": "c"],
        ["deviceNumber": "00008110-2222222222222222", "deviceClass": "iphone", "status": "c"]
    ]
    mock5405.enrollError = PortalError(
        op: "enroll",
        stage: .apple,
        code: 5405,
        readonly: false,
        httpCode: 200,
        resultString: "Your development team has reached the maximum number of registered iPhone devices."
    )
    let vault5405 = MemoryVault()
    let prov5405 = AppleAccountProvider(
        api: mock5405,
        vault: vault5405,
        accountFingerprint: "acct-5405",
        cache: ResourceCache(),
        guardLock: SubmissionGuard(),
        forceOnlineRefresh: true,
        profileParser: appleParser
    )
    let plan5405 = try prov5405.preparePlan(package: applePkg1, device: device, allowDegradations: false)
    precondition(plan5405.needsDevice && plan5405.registeredDeviceCount == 2)
    precondition(plan5405.summary.contains("团队已注册 2 台") && plan5405.summary.contains("5405"))
    let writesBefore5405 = mock5405.callLog.filter { $0.consent }.count
    precondition(writesBefore5405 == 0)
    try rejects { _ = try prov5405.fulfill(plan: plan5405) }
    let writeOps5405 = mock5405.callLog.filter { $0.consent }.map { $0.op }
    // ONLY enroll was attempted; issue (CSR), register (App ID), addGroup, and profile were NEVER called!
    precondition(writeOps5405 == ["enroll"], "5405 enroll failure must NOT consume cert/AppID/profile: \(writeOps5405)")

    // 6. Device matching tolerates hyphen/case/whitespace differences & enroll error 35 triggers read-only re-check (no write retry)
    let mock35 = MockApplePortal(team: team, tierName: "Free Provisioning", cert: cert, udid: udid)
    mock35.certs = [["certContent": cert]]
    mock35.deviceRowsOverride = [
        ["deviceNumber": "  00008110001a2b3c4d5e6f78 ", "deviceClass": "iphone", "status": "c"]
    ]
    let vault35 = MemoryVault()
    vault35.values["\(team).key"] = privKey
    vault35.values["\(team).leaf"] = cert
    let prov35 = AppleAccountProvider(
        api: mock35,
        vault: vault35,
        accountFingerprint: "acct-35",
        cache: ResourceCache(),
        guardLock: SubmissionGuard(),
        forceOnlineRefresh: true,
        profileParser: appleParser
    )
    let planNormalized = try prov35.preparePlan(package: applePkg1, device: device, allowDegradations: false)
    precondition(!planNormalized.needsDevice, "Normalized UDID comparison should recognize already-enrolled device")

    // Also test enroll returning code 35 when listDevices later confirms the device is present
    let mock35Race = MockApplePortal(team: team, tierName: "Free Provisioning", cert: cert, udid: udid)
    mock35Race.certs = [["certContent": cert]]
    mock35Race.profilesByAppID = profMap
    let vault35Race = MemoryVault()
    vault35Race.values["\(team).key"] = privKey
    vault35Race.values["\(team).leaf"] = cert
    let prov35Race = AppleAccountProvider(
        api: mock35Race,
        vault: vault35Race,
        accountFingerprint: "acct-35-race",
        cache: ResourceCache(),
        guardLock: SubmissionGuard(),
        forceOnlineRefresh: true,
        profileParser: appleParser
    )
    let planRace = try prov35Race.preparePlan(package: applePkg1, device: device, allowDegradations: false)
    precondition(planRace.needsDevice)
    mock35Race.enrolledDevices = [udid]
    mock35Race.enrollError = PortalError(op: "enroll", stage: .apple, code: 35, readonly: false)
    let matsRace = try prov35Race.fulfill(plan: planRace)
    precondition(matsRace.profiles.count == 2)
    let enrollCalls = mock35Race.callLog.filter { $0.op == "enroll" }.count
    precondition(enrollCalls == 1, "Must NEVER auto-retry enroll on code 35; read-only listDevices re-check only")

    print("[PASS] LocalCertificateProvider (offline), AppleAccountProvider recovery, 5405/35 enroll safety, 0-network cache & single-unpack in-place removal")
}

// MARK: - E. Multi-Run Reproducible Offline Micro-Benchmarks

func median(_ values: [Double]) -> Double {
    let s = values.sorted()
    guard !s.isEmpty else { return 0 }
    return s[s.count / 2]
}

func runOfflineBenchmarks(_ root: URL, _ input: URL, _ cert: Data, _ keyBundle: Data) throws {
    let runs = 5
    var unpackTimes = [Double]()
    var signTimes = [Double]()
    var verifyTimes = [Double]()
    var packTimes = [Double]()

    for r in 0..<runs {
        let dir = root.appendingPathComponent("bench-\(r)")
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { _ = try? fm.removeItem(at: dir) }

        let t0 = Date()
        let pkg = try Package(input: input, work: dir)
        unpackTimes.append(Date().timeIntervalSince(t0) * 1000)

        let t1 = Date()
        let done = keyBundle.withUnsafeBytes {
            p5_sign(pkg.app.path, root.path, 2, $0.bindMemory(to: UInt8.self).baseAddress, Int32(keyBundle.count))
        }
        try check(done == 1, "bench zsign")
        signTimes.append(Date().timeIntervalSince(t1) * 1000)

        let t2 = Date()
        for url in pkg.images {
            try Image(Data(contentsOf: url, options: .mappedIfSafe)).verify(cert)
        }
        verifyTimes.append(Date().timeIntervalSince(t2) * 1000)

        let t3 = Date()
        _ = try packVerifiedIPA(payloadRoot: pkg.root, workDir: dir, level: 1)
        packTimes.append(Date().timeIntervalSince(t3) * 1000)
    }

    // Native C++ zero-copy p5_verify_pages vs old Swift Data.subdata loop on 8 MiB (2,048 pages)
    let bigSize = 8 * 1024 * 1024
    let pageCount = bigSize / 4096
    var bigBuf = Data(count: bigSize)
    bigBuf.withUnsafeMutableBytes { ptr in
        let b = ptr.bindMemory(to: UInt8.self)
        for i in stride(from: 0, to: bigSize, by: 4096) {
            b[i] = UInt8(i & 0xff)
        }
    }
    var hashes = Data(count: pageCount * 32)
    for i in 0..<pageCount {
        let h = sha(bigBuf.subdata(in: i * 4096 ..< (i + 1) * 4096))
        hashes.replaceSubrange(i * 32 ..< (i + 1) * 32, with: h)
    }

    var nativePageMs = [Double]()
    var legacySwiftPageMs = [Double]()
    for _ in 0..<runs {
        let tn = Date()
        let ok = bigBuf.withUnsafeBytes { m in
            hashes.withUnsafeBytes { h -> Int32 in
                p5_verify_pages(
                    m.bindMemory(to: UInt8.self).baseAddress, Int32(bigSize), Int32(bigSize),
                    h.bindMemory(to: UInt8.self).baseAddress, Int32(pageCount)
                )
            }
        }
        precondition(ok == 1)
        nativePageMs.append(Date().timeIntervalSince(tn) * 1000)

        let ts = Date()
        for i in 0..<pageCount {
            let h = sha(bigBuf.subdata(in: i * 4096 ..< (i + 1) * 4096))
            precondition(h == hashes[i * 32 ..< (i + 1) * 32])
        }
        legacySwiftPageMs.append(Date().timeIntervalSince(ts) * 1000)
    }
    // Verify native page hash catches 1-bit tamper in last page!
    bigBuf[bigSize - 1] ^= 1
    let tamperedOK = bigBuf.withUnsafeBytes { m in
        hashes.withUnsafeBytes { h -> Int32 in
            p5_verify_pages(
                m.bindMemory(to: UInt8.self).baseAddress, Int32(bigSize), Int32(bigSize),
                h.bindMemory(to: UInt8.self).baseAddress, Int32(pageCount)
            )
        }
    }
    precondition(tamperedOK == 0, "Native page verify MUST reject 1-bit tamper")

    func fmt(_ arr: [Double]) -> String {
        String(format: "median=%.2f ms (min=%.2f, max=%.2f)", median(arr), arr.min() ?? 0, arr.max() ?? 0)
    }
    print("[BENCH] Fixture IPA (\(runs) runs):")
    print("  unpack: \(fmt(unpackTimes))")
    print("  sign:   \(fmt(signTimes))")
    print("  verify: \(fmt(verifyTimes))")
    print("  pack+stream-verify(L1): \(fmt(packTimes))")
    print("[BENCH] 8 MiB (2048 pages) CodeDirectory hashing (\(runs) runs):")
    print("  native C++ zero-copy p5_verify_pages: \(fmt(nativePageMs))")
    print("  legacy Swift Data.subdata loop:       \(fmt(legacySwiftPageMs))")
}

// MARK: - Main Test Runner

@main enum Suite {
    static func main() throws {
        let root = URL(fileURLWithPath: fm.currentDirectoryPath)
        try testAuthStateAndAnisetteIsolation()
        try testDeviceIdentityAndCaching()
        try testIPAImportAndPickerSession(root)
        try testQuotaAndPortalErrors()

        let cert = try Data(contentsOf: root.appendingPathComponent("leaf"))
        let privKey = try Data(contentsOf: root.appendingPathComponent("private.der"))
        let keyBundle = try Data(contentsOf: root.appendingPathComponent("bundle"))
        try testEntitlementsAndAppGroups(cert)

        // Legacy profile field completeness & Apple Root CA rejection
        var desc: Dict = [
            "TeamIdentifier": ["A"],
            "ApplicationIdentifierPrefix": ["A"],
            "ExpirationDate": Date().addingTimeInterval(60),
            "CreationDate": Date().addingTimeInterval(-60),
            "ProvisionedDevices": ["test"],
            "DeveloperCertificates": [cert],
            "Entitlements": [
                "application-identifier": "A.bundle",
                "com.apple.developer.team-identifier": "A",
                "get-task-allow": true,
                "keychain-access-groups": ["A.*"]
            ] as Dict
        ]
        _ = try validate(desc, team: "A", device: "test", bundle: "bundle", cert: cert)
        for k in Array(desc.keys) {
            var invalid = desc
            invalid.removeValue(forKey: k)
            try rejects { _ = try validate(invalid, team: "A", device: "test", bundle: "bundle", cert: cert) }
        }
        desc["ExpirationDate"] = Date().addingTimeInterval(-2)
        try rejects { _ = try validate(desc, team: "A", device: "test", bundle: "bundle", cert: cert) }
        try rejects { _ = try profile(Data(contentsOf: root.appendingPathComponent("0.profile"))) }

        // 7 unsafe ZIP defenses
        for i in 0...6 {
            let dir = root.appendingPathComponent("bad\(i)")
            try fm.createDirectory(at: dir, withIntermediateDirectories: false)
            precondition(p5_unpack("\(i).zip", dir.path) == 0)
        }
        print("[PASS] Seven unsafe ZIP cases rejected & untrusted profile root rejected")

        let input = root.appendingPathComponent("source.ipa")
        let original = try Data(contentsOf: input)

        // End-to-end providers, caching, recovery & offline LocalCertificateProvider
        try testProvidersCachingAndRecovery(root, input, cert, privKey, keyBundle)

        // Double arm64 signing, CMS, native page & special hashes, tamper, round-trip & source preservation
        let signWork = root.appendingPathComponent("double-sign-work")
        try fm.createDirectory(at: signWork, withIntermediateDirectories: true)
        let pkg = try Package(input: input, work: signWork)
        try pkg.checkRights()
        precondition(pkg.parts.count == 2 && pkg.images.count == 4)
        for _ in 1...2 {
            let done = keyBundle.withUnsafeBytes {
                p5_sign(pkg.app.path, root.path, 2, $0.bindMemory(to: UInt8.self).baseAddress, Int32(keyBundle.count))
            }
            try check(done == 1, "zsign")
            for url in pkg.images { try Image(Data(contentsOf: url)).verify(cert) }
            let embedded = try Data(contentsOf: pkg.parts[1].folder.appendingPathComponent("embedded.mobileprovision"))
            try check(try embedded == Data(contentsOf: root.appendingPathComponent("1.profile")), "wrong extension profile")
            var data = try Data(contentsOf: pkg.parts[0].executable)
            let image = try Image(data)
            guard let ent = image.slots[5], let der = image.slots[7] else { throw Issue("missing rights") }
            try image.verify(cert, files: [
                1: Data(contentsOf: pkg.app.appendingPathComponent("Info.plist")),
                3: Data(contentsOf: pkg.app.appendingPathComponent("_CodeSignature/CodeResources")),
                5: ent,
                7: der
            ])
            data[1024] ^= 1
            try rejects { try Image(data).verify(cert) }
        }
        let repacked = try repack(pkg.root, signWork)
        precondition(fm.fileExists(atPath: repacked.path))
        try check(try Data(contentsOf: input) == original, "input changed")
        print("[PASS] arm64 signed twice, CMS, native page & special hashes, tamper, streaming verified pack & source preservation")

        // Offline reproducible micro-benchmarks
        try runOfflineBenchmarks(root, input, cert, keyBundle)
    }
}
