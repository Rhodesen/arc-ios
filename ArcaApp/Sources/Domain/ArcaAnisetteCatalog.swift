import Foundation

/// Platform tier of an Anisette V3 server (mirrors SideStore servers.json `kind`).
/// Higher rawValue = higher Apple acceptance reliability (Mac ADI > Windows ADI > Community V3).
enum ArcaAnisetteTier: Int, Codable, Sendable {
    case community = 0
    case windowsADI = 1
    case macADI = 2

    var shortBadge: String {
        switch self {
        case .macADI: return "Mac"
        case .windowsADI: return "Windows"
        case .community: return "社区 V3"
        }
    }
}

enum ArcaAnisetteSelectionMode: String, Codable, Sendable {
    case auto
    case manual
}

struct ArcaAnisetteServer: Identifiable, Codable, Equatable, Sendable {
    var id: String { origin }
    let name: String
    let origin: String
    let tier: ArcaAnisetteTier
    let isRecommended: Bool
    let isCustom: Bool
}

enum ArcaAnisetteProbeState: Equatable, Sendable {
    case idle
    case probing
    case online(latencyMs: Int, platformOk: Bool)
    case offline(reason: String)

    var isUsable: Bool {
        if case .online(_, let ok) = self { return ok }
        return false
    }

    var latencyMs: Int? {
        if case .online(let ms, true) = self { return ms }
        return nil
    }
}

struct ArcaAnisetteHealthRecord: Codable, Equatable, Sendable {
    var lastLoginSuccessAt: Date?
    var lastAuthFailureAt: Date?
    var consecutiveFailures: Int = 0

    func isCooledDown(now: Date = Date()) -> Bool {
        guard let failAt = lastAuthFailureAt else { return false }
        if let okAt = lastLoginSuccessAt, okAt > failAt { return false }
        // 15-minute cooldown after a Stage-1 auth failure so Auto immediately prefers healthy nodes
        return now.timeIntervalSince(failAt) < 900
    }
}

struct ArcaAnisetteDirectorySnapshot: Equatable, Sendable {
    let selectionMode: ArcaAnisetteSelectionMode
    let activeOrigin: String
    let activeDisplayName: String
    let isLockedToSavedSession: Bool
    let isProbingAll: Bool
    let recommended: [ArcaAnisetteServer]
    let others: [ArcaAnisetteServer]
    let custom: [ArcaAnisetteServer]
    let probeStates: [String: ArcaAnisetteProbeState]
    let healthRecords: [String: ArcaAnisetteHealthRecord]
}

/// Manages Arca's curated HTTPS Anisette V3 server directory, user-added custom HTTPS servers,
/// local reliability memory (zero telemetry), and smart Auto selection.
///
/// Auto ranking priority ("只要能登录上就是好节点", never latency-only):
/// 1. Live `/v3/client_info` reachable & valid Mac V3 metadata (`platformOk`)
/// 2. Not in recent Stage-1 failure cooldown
/// 3. Previously succeeded real Apple login (`lastLoginSuccessAt` most recent first)
/// 4. Platform tier (`Mac ADI > Windows ADI > Community V3`)
/// 5. Latency (`latencyMs`) ONLY as final tiebreaker
@MainActor
final class ArcaAnisetteRegistry {

    private static let defaultsModeKey = "arca.anisette.mode.v1"
    private static let defaultsManualOriginKey = "arca.anisette.manualOrigin.v1"
    private static let defaultsCustomServersKey = "arca.anisette.customServers.v1"
    private static let defaultsHealthKey = "arca.anisette.health.v1"

    /// Curated HTTPS-only V3 servers audited against SideStore/anisette-servers & StikStore.
    /// Plaintext HTTP servers are strictly excluded.
    static let builtInRecommended: [ArcaAnisetteServer] = [
        ArcaAnisetteServer(name: "jkcoxson (Mac)", origin: "https://mac-ani.jkcoxson.com", tier: .macADI, isRecommended: true, isCustom: false),
        ArcaAnisetteServer(name: "StikStore (Mac)", origin: "https://ani.stikstore.app", tier: .macADI, isRecommended: true, isCustom: false),
        ArcaAnisetteServer(name: "SideStore (New)", origin: "https://new.ani.sidestore.io", tier: .macADI, isRecommended: true, isCustom: false),
        ArcaAnisetteServer(name: "SideStore (.app)", origin: "https://ani.sidestore.app", tier: .macADI, isRecommended: true, isCustom: false),
        ArcaAnisetteServer(name: "SideStore (.zip)", origin: "https://ani.sidestore.zip", tier: .macADI, isRecommended: true, isCustom: false),
        ArcaAnisetteServer(name: "SideStore (.xyz)", origin: "https://ani.846969.xyz", tier: .macADI, isRecommended: true, isCustom: false),
        ArcaAnisetteServer(name: "Lill q (Mac)", origin: "https://anisette.lillq.me", tier: .macADI, isRecommended: true, isCustom: false),
        ArcaAnisetteServer(name: "jkcoxson (Windows)", origin: "https://ani.jkcoxson.com", tier: .windowsADI, isRecommended: true, isCustom: false),
        ArcaAnisetteServer(name: "SideStore (Windows)", origin: "https://win.ani.sidestore.io", tier: .windowsADI, isRecommended: true, isCustom: false),
    ]

    static let builtInOthers: [ArcaAnisetteServer] = [
        ArcaAnisetteServer(name: "SideStore (Legacy)", origin: "https://ani.sidestore.io", tier: .macADI, isRecommended: false, isCustom: false),
        ArcaAnisetteServer(name: "iDH Server", origin: "https://ani.idevicehacked.com", tier: .community, isRecommended: false, isCustom: false),
        ArcaAnisetteServer(name: "pythonplayer123", origin: "https://ani3server.fly.dev", tier: .community, isRecommended: false, isCustom: false),
        ArcaAnisetteServer(name: "ethxn", origin: "https://omni.ethxn.xyz", tier: .community, isRecommended: false, isCustom: false),
        ArcaAnisetteServer(name: "crystall1nedev", origin: "https://anisette.crystall1ne.dev", tier: .community, isRecommended: false, isCustom: false),
        ArcaAnisetteServer(name: "koremi", origin: "https://ani.sjwon0368.dpdns.org", tier: .community, isRecommended: false, isCustom: false),
        ArcaAnisetteServer(name: "Jayden's Server", origin: "https://ani.jaydenha.uk", tier: .community, isRecommended: false, isCustom: false),
        ArcaAnisetteServer(name: "SteX", origin: "https://ani.xu30.top", tier: .community, isRecommended: false, isCustom: false),
        ArcaAnisetteServer(name: "WE. Studio", origin: "https://anisette.wedotstud.io", tier: .community, isRecommended: false, isCustom: false),
        ArcaAnisetteServer(name: "uwucloud", origin: "https://ani.uwucloud.fun", tier: .community, isRecommended: false, isCustom: false),
        ArcaAnisetteServer(name: "nythepegasus", origin: "https://ani.npeg.us", tier: .community, isRecommended: false, isCustom: false),
        ArcaAnisetteServer(name: "neoarz", origin: "https://ani.neoarz.com", tier: .community, isRecommended: false, isCustom: false),
    ]

    private(set) var selectionMode: ArcaAnisetteSelectionMode
    private(set) var manualOrigin: String?
    private(set) var customServers: [ArcaAnisetteServer]
    private(set) var probeStates: [String: ArcaAnisetteProbeState] = [:]
    private(set) var healthRecords: [String: ArcaAnisetteHealthRecord]
    private(set) var lastFullProbeAt: Date?

    private var autoPickedOrigin: String = "https://mac-ani.jkcoxson.com"

    init() {
        let ud = UserDefaults.standard
        if let rawMode = ud.string(forKey: Self.defaultsModeKey),
           let parsed = ArcaAnisetteSelectionMode(rawValue: rawMode) {
            self.selectionMode = parsed
        } else {
            self.selectionMode = .auto
        }
        self.manualOrigin = ud.string(forKey: Self.defaultsManualOriginKey)

        if let data = ud.data(forKey: Self.defaultsCustomServersKey),
           let decoded = try? JSONDecoder().decode([ArcaAnisetteServer].self, from: data) {
            self.customServers = decoded
        } else {
            self.customServers = []
        }

        if let data = ud.data(forKey: Self.defaultsHealthKey),
           let decoded = try? JSONDecoder().decode([String: ArcaAnisetteHealthRecord].self, from: data) {
            self.healthRecords = decoded
        } else {
            self.healthRecords = [:]
        }

        recomputeAutoPick()
    }

    var allServers: [ArcaAnisetteServer] {
        Self.builtInRecommended + Self.builtInOthers + customServers
    }

    func server(forOrigin origin: String) -> ArcaAnisetteServer? {
        let norm = Self.normalizeOrigin(origin) ?? origin
        return allServers.first { $0.origin == norm }
    }

    func displayName(forOrigin origin: String) -> String {
        if let found = server(forOrigin: origin) {
            return found.name
        }
        return URL(string: origin)?.host ?? origin
    }

    /// Resolves the active Anisette origin.
    /// In manual mode, honors the user's chosen server (portal auto-migrates adi_pb without re-login).
    /// In auto mode, prefers `savedSessionOrigin` while healthy, otherwise seamlessly switches to `autoPickedOrigin`.
    func resolvedOrigin(savedSessionOrigin: String?) -> String {
        if selectionMode == .manual, let manual = manualOrigin, !manual.isEmpty {
            return manual
        }
        if let saved = savedSessionOrigin, !saved.isEmpty {
            let isOffline: Bool = {
                if case .offline = probeStates[saved] { return true }
                return false
            }()
            let isCooled = healthRecords[saved]?.isCooledDown() ?? false
            if !isOffline && !isCooled {
                return saved
            }
        }
        return autoPickedOrigin
    }

    func shouldPreferImmediateMigration(for savedOrigin: String) -> Bool {
        let norm = Self.normalizeOrigin(savedOrigin) ?? savedOrigin
        if selectionMode == .manual, let manual = manualOrigin, !manual.isEmpty, manual != norm {
            return true
        }
        if case .offline = probeStates[norm] { return true }
        if healthRecords[norm]?.isCooledDown() == true { return true }
        return false
    }

    func snapshot(savedSessionOrigin: String?, isProbingAll: Bool) -> ArcaAnisetteDirectorySnapshot {
        let active = resolvedOrigin(savedSessionOrigin: savedSessionOrigin)
        let now = Date()
        let builtIn = Self.builtInRecommended + Self.builtInOthers

        let isOfflineOrCooled: (ArcaAnisetteServer) -> Bool = { server in
            if case .offline = self.probeStates[server.origin] { return true }
            if case .online(_, let ok) = self.probeStates[server.origin], !ok { return true }
            if self.healthRecords[server.origin]?.isCooledDown(now: now) == true { return true }
            return false
        }

        let hasAnyOnline = builtIn.contains { probeStates[$0.origin]?.isUsable == true }
        let sortedBuiltIn = builtIn.sorted { lhs, rhs in
            let lUsable = probeStates[lhs.origin]?.isUsable ?? false
            let rUsable = probeStates[rhs.origin]?.isUsable ?? false
            if lUsable != rUsable { return lUsable }

            let lBad = isOfflineOrCooled(lhs)
            let rBad = isOfflineOrCooled(rhs)
            if lBad != rBad { return !lBad }

            let lOk = healthRecords[lhs.origin]?.lastLoginSuccessAt
            let rOk = healthRecords[rhs.origin]?.lastLoginSuccessAt
            if (lOk != nil) != (rOk != nil) { return lOk != nil }
            if let ld = lOk, let rd = rOk, ld != rd { return ld > rd }

            if lhs.tier.rawValue != rhs.tier.rawValue {
                return lhs.tier.rawValue > rhs.tier.rawValue
            }
            if let lms = probeStates[lhs.origin]?.latencyMs,
               let rms = probeStates[rhs.origin]?.latencyMs,
               lms != rms {
                return lms < rms
            }
            if lhs.isRecommended != rhs.isRecommended {
                return lhs.isRecommended
            }
            return lhs.name < rhs.name
        }

        var dynamicRecommended: [ArcaAnisetteServer] = []
        var dynamicOthers: [ArcaAnisetteServer] = []
        let maxRecommended = 8

        for server in sortedBuiltIn {
            let bad = isOfflineOrCooled(server)
            let eligible: Bool
            if bad {
                eligible = false
            } else if hasAnyOnline {
                // Once probing yields live results, promote ANY healthy online server (even from Others)
                // and demote offline / slow-unprobed ones to Others.
                let isOnline = probeStates[server.origin]?.isUsable == true
                let isStillProbingSeed = (probeStates[server.origin] == .probing || probeStates[server.origin] == nil) && server.isRecommended
                eligible = isOnline || isStillProbingSeed
            } else {
                eligible = server.isRecommended
            }

            if eligible && dynamicRecommended.count < maxRecommended {
                dynamicRecommended.append(server)
            } else {
                dynamicOthers.append(server)
            }
        }

        return ArcaAnisetteDirectorySnapshot(
            selectionMode: selectionMode,
            activeOrigin: active,
            activeDisplayName: displayName(forOrigin: active),
            isLockedToSavedSession: false,
            isProbingAll: isProbingAll,
            recommended: dynamicRecommended,
            others: dynamicOthers,
            custom: customServers,
            probeStates: probeStates,
            healthRecords: healthRecords
        )
    }

    func setAutoMode() {
        selectionMode = .auto
        manualOrigin = nil
        persistPreferences()
        recomputeAutoPick()
    }

    func selectManual(origin: String) {
        let norm = Self.normalizeOrigin(origin) ?? origin
        selectionMode = .manual
        manualOrigin = norm
        persistPreferences()
    }

    @discardableResult
    func addCustomServer(name: String?, rawURL: String) -> Result<ArcaAnisetteServer, Error> {
        guard let norm = Self.normalizeOrigin(rawURL) else {
            return .failure(NSError(
                domain: "ArcaAnisette",
                code: 1,
                userInfo: [NSLocalizedDescriptionKey: "请输入合法的 HTTPS 服务器地址（不含路径、查询参数或 apple.com 域名），例如 https://ani.example.com"]
            ))
        }
        if let existing = allServers.first(where: { $0.origin == norm }) {
            return .success(existing)
        }
        let cleanName = (name ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let host = URL(string: norm)?.host ?? norm
        let server = ArcaAnisetteServer(
            name: cleanName.isEmpty ? host : cleanName,
            origin: norm,
            tier: .macADI,
            isRecommended: false,
            isCustom: true
        )
        customServers.append(server)
        persistCustomServers()
        return .success(server)
    }

    func removeCustomServer(origin: String) {
        customServers.removeAll { $0.origin == origin }
        probeStates.removeValue(forKey: origin)
        if manualOrigin == origin {
            selectionMode = .auto
            manualOrigin = nil
            persistPreferences()
        }
        persistCustomServers()
        recomputeAutoPick()
    }

    func setProbeState(_ state: ArcaAnisetteProbeState, for origin: String) {
        probeStates[origin] = state
        recomputeAutoPick()
    }

    func markProbeBatchCompleted() {
        lastFullProbeAt = Date()
        recomputeAutoPick()
    }

    func recordLoginSuccess(origin: String) {
        let norm = Self.normalizeOrigin(origin) ?? origin
        var rec = healthRecords[norm] ?? ArcaAnisetteHealthRecord()
        rec.lastLoginSuccessAt = Date()
        rec.consecutiveFailures = 0
        healthRecords[norm] = rec
        persistHealth()
        recomputeAutoPick()
    }

    func recordStageOneFailure(origin: String) {
        let norm = Self.normalizeOrigin(origin) ?? origin
        var rec = healthRecords[norm] ?? ArcaAnisetteHealthRecord()
        rec.lastAuthFailureAt = Date()
        rec.consecutiveFailures += 1
        healthRecords[norm] = rec
        persistHealth()
        recomputeAutoPick()
    }

    /// Returns untried healthy vetted candidates sorted by real-login reliability for 1-click auto-failover.
    func rankedFailoverCandidates(excluding excludedOrigins: Set<String>) -> [ArcaAnisetteServer] {
        let normalizedExcluded = Set(excludedOrigins.map { Self.normalizeOrigin($0) ?? $0 })
        return rankedCandidates(now: Date()).filter { !normalizedExcluded.contains($0.origin) }
    }

    /// Suggests the next healthy candidate after a Stage-1 or -22410 failure.
    func nextHealthyFallback(excluding excludedOrigin: String) -> ArcaAnisetteServer? {
        rankedFailoverCandidates(excluding: [excludedOrigin]).first
    }

    func needsFreshProbe(ttl: TimeInterval = 60) -> Bool {
        guard let last = lastFullProbeAt else { return true }
        return Date().timeIntervalSince(last) >= ttl
    }

    // MARK: - Smart Reliability-First Ranking

    private func recomputeAutoPick() {
        let now = Date()
        let ranked = rankedCandidates(now: now)
        if let bestUsable = ranked.first(where: { probeStates[$0.origin]?.isUsable == true }) {
            autoPickedOrigin = bestUsable.origin
        } else if let best = ranked.first {
            autoPickedOrigin = best.origin
        }
    }

    private func rankedCandidates(now: Date) -> [ArcaAnisetteServer] {
        let candidates = allServers
        return candidates.sorted { lhs, rhs in
            let lUsable = probeStates[lhs.origin]?.isUsable ?? false
            let rUsable = probeStates[rhs.origin]?.isUsable ?? false
            if lUsable != rUsable { return lUsable }

            let lHealth = healthRecords[lhs.origin]
            let rHealth = healthRecords[rhs.origin]
            let lCool = lHealth?.isCooledDown(now: now) ?? false
            let rCool = rHealth?.isCooledDown(now: now) ?? false
            if lCool != rCool { return !lCool }

            // Reliability first: a server that has actually completed Apple login ranks above untested ones
            let lOk = lHealth?.lastLoginSuccessAt
            let rOk = rHealth?.lastLoginSuccessAt
            if (lOk != nil) != (rOk != nil) { return lOk != nil }
            if let lDate = lOk, let rDate = rOk, lDate != rDate {
                return lDate > rDate
            }

            // Platform tier: Mac ADI > Windows ADI > Community V3
            if lhs.tier.rawValue != rhs.tier.rawValue {
                return lhs.tier.rawValue > rhs.tier.rawValue
            }

            // Recommended before unverified community servers
            if lhs.isRecommended != rhs.isRecommended {
                return lhs.isRecommended
            }

            // Latency ONLY as final tiebreaker among equally reliable nodes
            let lMs = probeStates[lhs.origin]?.latencyMs ?? Int.max
            let rMs = probeStates[rhs.origin]?.latencyMs ?? Int.max
            if lMs != rMs { return lMs < rMs }

            return lhs.name < rhs.name
        }
    }

    /// Mirrors frozen P04 `provider::origin` strict HTTPS origin rules.
    static func normalizeOrigin(_ raw: String) -> String? {
        var trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        while trimmed.hasSuffix("/") { trimmed.removeLast() }
        guard let comps = URLComponents(string: trimmed),
              comps.scheme?.lowercased() == "https",
              let host = comps.host?.lowercased(),
              !host.isEmpty,
              host.contains("."),
              !host.hasSuffix("."),
              host != "apple.com",
              !host.hasSuffix(".apple.com"),
              comps.user == nil,
              comps.password == nil,
              comps.query == nil,
              comps.fragment == nil,
              comps.path.isEmpty else {
            return nil
        }
        if let port = comps.port {
            return "https://\(host):\(port)"
        }
        return "https://\(host)"
    }

    // MARK: - Persistence

    private func persistPreferences() {
        let ud = UserDefaults.standard
        ud.set(selectionMode.rawValue, forKey: Self.defaultsModeKey)
        if let manual = manualOrigin {
            ud.set(manual, forKey: Self.defaultsManualOriginKey)
        } else {
            ud.removeObject(forKey: Self.defaultsManualOriginKey)
        }
    }

    private func persistCustomServers() {
        if let data = try? JSONEncoder().encode(customServers) {
            UserDefaults.standard.set(data, forKey: Self.defaultsCustomServersKey)
        }
    }

    private func persistHealth() {
        if let data = try? JSONEncoder().encode(healthRecords) {
            UserDefaults.standard.set(data, forKey: Self.defaultsHealthKey)
        }
    }
}
