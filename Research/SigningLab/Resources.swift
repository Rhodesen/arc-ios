import Foundation

typealias Dict = [String: Any]
struct Issue: Error {
    let text: String
    init(_ message: String) { text = message }
}
func check(_ valid: Bool, _ message: String) throws {
    if !valid { throw Issue(message) }
}
func parsed(_ data: Data) throws -> Dict {
    guard let result = try PropertyListSerialization.propertyList(from: data, format: nil) as? Dict else {
        throw Issue("属性列表无效")
    }
    return result
}
func xml(_ dict: Dict) throws -> Data {
    try PropertyListSerialization.data(fromPropertyList: dict, format: .xml, options: 0)
}
func sha(_ data: Data) -> Data {
    var digest = [UInt8](repeating: 0, count: 32)
    data.withUnsafeBytes { p5_sha($0.bindMemory(to: UInt8.self).baseAddress, Int32(data.count), &digest) }
    return Data(digest)
}
func shortHash(_ s: String) -> String {
    sha(Data(s.utf8)).prefix(10).map { String(format: "%02x", $0) }.joined()
}
func buffer(_ limit: Int, _ action: (UnsafeMutablePointer<UInt8>, Int32) -> Int32) throws -> Data {
    var b = Data(count: limit)
    let n = b.withUnsafeMutableBytes { action($0.bindMemory(to: UInt8.self).baseAddress!, Int32(limit)) }
    try check(n > 0 && n <= limit, "加密材料或描述文件签名无法验证")
    b.count = Int(n)
    return b
}
func profile(_ data: Data) throws -> Dict {
    try check(!data.isEmpty && data.count <= 4_194_304, "描述文件长度无效")
    return try parsed(buffer(4_194_304) { out, cap in
        data.withUnsafeBytes { p5_profile($0.bindMemory(to: UInt8.self).baseAddress, Int32(data.count), out, cap) }
    })
}
func validLeaf(_ key: Data, _ cert: Data) -> Bool {
    key.withUnsafeBytes { k in
        cert.withUnsafeBytes { c in
            p5_match(k.bindMemory(to: UInt8.self).baseAddress, Int32(key.count),
                     c.bindMemory(to: UInt8.self).baseAddress, Int32(cert.count)) == 1
        }
    }
}
func bytes(_ value: Any?) -> Data? {
    if let d = value as? Data { return d }
    if let s = value as? String { return Data(base64Encoded: s, options: .ignoreUnknownCharacters) }
    return nil
}

protocol Vault {
    func read(_ id: String) throws -> Data?
    func store(_ data: Data, _ id: String) throws
}

protocol DeveloperAPI {
    func call(_ op: String, _ team: String, _ args: Dict, _ consent: Bool) throws -> Dict
}

struct CertificateQuota: Error {}

final class Portal: DeveloperAPI {
    private let lock = NSLock()
    private var saved: Dict
    private var _metrics = PortalMetrics()
    private let onRecordUpdated: ((Dict) -> Void)?

    init(saved: Dict, onRecordUpdated: ((Dict) -> Void)? = nil) {
        self.saved = saved
        self.onRecordUpdated = onRecordUpdated
    }

    var metrics: PortalMetrics {
        lock.lock()
        defer { lock.unlock() }
        return _metrics
    }

    var accountFingerprint: String {
        lock.lock()
        let origin = saved["origin"] as? String ?? ""
        let adsid = saved["adsid"] as? String ?? ""
        lock.unlock()
        return shortHash(origin + "|" + adsid)
    }

    static func cancelActive() {
        arca_portal_cancel()
    }

    static func invalidateSession() {
        arca_portal_invalidate()
    }

    func call(_ op: String, _ team: String, _ args: Dict, _ consent: Bool) throws -> Dict {
        lock.lock()
        let currentSaved = saved
        lock.unlock()

        let input: Dict = [
            "op": op,
            "team": team,
            "params": try xml(args).base64EncodedString(),
            "saved": currentSaved,
            "confirmed": consent
        ]
        let data = try JSONSerialization.data(withJSONObject: input)
        guard let p = String(decoding: data, as: UTF8.self).withCString({ arca_portal($0) }) else {
            throw PortalError(op: op, stage: .policy, code: 0, readonly: !consent)
        }
        defer { arca_free(p) }
        guard let obj = try JSONSerialization.jsonObject(with: Data(bytes: p, count: strlen(p))) as? Dict else {
            throw PortalError(op: op, stage: .parse, code: 0, readonly: !consent)
        }
        if let n = obj["error"] as? Int {
            let stageRaw = obj["stage"] as? String ?? "unknown"
            let stage = PortalStage(rawValue: stageRaw) ?? .unknown
            let readonly = (obj["readonly"] as? Bool) ?? !consent
            let httpCode = obj["httpCode"] as? Int
            let resultString = obj["resultString"] as? String
            let userString = obj["userString"] as? String
            let validation = obj["validation"] as? [String] ?? []
            let err = PortalError(
                op: op,
                stage: stage,
                code: n,
                readonly: readonly,
                httpCode: httpCode,
                resultString: resultString,
                userString: userString,
                validationMessages: validation
            )
            if err.isCertificateQuota { throw CertificateQuota() }
            throw err
        }
        if let m = obj["metrics"] as? Dict {
            lock.lock()
            _metrics.anisetteCalls = m["anisette_calls"] as? Int ?? _metrics.anisetteCalls
            _metrics.anisetteCacheHits = m["anisette_cache_hits"] as? Int ?? _metrics.anisetteCacheHits
            _metrics.appleCalls = m["apple_calls"] as? Int ?? _metrics.appleCalls
            lock.unlock()
        }
        if let rec = obj["record"] as? Dict {
            lock.lock()
            var updated = saved
            updated["record"] = rec
            saved = updated
            lock.unlock()
            onRecordUpdated?(updated)
        }
        guard let raw = bytes(obj["result"]) else {
            throw PortalError(op: op, stage: .parse, code: 0, readonly: !consent)
        }
        return try parsed(raw)
    }
}

struct TargetID: Equatable {
    let original: String
    let mapped: String
    let existing: String?
}

struct PlannedIDsResult: Equatable {
    let plans: [TargetID]
    let quotaState: AppIDQuotaState
}

func planIDsWithQuota(
    team: String,
    bundles: [String],
    response: Dict,
    tier: TeamTier = .unknown,
    ledger: [String: String] = [:],
    now: Date = Date()
) throws -> PlannedIDsResult {
    guard let root = bundles.first, let rows = response["appIds"] as? [Dict] else {
        throw Issue("未获取 App IDs")
    }
    try check(Set(bundles).count == bundles.count, "Bundle ID 重复")
    let prefix = "org.arca.a" + shortHash(team + "|" + root)
    let plans = try bundles.map { id -> TargetID in
        try check(
            (id == root || id.hasPrefix(root + "."))
                && id.utf8.count <= 255
                && id.range(of: "^[A-Za-z0-9-]+([.][A-Za-z0-9-]+)+$", options: .regularExpression) != nil,
            "扩展标识与主应用不一致"
        )
        let mapped = prefix + id.dropFirst(root.count)
        try check(mapped.count <= 255, "映射标识过长")
        let matches = rows.filter { ($0["identifier"] as? String) == mapped }
        let found = matches.first?["appIdId"] as? String
        try check(matches.isEmpty || (matches.count == 1 && found?.isEmpty == false), "注册记录不完整")
        if let date = matches.first?["expirationDate"] as? Date {
            try check(date > now, "已有 App ID 已过期，请等待 Apple 刷新额度")
        }
        return TargetID(original: id, mapped: mapped, existing: found)
    }

    let needed = plans.filter { $0.existing == nil }.count
    let reused = plans.count - needed
    let quotaState: AppIDQuotaState
    if needed == 0 {
        quotaState = .noNewRegistrationNeeded(reused: reused)
    } else if let available = response["availableQuantity"] as? Int {
        if needed <= available {
            quotaState = .sufficient(needed: needed, available: available)
        } else {
            quotaState = .exhausted(needed: needed, available: available)
        }
    } else {
        quotaState = .unknown(needed: needed, activeCount: rows.count, tier: tier)
    }
    return PlannedIDsResult(plans: plans, quotaState: quotaState)
}

/// Backward-compatible wrapper preserving strict quota blocking when exhausted,
/// while supporting unknown quota (missing availableQuantity is NOT treated as zero).
func planIDs(team: String, bundles: [String], response: Dict, now: Date = Date()) throws -> [TargetID] {
    let result = try planIDsWithQuota(team: team, bundles: bundles, response: response, tier: .unknown, now: now)
    if case .exhausted(let needed, let available) = result.quotaState {
        throw Issue("需 \(needed) 个 App IDs，剩余 \(available)，未写入")
    }
    return result.plans
}

struct Identity {
    let key: Data
    let cert: Data
    let p12Data: Data?

    init(key: Data, cert: Data, p12Data: Data? = nil) {
        self.key = key
        self.cert = cert
        self.p12Data = p12Data
    }

    var signingKeyMaterial: Data { p12Data ?? key }
}

/// Backward-compatible single-component profile validator (delegates to EntitlementEngine).
func validate(_ dict: Dict, team: String, device: String, bundle: String, cert: Data) throws -> Dict {
    let (ent, _) = try EntitlementEngine.buildSignedEntitlements(
        profileDict: dict,
        team: team,
        device: device,
        mappedBundleID: bundle,
        cert: cert,
        componentPlan: nil,
        allowDegradations: false
    )
    return ent
}

// MARK: - Partial-Write Recovery Ledger & Resource Caches

struct PartialWriteLedger: Codable {
    var registeredAppIDs: [String: String] = [:] // mappedBundleID -> appIdId
    var createdGroups: [String: String] = [:]    // mappedGroupID -> applicationGroupId
    var enrolledDevices: [String] = []           // lowercase UDIDs confirmed enrolled
    var updatedAt: Date = Date()

    static func storageKey(team: String) -> String { "ledger.\(team).v1" }

    static func load(team: String, from vault: Vault) -> PartialWriteLedger {
        guard let data = try? vault.read(storageKey(team: team)),
              !data.isEmpty,
              let decoded = try? JSONDecoder().decode(PartialWriteLedger.self, from: data) else {
            return PartialWriteLedger()
        }
        return decoded
    }

    func save(team: String, in vault: Vault) {
        var copy = self
        copy.updatedAt = Date()
        if let data = try? JSONEncoder().encode(copy) {
            _ = try? vault.store(data, Self.storageKey(team: team))
        }
    }
}

struct CachedTeamRecord: Codable, Equatable {
    let accountFingerprint: String
    let teamID: String
    let tier: TeamTier
    let cachedAt: Date
}

final class ResourceCache {
    private let lock = NSLock()
    private var teamRecord: CachedTeamRecord?
    private let teamTTL: TimeInterval = 600 // 10 min

    static let teamStorageKey = "cache.team.v1"

    func loadTeam(accountFingerprint: String, vault: Vault, now: Date = Date()) -> CachedTeamRecord? {
        lock.lock()
        if let mem = teamRecord,
           mem.accountFingerprint == accountFingerprint,
           now.timeIntervalSince(mem.cachedAt) < teamTTL {
            lock.unlock()
            return mem
        }
        lock.unlock()

        guard let data = try? vault.read(Self.teamStorageKey),
              !data.isEmpty,
              let stored = try? JSONDecoder().decode(CachedTeamRecord.self, from: data),
              stored.accountFingerprint == accountFingerprint,
              now.timeIntervalSince(stored.cachedAt) < teamTTL else {
            return nil
        }
        lock.lock()
        teamRecord = stored
        lock.unlock()
        return stored
    }

    func saveTeam(_ record: CachedTeamRecord, vault: Vault) {
        lock.lock()
        teamRecord = record
        lock.unlock()
        if let data = try? JSONEncoder().encode(record) {
            _ = try? vault.store(data, Self.teamStorageKey)
        }
    }

    func invalidate(vault: Vault) {
        lock.lock()
        teamRecord = nil
        lock.unlock()
        _ = try? vault.store(Data(), Self.teamStorageKey)
    }
}

// MARK: - AppleAccountProvider & CachedMaterialProvider

final class AppleAccountProvider: SigningMaterialProvider {
    let kind: MaterialProviderKind = .appleAccount
    let api: DeveloperAPI
    let vault: Vault
    let accountFingerprint: String
    let cache: ResourceCache
    let guardLock: SubmissionGuard
    let forceOnlineRefresh: Bool
    let profileParser: (Data) throws -> Dict

    init(
        api: DeveloperAPI,
        vault: Vault,
        accountFingerprint: String = "default",
        cache: ResourceCache = ResourceCache(),
        guardLock: SubmissionGuard = SubmissionGuard(),
        forceOnlineRefresh: Bool = false,
        profileParser: @escaping (Data) throws -> Dict = profile
    ) {
        self.api = api
        self.vault = vault
        self.accountFingerprint = accountFingerprint
        self.cache = cache
        self.guardLock = guardLock
        self.forceOnlineRefresh = forceOnlineRefresh
        self.profileParser = profileParser
    }

    private func read(_ name: String, _ team: String, _ args: Dict = [:]) throws -> Dict {
        try api.call(name, team, args, false)
    }

    private func certificates(_ team: String) throws -> [Dict] {
        guard let items = try read("certs", team)["certificates"] as? [Dict] else {
            throw Issue("证书列表缺失")
        }
        return items
    }

    private func matchLocalOrRemote(_ items: [Dict], _ team: String) throws -> Identity? {
        guard let key = try vault.read(team + ".key") else { return nil }
        var candidates = items.compactMap { bytes($0["certContent"]) }
        if let prior = try vault.read(team + ".leaf"),
           items.contains(where: { bytes($0["certContent"]) == prior }) {
            candidates.insert(prior, at: 0)
        }
        guard let cert = candidates.first(where: { validLeaf(key, $0) }) else { return nil }
        return Identity(key: key, cert: cert)
    }

    private func resolveTeam() throws -> (String, TeamTier) {
        if !forceOnlineRefresh,
           let cached = cache.loadTeam(accountFingerprint: accountFingerprint, vault: vault) {
            return (cached.teamID, cached.tier)
        }
        guard let teams = try read("teams", "")["teams"] as? [Dict],
              teams.count == 1,
              let team = teams[0]["teamId"] as? String,
              !team.isEmpty else {
            throw Issue("需要可唯一确定的开发者团队，未写入")
        }
        let tier = TeamTier.detect(from: teams[0])
        cache.saveTeam(
            CachedTeamRecord(accountFingerprint: accountFingerprint, teamID: team, tier: tier, cachedAt: Date()),
            vault: vault
        )
        return (team, tier)
    }

    private static func udidMatches(_ remote: String?, target: String) -> Bool {
        guard let raw = remote else { return false }
        let a = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let b = target.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if a.isEmpty || b.isEmpty { return false }
        if a == b { return true }
        let aNoDash = a.replacingOccurrences(of: "-", with: "")
        let bNoDash = b.replacingOccurrences(of: "-", with: "")
        return !aNoDash.isEmpty && aNoDash == bNoDash
    }

    private static func summarizeDevices(_ devices: [Dict]) -> (count: Int, summary: String) {
        guard !devices.isEmpty else { return (0, "团队当前 0 台已注册设备") }
        var byClass = [String: Int]()
        for d in devices {
            let cls = ((d["deviceClass"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)).flatMap { $0.isEmpty ? nil : $0 } ?? "other"
            byClass[cls, default: 0] += 1
        }
        let breakdown = byClass.keys.sorted().map { "\($0):\(byClass[$0] ?? 0)" }.joined(separator: ", ")
        return (devices.count, "团队已注册 \(devices.count) 台（\(breakdown)）")
    }

    func preparePlan(
        package: Package,
        device: ResolvedDevice,
        allowDegradations: Bool
    ) throws -> SigningPlan {
        try check(!device.udid.isEmpty && DeviceUDID.isValid(device.udid), "本机 UDID 无效")
        let (team, tier) = try resolveTeam()
        let ledger = PartialWriteLedger.load(team: team, from: vault)

        let certs = try certificates(team)
        let identity = try matchLocalOrRemote(certs, team)

        let idsResp = try read("ids", team)
        let bundles = package.parts.map { $0.id }
        let planned = try planIDsWithQuota(
            team: team,
            bundles: bundles,
            response: idsResp,
            tier: tier,
            ledger: ledger.registeredAppIDs
        )
        let allIDs = idsResp["appIds"] as? [Dict] ?? []

        // Device enrollment check: skip listDevices if ledger already confirms this (team, udid) and not forced
        let udidLower = device.udid.lowercased()
        let needsDevice: Bool
        let registeredDeviceCount: Int
        let registeredDeviceSummary: String
        if !forceOnlineRefresh && ledger.enrolledDevices.contains(udidLower) {
            needsDevice = false
            registeredDeviceCount = 0
            registeredDeviceSummary = "本地账本已确认注册"
        } else {
            guard let devices = try read("devices", team)["devices"] as? [Dict] else {
                throw Issue("设备列表未返回")
            }
            let stats = Self.summarizeDevices(devices)
            registeredDeviceCount = stats.count
            registeredDeviceSummary = stats.summary
            let matchedRow = devices.first { Self.udidMatches($0["deviceNumber"] as? String, target: device.udid) }
            if let matchedRow {
                let status = (matchedRow["status"] as? String)?.lowercased()
                try check(status == nil || status == "c" || status == "enabled", "本机在 Apple 团队中处于禁用状态（status=\(status ?? "")），无法直接使用")
                needsDevice = false
                var updated = ledger
                if !updated.enrolledDevices.contains(udidLower) {
                    updated.enrolledDevices.append(udidLower)
                    updated.save(team: team, in: vault)
                }
            } else {
                needsDevice = true
            }
        }

        // Semantic entitlements analysis
        let entReport = try package.analyzeEntitlements(team: team, tier: tier)

        // Query App Groups ONLY if needed
        var existingGroups = [String: String]()
        if !entReport.appGroupMappings.isEmpty {
            let groupResp = try read("groups", team)
            let rows = groupResp["applicationGroupList"] as? [Dict] ?? []
            for row in rows {
                if let ident = row["identifier"] as? String,
                   let gid = row["applicationGroup"] as? String,
                   !ident.isEmpty, !gid.isEmpty {
                    existingGroups[ident] = gid
                }
            }
        }

        // Check local cached profiles FIRST; only query listProvisioningProfiles if needed
        var cachedProfiles = [String: Data]()
        if let identity {
            var missingExisting = [TargetID]()
            for (i, p) in planned.plans.enumerated() where p.existing != nil {
                let compPlan = entReport.componentPlans.indices.contains(i) ? entReport.componentPlans[i] : nil
                if let local = try vault.read(team + "." + p.mapped) {
                    do {
                        _ = try EntitlementEngine.buildSignedEntitlements(
                            profileDict: try profileParser(local),
                            team: team,
                            device: device.udid,
                            mappedBundleID: p.mapped,
                            cert: identity.cert,
                            componentPlan: compPlan,
                            allowDegradations: allowDegradations
                        )
                        cachedProfiles[p.mapped] = local
                        continue
                    } catch {
                        // Local cached profile invalid/expired/missing new capabilities -> check remote
                    }
                }
                missingExisting.append(p)
            }
            if !missingExisting.isEmpty {
                let listed = try read("profiles", team, ["includeTeamProfiles": true])["provisioningProfiles"] as? [Dict] ?? []
                for p in missingExisting {
                    guard let idx = planned.plans.firstIndex(of: p) else { continue }
                    let compPlan = entReport.componentPlans.indices.contains(idx) ? entReport.componentPlans[idx] : nil
                    for row in listed where (row["appIdId"] as? String) == p.existing || (row["bundleIdentifier"] as? String) == p.mapped {
                        guard let data = bytes(row["encodedProfile"]) else { continue }
                        do {
                            _ = try EntitlementEngine.buildSignedEntitlements(
                                profileDict: try profileParser(data),
                                team: team,
                                device: device.udid,
                                mappedBundleID: p.mapped,
                                cert: identity.cert,
                                componentPlan: compPlan,
                                allowDegradations: allowDegradations
                            )
                            cachedProfiles[p.mapped] = data
                            _ = try? vault.store(data, team + "." + p.mapped)
                            break
                        } catch { continue }
                    }
                }
            }
        }

        return SigningPlan(
            id: UUID(),
            createdAt: Date(),
            expiresAt: Date().addingTimeInterval(600),
            providerKind: .appleAccount,
            accountFingerprint: accountFingerprint,
            team: team,
            teamTier: tier,
            device: device.udid,
            deviceSource: device.source,
            ipaSHA256: package.ipaSHA256,
            rootBundleID: package.parts[0].id,
            appDisplayName: package.displayName,
            plans: planned.plans,
            keptExtensions: package.keptExtensions,
            removedExtensions: package.removedExtensions,
            entitlementReport: entReport,
            allowDegradations: allowDegradations,
            identity: identity,
            needsDevice: needsDevice,
            registeredDeviceCount: registeredDeviceCount,
            registeredDeviceSummary: registeredDeviceSummary,
            quotaState: planned.quotaState,
            cachedProfiles: cachedProfiles,
            existingGroupsByIdentifier: existingGroups,
            certCount: certs.count,
            registeredIDCount: allIDs.count,
            availableQuantity: idsResp["availableQuantity"] as? Int,
            earliestExpiry: allIDs.compactMap { $0["expirationDate"] as? Date }.min()
        )
    }

    private func ensureCertificate(for plan: SigningPlan) throws -> Identity {
        if let known = plan.identity, validLeaf(known.key, known.cert) {
            return known
        }
        let t = plan.team
        let key: Data
        if let existing = try vault.read(t + ".key"), !existing.isEmpty {
            key = existing
        } else {
            key = try buffer(4096) { p5_key($0, $1) }
            try vault.store(key, t + ".key")
            let reloaded = try vault.read(t + ".key")
            try check(reloaded == key, "密钥回读失败")
        }
        let csr = try buffer(4096) { out, n in
            key.withUnsafeBytes { p5_csr($0.bindMemory(to: UInt8.self).baseAddress, Int32(key.count), out, n) }
        }
        let pendingKey = t + ".pending"
        try check(try vault.read(pendingKey) != Data([1]), "上一次证书申请结果未知，请先重新同步证书，禁止重复申请")
        try vault.store(Data([1]), pendingKey)
        let reply: Dict
        do {
            reply = try api.call("issue", t, [
                "csrContent": String(decoding: csr, as: UTF8.self),
                "machineId": UUID().uuidString,
                "machineName": "Arca"
            ], true)
        } catch is CertificateQuota {
            try vault.store(Data([0]), pendingKey)
            throw Issue("Apple 已拒绝申请，证书额度不足。未撤销任何证书。请确认其他工具的使用情况，额度恢复后重新预检。")
        }
        let row = reply["certRequest"] as? Dict ?? [:]
        guard let identity = try matchLocalOrRemote([row] + certificates(t), t) else {
            throw Issue("申请后未发现匹配私钥的有效证书，请稍后重新预检")
        }
        try vault.store(identity.cert, t + ".leaf")
        try vault.store(Data([0]), pendingKey)
        return identity
    }

    func fulfill(plan: SigningPlan) throws -> ResolvedSigningMaterials {
        try check(!plan.isExpired, "签名计划已过期，请重新预检确认。")
        try check(plan.canProceed, "签名计划存在阻断项或未确认权限降级，已停止执行。")
        try guardLock.acquire(plan.id)
        var completed = false
        defer { guardLock.release(plan.id, completed: completed) }

        let t = plan.team
        var ledger = PartialWriteLedger.load(team: t, from: vault)

        // 1. Device enrollment FIRST (before certificate issuance so a 5405 device-limit
        // rejection never consumes a precious certificate slot, App ID, or profile!)
        if plan.needsDevice {
            let low = plan.device.lowercased()
            do {
                let result = try api.call("enroll", t, [
                    "deviceNumber": plan.device,
                    "name": "Arca iPhone",
                    "DTDK_Platform": "ios"
                ], true)
                guard let d = result["device"] as? Dict,
                      Self.udidMatches(d["deviceNumber"] as? String, target: plan.device) else {
                    throw Issue("注册设备后未确认，请重新预检核对服务端状态。")
                }
            } catch let err as PortalError where err.isDeviceAlreadyRegistered {
                // Error 35 on addDevice: perform read-only listDevices check to confirm actual server state (no write retry).
                guard let devices = try read("devices", t)["devices"] as? [Dict],
                      devices.contains(where: { Self.udidMatches($0["deviceNumber"] as? String, target: plan.device) }) else {
                    throw err
                }
            }
            if !ledger.enrolledDevices.contains(low) {
                ledger.enrolledDevices.append(low)
                ledger.save(team: t, in: vault)
            }
        }

        // 2. Certificate (reuse valid local cert; never auto-revoke)
        let identity = try ensureCertificate(for: plan)
        try vault.store(Data([0]), t + ".pending")

        // 3. App Groups creation (if needed; preserve distinct groups, never merge)
        var groupIDsByIdentifier = plan.existingGroupsByIdentifier
        for (mapped, gid) in ledger.createdGroups where groupIDsByIdentifier[mapped] == nil {
            groupIDsByIdentifier[mapped] = gid
        }
        if !plan.entitlementReport.appGroupMappings.isEmpty {
            for mapping in plan.entitlementReport.appGroupMappings {
                if groupIDsByIdentifier[mapping.mapped] != nil { continue }
                let resp = try api.call("addGroup", t, [
                    "identifier": mapping.mapped,
                    "name": "Arca " + shortHash(mapping.mapped)
                ], true)
                guard let grp = resp["applicationGroup"] as? Dict,
                      let gid = grp["applicationGroup"] as? String,
                      !gid.isEmpty else {
                    throw Issue("创建 App Group \(mapping.mapped) 结果未确认，请重新预检核对服务端状态。")
                }
                groupIDsByIdentifier[mapping.mapped] = gid
                ledger.createdGroups[mapping.mapped] = gid
                ledger.save(team: t, in: vault)
            }
        }

        // 4. App IDs + Capability updates + App Group assignment + Provisioning Profiles
        var profiles = [Data]()
        var allFromCache = (plan.identity != nil && !plan.needsDevice && plan.missingAppIDCount == 0 && plan.missingGroupCount == 0)

        for (index, target) in plan.plans.enumerated() {
            let compPlan = plan.entitlementReport.componentPlans.indices.contains(index)
                ? plan.entitlementReport.componentPlans[index]
                : nil
            if let cached = plan.cachedProfiles[target.mapped] {
                // Re-verify cached profile against the exact chosen certificate & component plan
                _ = try EntitlementEngine.buildSignedEntitlements(
                    profileDict: try profileParser(cached),
                    team: t,
                    device: plan.device,
                    mappedBundleID: target.mapped,
                    cert: identity.cert,
                    componentPlan: compPlan,
                    allowDegradations: plan.allowDegradations
                )
                profiles.append(cached)
                continue
            }

            allFromCache = false
            var appIdId = target.existing ?? ledger.registeredAppIDs[target.mapped]
            if appIdId == nil {
                let response = try api.call("register", t, [
                    "identifier": target.mapped,
                    "name": "Arca " + shortHash(target.mapped)
                ], true)
                guard let row = response["appId"] as? Dict,
                      row["identifier"] as? String == target.mapped,
                      let newId = row["appIdId"] as? String,
                      !newId.isEmpty else {
                    throw Issue("注册 App ID \(target.mapped) 结果未确认，请重新预检核对服务端状态。")
                }
                appIdId = newId
                ledger.registeredAppIDs[target.mapped] = newId
                ledger.save(team: t, in: vault)
            }
            guard let resolvedAppIdId = appIdId, !resolvedAppIdId.isEmpty else {
                throw Issue("App ID \(target.mapped) 未同步")
            }

            // Enable required portal capabilities (e.g. APG3427HIY for App Groups)
            if let compPlan, !compPlan.portalFeatureKeys.isEmpty {
                var updateArgs: Dict = ["appIdId": resolvedAppIdId]
                for feat in compPlan.portalFeatureKeys {
                    updateArgs[feat] = true
                }
                _ = try api.call("updateId", t, updateArgs, true)
            }

            // Assign exact distinct App Groups for this component
            if let compPlan, !compPlan.mappedAppGroups.isEmpty {
                let gids = try compPlan.mappedAppGroups.map { mapped -> String in
                    guard let gid = groupIDsByIdentifier[mapped] else {
                        throw Issue("未找到已创建的 App Group ID：\(mapped)")
                    }
                    return gid
                }
                _ = try api.call("assignGroup", t, [
                    "appIdId": resolvedAppIdId,
                    "applicationGroups": gids
                ], true)
            }

            // Download team provisioning profile
            let profResp = try api.call("profile", t, ["appIdId": resolvedAppIdId], true)
            guard let row = profResp["provisioningProfile"] as? Dict,
                  let data = bytes(row["encodedProfile"]) else {
                throw Issue("Apple 未返回 \(target.mapped) 的描述文件")
            }
            _ = try EntitlementEngine.buildSignedEntitlements(
                profileDict: try profileParser(data),
                team: t,
                device: plan.device,
                mappedBundleID: target.mapped,
                cert: identity.cert,
                componentPlan: compPlan,
                allowDegradations: plan.allowDegradations
            )
            try vault.store(data, t + "." + target.mapped)
            profiles.append(data)
        }

        completed = true
        return ResolvedSigningMaterials(identity: identity, profiles: profiles, usedCache: allFromCache)
    }
}

/// Zero-network-request fast path when valid local cert + enrolled device + valid profiles all satisfy the plan.
/// Falls back transparently to the underlying `AppleAccountProvider` on any cache miss, expiry, or entitlement change.
final class CachedMaterialProvider: SigningMaterialProvider {
    let kind: MaterialProviderKind = .cachedMaterial
    let upstream: AppleAccountProvider
    let minProfileRemainingSeconds: TimeInterval

    init(upstream: AppleAccountProvider, minProfileRemainingSeconds: TimeInterval = 12 * 3600) {
        self.upstream = upstream
        self.minProfileRemainingSeconds = minProfileRemainingSeconds
    }

    func preparePlan(
        package: Package,
        device: ResolvedDevice,
        allowDegradations: Bool
    ) throws -> SigningPlan {
        if !upstream.forceOnlineRefresh,
           let localPlan = tryLocalFastPath(package: package, device: device, allowDegradations: allowDegradations) {
            return localPlan
        }
        return try upstream.preparePlan(package: package, device: device, allowDegradations: allowDegradations)
    }

    func fulfill(plan: SigningPlan) throws -> ResolvedSigningMaterials {
        if plan.providerKind == .cachedMaterial,
           let identity = plan.identity,
           validLeaf(identity.key, identity.cert),
           plan.cachedProfiles.count == plan.plans.count {
            try check(!plan.isExpired, "缓存签名计划已过期，请重新预检。")
            try check(plan.canProceed, "签名计划存在阻断项或未确认降级。")
            var profiles = [Data]()
            for (i, target) in plan.plans.enumerated() {
                guard let data = plan.cachedProfiles[target.mapped] else {
                    return try upstream.fulfill(plan: plan)
                }
                let compPlan = plan.entitlementReport.componentPlans.indices.contains(i)
                    ? plan.entitlementReport.componentPlans[i]
                    : nil
                _ = try EntitlementEngine.buildSignedEntitlements(
                    profileDict: try upstream.profileParser(data),
                    team: plan.team,
                    device: plan.device,
                    mappedBundleID: target.mapped,
                    cert: identity.cert,
                    componentPlan: compPlan,
                    allowDegradations: plan.allowDegradations
                )
                profiles.append(data)
            }
            return ResolvedSigningMaterials(identity: identity, profiles: profiles, usedCache: true)
        }
        return try upstream.fulfill(plan: plan)
    }

    private func tryLocalFastPath(
        package: Package,
        device: ResolvedDevice,
        allowDegradations: Bool
    ) -> SigningPlan? {
        guard DeviceUDID.isValid(device.udid),
              let teamRec = upstream.cache.loadTeam(accountFingerprint: upstream.accountFingerprint, vault: upstream.vault) else {
            return nil
        }
        let team = teamRec.teamID
        let ledger = PartialWriteLedger.load(team: team, from: upstream.vault)
        guard ledger.enrolledDevices.contains(device.udid.lowercased()) else { return nil }
        guard let key = try? upstream.vault.read(team + ".key"),
              let cert = try? upstream.vault.read(team + ".leaf"),
              validLeaf(key, cert) else {
            return nil
        }
        let identity = Identity(key: key, cert: cert)
        guard let entReport = try? package.analyzeEntitlements(team: team, tier: teamRec.tier) else {
            return nil
        }

        let rootID = package.parts[0].id
        let prefix = "org.arca.a" + shortHash(team + "|" + rootID)
        let now = Date()
        let threshold = now.addingTimeInterval(minProfileRemainingSeconds)
        var targets = [TargetID]()
        var cachedProfiles = [String: Data]()
        var earliestExpiry: Date?

        for (i, part) in package.parts.enumerated() {
            guard part.id == rootID || part.id.hasPrefix(rootID + ".") else { return nil }
            let mapped = prefix + part.id.dropFirst(rootID.count)
            guard let profData = try? upstream.vault.read(team + "." + mapped),
                  let profDict = try? upstream.profileParser(profData),
                  let exp = profDict["ExpirationDate"] as? Date,
                  exp > threshold else {
                return nil
            }
            let compPlan = entReport.componentPlans.indices.contains(i) ? entReport.componentPlans[i] : nil
            do {
                _ = try EntitlementEngine.buildSignedEntitlements(
                    profileDict: profDict,
                    team: team,
                    device: device.udid,
                    mappedBundleID: mapped,
                    cert: cert,
                    componentPlan: compPlan,
                    allowDegradations: allowDegradations,
                    now: now
                )
            } catch {
                return nil
            }
            earliestExpiry = earliestExpiry.map { min($0, exp) } ?? exp
            targets.append(TargetID(original: part.id, mapped: mapped, existing: ledger.registeredAppIDs[mapped] ?? "cached"))
            cachedProfiles[mapped] = profData
        }

        return SigningPlan(
            id: UUID(),
            createdAt: now,
            expiresAt: now.addingTimeInterval(600),
            providerKind: .cachedMaterial,
            accountFingerprint: upstream.accountFingerprint,
            team: team,
            teamTier: teamRec.tier,
            device: device.udid,
            deviceSource: device.source,
            ipaSHA256: package.ipaSHA256,
            rootBundleID: rootID,
            appDisplayName: package.displayName,
            plans: targets,
            keptExtensions: package.keptExtensions,
            removedExtensions: package.removedExtensions,
            entitlementReport: entReport,
            allowDegradations: allowDegradations,
            identity: identity,
            needsDevice: false,
            registeredDeviceCount: 0,
            registeredDeviceSummary: "本地账本已确认注册",
            quotaState: .noNewRegistrationNeeded(reused: targets.count),
            cachedProfiles: cachedProfiles,
            existingGroupsByIdentifier: ledger.createdGroups,
            certCount: 1,
            registeredIDCount: targets.count,
            availableQuantity: nil,
            earliestExpiry: earliestExpiry
        )
    }
}

// MARK: - Legacy Snapshot / Materials Compatibility Shim (for existing unit tests)

struct Snapshot {
    let team: String, device: String
    let plans: [TargetID]
    let identity: Identity?
    let needsDevice: Bool
    let cached: [String: Data]
    let count: Int, registered: Int
    let available: Int?
    let expiry: Date?

    var summary: String {
        let missing = plans.filter { $0.existing == nil }.count
        let exp = expiry.map { DateFormatter.localizedString(from: $0, dateStyle: .short, timeStyle: .none) } ?? "未返回"
        return "证书 \(count)，\(identity == nil ? "需申请 1 张" : "复用匹配私钥")。不撤销。\nApp IDs 已注册 \(registered)，剩余 \(available.map(String.init) ?? "未知")，最近到期 \(exp)。本次新增 \(missing)（含扩展），复用 \(plans.count - missing)。\n\(needsDevice ? "注册本机" : "复用设备")。最多请求 \(plans.count - cached.count) 份团队描述文件，可能创建或更新。\n" + plans.map { $0.mapped }.joined(separator: "\n")
    }
}

struct Materials {
    let api: DeveloperAPI, vault: Vault
    func read(_ name: String, _ team: String, _ args: Dict = [:]) throws -> Dict {
        try api.call(name, team, args, false)
    }
    func certificates(_ team: String) throws -> [Dict] {
        guard let items = try read("certs", team)["certificates"] as? [Dict] else {
            throw Issue("证书列表缺失")
        }
        return items
    }
    func match(_ items: [Dict], _ team: String) throws -> Identity? {
        guard let key = try vault.read(team + ".key") else { return nil }
        var candidates = items.compactMap { bytes($0["certContent"]) }
        if let prior = try vault.read(team + ".leaf"),
           items.contains(where: { bytes($0["certContent"]) == prior }) {
            candidates.insert(prior, at: 0)
        }
        guard let cert = candidates.first(where: { validLeaf(key, $0) }) else { return nil }
        return Identity(key: key, cert: cert)
    }
    func preflight(_ ids: [String], device: String) throws -> Snapshot {
        guard let teams = try read("teams", "")["teams"] as? [Dict],
              teams.count == 1,
              let team = teams[0]["teamId"] as? String,
              !team.isEmpty else {
            throw Issue("需要可唯一确定的开发者团队，未写入")
        }
        let certs = try certificates(team), identity = try match(certs, team)
        let sync = try read("ids", team), plans = try planIDs(team: team, bundles: ids, response: sync)
        let all = sync["appIds"] as? [Dict] ?? []
        guard let devices = try read("devices", team)["devices"] as? [Dict], !device.isEmpty else {
            throw Issue("设备列表未返回")
        }
        let exists = devices.contains { ($0["deviceNumber"] as? String)?.caseInsensitiveCompare(device) == .orderedSame }
        let listed = try read("profiles", team, ["includeTeamProfiles": true])["provisioningProfiles"] as? [Dict] ?? []
        var cached = [String: Data]()
        if let identity {
            for p in plans where p.existing != nil {
                let id = team + "." + p.mapped
                var candidates = [Data]()
                if let local = try vault.read(id) { candidates.append(local) }
                for row in listed where (row["appIdId"] as? String) == p.existing || (row["bundleIdentifier"] as? String) == p.mapped {
                    if let data = bytes(row["encodedProfile"]) { candidates.append(data) }
                }
                for value in candidates {
                    do {
                        _ = try validate(profile(value), team: team, device: device, bundle: p.mapped, cert: identity.cert)
                        cached[p.mapped] = value
                        break
                    } catch { continue }
                }
            }
        }
        return Snapshot(
            team: team, device: device, plans: plans, identity: identity, needsDevice: !exists,
            cached: cached, count: certs.count, registered: all.count,
            available: sync["availableQuantity"] as? Int,
            expiry: all.compactMap { $0["expirationDate"] as? Date }.min()
        )
    }
}
