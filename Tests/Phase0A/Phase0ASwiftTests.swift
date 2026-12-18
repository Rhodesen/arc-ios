import Foundation

// Phase 0A+ Host-Runnable Swift Reference Contract Suite (Synchronized 1:1 with Python Suite)
// NOTE: These are Reference Contract Model Tests (executable design specification).
// Passing these tests verifies the target contract design; it does NOT prove 1317a40 production code is safe.

enum IdentityTrustLevel: String, Codable, Equatable {
    case liveVerified          // Only with direct same-session install/crypto proof
    case recordedConsistent    // Historical receipt + single exact single-cert profile + portal active (NOT crypto live proof)
    case recordedWeak          // Multi-cert/multi-profile or legacy v1 missing leaf cert
    case unknown               // No receipt or live device read failed
    case conflicted            // Receipt contradicts observed state
}

enum RenewalAction: String, Equatable {
    case fastProfileSafeCleanup
    case fastProfileAdditiveOnly
    case blockedManualRequired
}

enum WriteStage: String, Equatable {
    case connecting
    case installing
    case readback
    case cleaning
}

enum ItemWriteState: String, Equatable {
    case confirmedSucceeded
    case confirmedFailed
    case unknownOutcome
    case notAttempted
    case cleanupFailed
}

struct ProfileScopeSpec: Equatable {
    let uuid: String
    let appIDPattern: String
    let appIDPrefix: String
    let teamID: String
    let certSHA256s: Set<String>
    let provisionedUDIDs: Set<String>
    let provisionsAllDevices: Bool
    let creationDate: Date
    let expirationDate: Date
    let authorizedAppGroups: Set<String>
    let authorizedKeychainGroups: Set<String>

    var isWildcard: Bool {
        appIDPattern.hasSuffix(".*") || appIDPattern == "*"
    }

    func matches(bundleID: String) -> Bool {
        let prefix = appIDPrefix + "."
        guard appIDPattern.hasPrefix(prefix) else { return false }
        let suffix = String(appIDPattern.dropFirst(prefix.count))
        if suffix == "*" { return !bundleID.isEmpty }
        if suffix.hasSuffix(".*") { return bundleID.hasPrefix(String(suffix.dropLast(1))) }
        return suffix == bundleID
    }

    func coversDevice(_ udid: String) -> Bool {
        if provisionsAllDevices { return true }
        let norm = udid.replacingOccurrences(of: "-", with: "").trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        return !norm.isEmpty && provisionedUDIDs.contains(norm)
    }

    func authorizesKeychainGroup(_ requested: String) -> Bool {
        authorizedKeychainGroups.contains { g in
            g == requested || (g.hasSuffix(".*") && requested.hasPrefix(String(g.dropLast(1))))
        }
    }
}

struct ObservedAppSpec: Equatable {
    let bundleID: String
    let version: String
    let build: String
    let teamID: String
    let appIDPrefix: String
    let requiredAppGroups: Set<String>
    let requiredKeychainGroups: Set<String>
    let extensionBundleIDs: [String]
}

struct SigningReceiptSpec: Equatable {
    let bundleID: String
    let teamID: String
    let appIDPrefix: String
    let leafCertSHA256: String?
    let installedVersion: String?
    let installedBuild: String?
}

struct CompatibilityResult: Equatable {
    let isCompatible: Bool
    let reasons: [String]
}

struct ItemOutcomeSpec: Equatable {
    let appBundleID: String
    let profileUUID: String
    let state: ItemWriteState
    let stage: WriteStage
    let rc: Int32
    let deviceUntouched: Bool
    let failedRemoveUUIDs: [String]
}

struct BatchWriteResultSpec: Equatable {
    let items: [ItemOutcomeSpec]
    var canRetryEntireBatch: Bool {
        !items.isEmpty && items.allSatisfy {
            $0.state == .confirmedFailed && $0.stage == .connecting && $0.deviceUntouched
        }
    }
}

struct LegacyV1Archive: Codable, Equatable {
    let mappedBundleID: String
    let originalBundleID: String
    let displayName: String
    let excludedExtensionFolders: [String]
    let allowDegradations: Bool
    let archivedAt: Date
    var generation: UUID?
    var sha256: String?
}

func assertTrue(_ cond: Bool, _ msg: String) {
    if !cond {
        fputs("FAIL: \(msg)\n", stderr)
        exit(1)
    }
}

func evaluateIdentityTrust(
    app: ObservedAppSpec,
    receipt: SigningReceiptSpec?,
    deviceProfiles: [ProfileScopeSpec]?,
    portalActiveCerts: Set<String>?,
    sameSessionDirectInstallCert: String? = nil
) -> IdentityTrustLevel {
    guard let deviceProfiles else { return .unknown }
    guard let receipt else { return .unknown }
    guard receipt.bundleID == app.bundleID,
          receipt.teamID == app.teamID,
          receipt.appIDPrefix == app.appIDPrefix else { return .conflicted }
    if let v = receipt.installedVersion, v != app.version { return .conflicted }
    if let b = receipt.installedBuild, b != app.build { return .conflicted }

    let matching = deviceProfiles.filter { $0.matches(bundleID: app.bundleID) }
    guard !matching.isEmpty else { return .unknown }

    if let direct = sameSessionDirectInstallCert,
       receipt.leafCertSHA256 == direct,
       matching.contains(where: { $0.certSHA256s.contains(direct) }) {
        return .liveVerified
    }
    guard let leaf = receipt.leafCertSHA256 else { return .recordedWeak }
    let allCerts = matching.reduce(into: Set<String>()) { $0.formUnion($1.certSHA256s) }
    guard allCerts.contains(leaf) else { return .conflicted }

    if matching.count == 1,
       !matching[0].isWildcard,
       matching[0].teamID == app.teamID,
       matching[0].appIDPrefix == app.appIDPrefix,
       matching[0].certSHA256s.count == 1,
       matching[0].certSHA256s.contains(leaf),
       let portal = portalActiveCerts,
       portal.contains(leaf) {
        return .recordedConsistent
    }
    return .recordedWeak
}

func evaluateCompatibility(
    app: ObservedAppSpec,
    candidate: ProfileScopeSpec,
    targetUDID: String,
    now: Date,
    expectedLeafCert: String? = nil,
    extensionProfiles: [String: ProfileScopeSpec] = [:]
) -> CompatibilityResult {
    var reasons: [String] = []
    if candidate.teamID != app.teamID { reasons.append("team_id_mismatch") }
    if candidate.appIDPrefix != app.appIDPrefix { reasons.append("app_id_prefix_mismatch") }
    if !candidate.matches(bundleID: app.bundleID) { reasons.append("bundle_id_mismatch") }
    if candidate.creationDate > now { reasons.append("profile_not_yet_valid") }
    if candidate.expirationDate <= now { reasons.append("profile_expired") }
    if !candidate.coversDevice(targetUDID) { reasons.append("missing_target_udid") }
    if let leaf = expectedLeafCert, !candidate.certSHA256s.contains(leaf) {
        reasons.append("missing_expected_leaf_cert")
    }
    for ag in app.requiredAppGroups where !candidate.authorizedAppGroups.contains(ag) && !candidate.authorizedAppGroups.contains("*") {
        reasons.append("missing_required_app_group:\(ag)")
    }
    for kc in app.requiredKeychainGroups where !candidate.authorizesKeychainGroup(kc) {
        reasons.append("missing_required_keychain_group:\(kc)")
    }
    for extID in app.extensionBundleIDs {
        guard let extP = extensionProfiles[extID] else {
            reasons.append("missing_extension_profile:\(extID)")
            continue
        }
        if !extID.hasPrefix(app.bundleID + ".") || extP.teamID != app.teamID || extP.appIDPrefix != app.appIDPrefix || !extP.matches(bundleID: extID) {
            reasons.append("extension_mismatch:\(extID)")
        }
        if extP.creationDate > now || extP.expirationDate <= now || !extP.coversDevice(targetUDID) {
            reasons.append("extension_invalid:\(extID)")
        }
        if let leaf = expectedLeafCert, !extP.certSHA256s.contains(leaf) {
            reasons.append("extension_missing_leaf:\(extID)")
        }
    }
    return CompatibilityResult(isCompatible: reasons.isEmpty, reasons: reasons)
}

func evaluateRenewalAction(trust: IdentityTrustLevel, compat: CompatibilityResult) -> RenewalAction {
    guard compat.isCompatible else { return .blockedManualRequired }
    switch trust {
    case .liveVerified, .recordedConsistent:
        return .fastProfileSafeCleanup
    case .recordedWeak:
        return .fastProfileAdditiveOnly
    case .unknown, .conflicted:
        return .blockedManualRequired
    }
}

func evaluateSafeCleanup(
    targetApp: ObservedAppSpec,
    oldProfiles: [ProfileScopeSpec],
    newProfile: ProfileScopeSpec,
    targetUDID: String,
    now: Date,
    preWriteUUIDs: Set<String>,
    postWriteReadbackUUIDs: Set<String>,
    ownedUUIDs: Set<String>,
    sharedOrInUseUUIDs: Set<String>
) -> Set<String> {
    guard !preWriteUUIDs.contains(newProfile.uuid),
          postWriteReadbackUUIDs.contains(newProfile.uuid) else { return [] }
    let compat = evaluateCompatibility(app: targetApp, candidate: newProfile, targetUDID: targetUDID, now: now)
    guard compat.isCompatible, !newProfile.isWildcard else { return [] }

    var removable = Set<String>()
    for old in oldProfiles {
        guard old.uuid != newProfile.uuid,
              ownedUUIDs.contains(old.uuid),
              !old.isWildcard,
              old.teamID == targetApp.teamID,
              old.appIDPrefix == targetApp.appIDPrefix,
              old.matches(bundleID: targetApp.bundleID),
              old.appIDPattern == newProfile.appIDPattern,
              newProfile.expirationDate > old.expirationDate,
              old.certSHA256s.isSubset(of: newProfile.certSHA256s),
              old.authorizedAppGroups.isSubset(of: newProfile.authorizedAppGroups),
              old.authorizedKeychainGroups.allSatisfy({ newProfile.authorizesKeychainGroup($0) }),
              !sharedOrInUseUUIDs.contains(old.uuid) else {
            continue
        }
        removable.insert(old.uuid)
    }
    return removable
}

func executeBatchContract(
    plan: [(String, String)],
    preWriteUUIDs: Set<String>,
    connectRC: Int32,
    installRCs: [Int32?],
    readbackOK: Bool,
    readbackUUIDs: Set<String>,
    cleanupFailed: [String: [String]] = [:]
) -> BatchWriteResultSpec {
    if connectRC != 0 {
        return BatchWriteResultSpec(items: plan.map {
            ItemOutcomeSpec(appBundleID: $0.0, profileUUID: $0.1, state: .confirmedFailed, stage: .connecting, rc: connectRC, deviceUntouched: true, failedRemoveUUIDs: [])
        })
    }
    var attempted: [(String, String, Int32)] = []
    var stoppedAt: Int? = nil
    for (idx, pair) in plan.enumerated() {
        guard let rc = installRCs[idx] else { stoppedAt = idx; break }
        attempted.append((pair.0, pair.1, rc))
        if rc != 0 { stoppedAt = idx + 1; break }
    }
    var out: [ItemOutcomeSpec] = []
    for (appID, uuid, rc) in attempted {
        let preexisted = preWriteUUIDs.contains(uuid)
        let observed = readbackUUIDs.contains(uuid)
        if rc == 0 {
            if !readbackOK || preexisted || !observed {
                out.append(ItemOutcomeSpec(appBundleID: appID, profileUUID: uuid, state: .unknownOutcome, stage: .readback, rc: 0, deviceUntouched: false, failedRemoveUUIDs: []))
            } else if let rmFail = cleanupFailed[appID], !rmFail.isEmpty {
                out.append(ItemOutcomeSpec(appBundleID: appID, profileUUID: uuid, state: .cleanupFailed, stage: .cleaning, rc: 0, deviceUntouched: false, failedRemoveUUIDs: rmFail))
            } else {
                out.append(ItemOutcomeSpec(appBundleID: appID, profileUUID: uuid, state: .confirmedSucceeded, stage: .cleaning, rc: 0, deviceUntouched: false, failedRemoveUUIDs: []))
            }
        } else if rc == 2 {
            let reconciled = readbackOK && observed && !preexisted
            out.append(ItemOutcomeSpec(appBundleID: appID, profileUUID: uuid, state: reconciled ? .confirmedSucceeded : .unknownOutcome, stage: reconciled ? .readback : .installing, rc: 2, deviceUntouched: false, failedRemoveUUIDs: []))
        } else {
            out.append(ItemOutcomeSpec(appBundleID: appID, profileUUID: uuid, state: .confirmedFailed, stage: .installing, rc: rc, deviceUntouched: false, failedRemoveUUIDs: []))
        }
    }
    if let s = stoppedAt, s < plan.count {
        for pair in plan[s...] {
            out.append(ItemOutcomeSpec(appBundleID: pair.0, profileUUID: pair.1, state: .notAttempted, stage: .installing, rc: 0, deviceUntouched: true, failedRemoveUUIDs: []))
        }
    }
    return BatchWriteResultSpec(items: out)
}

// --- Execute All Synchronized Adversarial Counterexamples ---
let now = Date()
let udid = "00008110-0011223344556677"
let normUDID = "000081100011223344556677"

func makeProfile(
    uuid: String, prefix: String, team: String, pattern: String, certs: Set<String>,
    udids: Set<String> = [normUDID], daysValid: Double = 7, createdOffset: Double = -300,
    appGroups: Set<String> = [], kcGroups: Set<String>? = nil
) -> ProfileScopeSpec {
    ProfileScopeSpec(
        uuid: uuid, appIDPattern: "\(prefix).\(pattern)", appIDPrefix: prefix, teamID: team,
        certSHA256s: certs, provisionedUDIDs: udids, provisionsAllDevices: false,
        creationDate: now.addingTimeInterval(createdOffset),
        expirationDate: now.addingTimeInterval(86400 * daysValid),
        authorizedAppGroups: appGroups,
        authorizedKeychainGroups: kcGroups ?? ["\(prefix).*"]
    )
}

// 1. Cross-app counterexample: old com.a vs new com.b (same T/P/Cert)
let appA = ObservedAppSpec(bundleID: "com.a", version: "1.0", build: "1", teamID: "T", appIDPrefix: "P", requiredAppGroups: [], requiredKeychainGroups: [], extensionBundleIDs: [])
let oldA = makeProfile(uuid: "UUID-OLD-A", prefix: "P", team: "T", pattern: "com.a", certs: ["A"], daysValid: 1)
let newB = makeProfile(uuid: "UUID-NEW-B", prefix: "P", team: "T", pattern: "com.b", certs: ["A"], daysValid: 2)
assertTrue(
    evaluateSafeCleanup(targetApp: appA, oldProfiles: [oldA], newProfile: newB, targetUDID: udid, now: now, preWriteUUIDs: ["UUID-OLD-A"], postWriteReadbackUUIDs: ["UUID-OLD-A", "UUID-NEW-B"], ownedUUIDs: ["UUID-OLD-A"], sharedOrInUseUUIDs: []).isEmpty,
    "Cross-app new com.b MUST NOT delete old com.a"
)
let recA = SigningReceiptSpec(bundleID: "com.a", teamID: "T", appIDPrefix: "P", leafCertSHA256: "A", installedVersion: "1.0", installedBuild: "1")
let trustA = evaluateIdentityTrust(app: appA, receipt: recA, deviceProfiles: [oldA], portalActiveCerts: ["A"])
assertTrue(trustA == .recordedConsistent, "Historical receipt + single cert is recordedConsistent, NOT liveVerified")
let compatB = evaluateCompatibility(app: appA, candidate: newB, targetUDID: udid, now: now, expectedLeafCert: "A")
assertTrue(!compatB.isCompatible && compatB.reasons.contains("bundle_id_mismatch"), "com.b must fail compatibility for com.a")
assertTrue(evaluateRenewalAction(trust: trustA, compat: compatB) == .blockedManualRequired, "Incompatible profile must block renewal")

// 2. Different Team, different Prefix, expired, not-yet-valid, missing UDID, missing entitlements, extension mismatch
let otherTeam = makeProfile(uuid: "U2", prefix: "TB", team: "TB", pattern: "com.a", certs: ["A"])
assertTrue(!evaluateCompatibility(app: appA, candidate: otherTeam, targetUDID: udid, now: now).isCompatible, "Different team must fail")

let appLegacy = ObservedAppSpec(bundleID: "com.leg", version: "1.0", build: "1", teamID: "TNEW", appIDPrefix: "POLD", requiredAppGroups: ["group.x"], requiredKeychainGroups: ["POLD.kc"], extensionBundleIDs: ["com.leg.ext"])
let badPrefix = makeProfile(uuid: "U3", prefix: "TNEW", team: "TNEW", pattern: "com.leg", certs: ["A"])
assertTrue(evaluateCompatibility(app: appLegacy, candidate: badPrefix, targetUDID: udid, now: now).reasons.contains("app_id_prefix_mismatch"), "Different prefix must fail")

let expiredP = makeProfile(uuid: "U4", prefix: "P", team: "T", pattern: "com.a", certs: ["A"], daysValid: -1, createdOffset: -100000)
let futureP = makeProfile(uuid: "U5", prefix: "P", team: "T", pattern: "com.a", certs: ["A"], daysValid: 7, createdOffset: 3600)
let noUDIDP = makeProfile(uuid: "U6", prefix: "P", team: "T", pattern: "com.a", certs: ["A"], udids: ["OTHER"])
assertTrue(evaluateCompatibility(app: appA, candidate: expiredP, targetUDID: udid, now: now).reasons.contains("profile_expired"), "Expired profile must fail")
assertTrue(evaluateCompatibility(app: appA, candidate: futureP, targetUDID: udid, now: now).reasons.contains("profile_not_yet_valid"), "Future profile must fail")
assertTrue(evaluateCompatibility(app: appA, candidate: noUDIDP, targetUDID: udid, now: now).reasons.contains("missing_target_udid"), "Missing UDID must fail")

let lackingEnt = makeProfile(uuid: "U7", prefix: "POLD", team: "TNEW", pattern: "com.leg", certs: ["A"], appGroups: [], kcGroups: ["POLD.other"])
let extGood = makeProfile(uuid: "U8", prefix: "POLD", team: "TNEW", pattern: "com.leg.ext", certs: ["A"])
let resLack = evaluateCompatibility(app: appLegacy, candidate: lackingEnt, targetUDID: udid, now: now, extensionProfiles: ["com.leg.ext": extGood])
assertTrue(!resLack.isCompatible && resLack.reasons.contains("missing_required_app_group:group.x"), "Missing App Group must fail")

let mainOK = makeProfile(uuid: "U9", prefix: "POLD", team: "TNEW", pattern: "com.leg", certs: ["A"], appGroups: ["group.x"], kcGroups: ["POLD.kc"])
let extBad = makeProfile(uuid: "U10", prefix: "POLD", team: "TNEW", pattern: "com.other.ext", certs: ["A"])
assertTrue(!evaluateCompatibility(app: appLegacy, candidate: mainOK, targetUDID: udid, now: now, extensionProfiles: ["com.leg.ext": extBad]).isCompatible, "Mismatched extension must fail")

// 3. Shared, wildcard old, wildcard new vs exact old, preexisting new UUID
let oldWC = makeProfile(uuid: "UUID-WC", prefix: "P", team: "T", pattern: "*", certs: ["A"], daysValid: 1)
let oldShared = makeProfile(uuid: "UUID-SH", prefix: "P", team: "T", pattern: "com.a", certs: ["A"], daysValid: 1)
let newExact = makeProfile(uuid: "UUID-NEW-A", prefix: "P", team: "T", pattern: "com.a", certs: ["A"], daysValid: 7)
let newWC = makeProfile(uuid: "UUID-NEW-WC", prefix: "P", team: "T", pattern: "*", certs: ["A"], daysValid: 7)
assertTrue(
    evaluateSafeCleanup(targetApp: appA, oldProfiles: [oldA, oldWC, oldShared], newProfile: newExact, targetUDID: udid, now: now, preWriteUUIDs: ["UUID-OLD-A", "UUID-WC", "UUID-SH"], postWriteReadbackUUIDs: ["UUID-OLD-A", "UUID-WC", "UUID-SH", "UUID-NEW-A"], ownedUUIDs: ["UUID-OLD-A", "UUID-WC", "UUID-SH"], sharedOrInUseUUIDs: ["UUID-SH"]) == ["UUID-OLD-A"],
    "Must preserve wildcard old and multi-app shared old"
)
assertTrue(
    evaluateSafeCleanup(targetApp: appA, oldProfiles: [oldA], newProfile: newWC, targetUDID: udid, now: now, preWriteUUIDs: ["UUID-OLD-A"], postWriteReadbackUUIDs: ["UUID-OLD-A", "UUID-NEW-WC"], ownedUUIDs: ["UUID-OLD-A"], sharedOrInUseUUIDs: []).isEmpty,
    "New wildcard must not delete exact old profile"
)
assertTrue(
    evaluateSafeCleanup(targetApp: appA, oldProfiles: [oldA], newProfile: newExact, targetUDID: udid, now: now, preWriteUUIDs: ["UUID-OLD-A", "UUID-NEW-A"], postWriteReadbackUUIDs: ["UUID-OLD-A", "UUID-NEW-A"], ownedUUIDs: ["UUID-OLD-A"], sharedOrInUseUUIDs: []).isEmpty,
    "Preexisting new UUID makes readback inconclusive and must block cleanup"
)

// 4. Multi-cert same-version external overwrite + live read failure Fail-Closed
let multiP = makeProfile(uuid: "UUID-AB", prefix: "P", team: "T", pattern: "com.a", certs: ["A", "B"])
assertTrue(evaluateIdentityTrust(app: appA, receipt: recA, deviceProfiles: [multiP], portalActiveCerts: ["A", "B"]) == .recordedWeak, "Multi-cert cannot rule out external overwrite")
assertTrue(evaluateIdentityTrust(app: appA, receipt: recA, deviceProfiles: nil, portalActiveCerts: ["A"]) == .unknown, "Live read failure must fail closed")

// 5. Stage-aware rc=17, N-th timeout, cleanup failure, readback failure
let batchPlan = [("com.a", "UA"), ("com.b", "UB"), ("com.c", "UC")]
let bConn17 = executeBatchContract(plan: batchPlan, preWriteUUIDs: [], connectRC: 17, installRCs: [], readbackOK: false, readbackUUIDs: [])
assertTrue(bConn17.canRetryEntireBatch, "Connect-stage rc=17 has deviceUntouched=true")
let bFirst17 = executeBatchContract(plan: batchPlan, preWriteUUIDs: [], connectRC: 0, installRCs: [17, nil, nil], readbackOK: true, readbackUUIDs: [])
assertTrue(!bFirst17.canRetryEntireBatch && bFirst17.items[1].state == .notAttempted, "First install rc=17 must not blind-retry")
let bPartialTimeout = executeBatchContract(plan: batchPlan, preWriteUUIDs: [], connectRC: 0, installRCs: [0, 2, nil], readbackOK: true, readbackUUIDs: ["UA"], cleanupFailed: ["com.a": ["UOLD"]])
assertTrue(bPartialTimeout.items[0].state == .cleanupFailed && bPartialTimeout.items[1].state == .unknownOutcome && bPartialTimeout.items[2].state == .notAttempted, "Granular batch state must preserve all states simultaneously")
let bReadbackFail = executeBatchContract(plan: [("com.a", "UA")], preWriteUUIDs: [], connectRC: 0, installRCs: [0], readbackOK: false, readbackUUIDs: [])
assertTrue(bReadbackFail.items[0].state == .unknownOutcome, "Readback failure must remain unknownOutcome")

// 6. Legacy v1 archive round-trip & weak trust
let v1Data = """
{"mappedBundleID":"com.arca.app","originalBundleID":"com.arca.app","displayName":"Arca","excludedExtensionFolders":[],"allowDegradations":false,"archivedAt":756000000}
""".data(using: .utf8)!
let decoded = try JSONDecoder().decode(LegacyV1Archive.self, from: v1Data)
assertTrue(decoded.mappedBundleID == "com.arca.app" && decoded.sha256 == nil, "Legacy v1 manifest must decode cleanly")
let legacyRec = SigningReceiptSpec(bundleID: "com.a", teamID: "T", appIDPrefix: "P", leafCertSHA256: nil, installedVersion: nil, installedBuild: nil)
assertTrue(evaluateIdentityTrust(app: appA, receipt: legacyRec, deviceProfiles: [oldA], portalActiveCerts: ["A"]) == .recordedWeak, "Legacy v1 without leaf cert must be recordedWeak")

print("Phase0ASwiftTests: ALL PASSED")
