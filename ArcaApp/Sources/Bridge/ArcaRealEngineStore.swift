#if ARCA_REAL_ENGINE
import Foundation
import UIKit

// MARK: - C FFI Callback Bridge for arca_run

private weak var arcaActiveAuthStore: ArcaRealEngineStore?

private func arcaAuthProgressTrampoline(_ stage: Int32) {
    DispatchQueue.main.async {
        arcaActiveAuthStore?.handleAuthProgress(Int(stage))
    }
}

private func arcaRunAuthFFI(_ input: Data) -> Data? {
    guard let ptr = String(decoding: input, as: UTF8.self).withCString({ arca_run($0, arcaAuthProgressTrampoline) }) else {
        return nil
    }
    defer { arca_free(ptr) }
    return Data(bytes: ptr, count: strlen(ptr))
}

// MARK: - Real D13 + P04 + P05 Engine Store

/// Production Arca store wiring frozen D13 (pairing/loopback/UDID), P04 (Apple ID auth + Keychain),
/// and P05 (Developer Portal read-only queries + local IPA signing & verified export) into ArcaApp UIKit.
/// Strictly honors:
/// - Zero fabricated accounts, devices, installed apps, quotas, or renewals.
/// - Cold-start local-first auth (0 Apple network calls on launch).
/// - Active D13 loopback check on launch when a pairing record exists, driving the Graphite status capsule.
/// - Readonly preflight & explicit user confirmation before any Apple developer account write.
@MainActor
final class ArcaRealEngineStore: ArcaStoreProviding, ArcaRealEngineControlling {

    // MARK: - ArcaStoreProviding State

    let mode: ArcaDataMode = .live
    private(set) var account: AccountSnapshot = .signedOut
    private(set) var deviceState: DeviceConnectionState = .unpaired
    private(set) var activeSlots: ActiveSlotQuota = .unavailable
    private(set) var appIDQuota: AppIDQuotaSnapshot = .unavailable
    private(set) var certificates: [CertificateSummary] = []
    private(set) var installedApps: [InstalledAppItem] = []
    private(set) var statusCapsule: ArcaStatusCapsuleModel? = nil

    var canRenew: Bool { hasRPPairingRecord && authState.keychain.hasSavedSession }
    var onChange: (() -> Void)?

    // MARK: - Engine Internals

    private let signingVault = ArcaSigningVault()
    private let resourceCache = ResourceCache()
    private let submissionGuard = SubmissionGuard()
    private let anisetteRegistry = ArcaAnisetteRegistry()
    private var probingDirectory = false
    private(set) var suggestedFallbackServer: ArcaAnisetteServer? = nil
    private(set) var twoFactorInfo: ArcaTwoFactorChallengeInfo? = nil

    // P06 Parallel Renewal + Serial zsign/installd Guard
    private struct TrackedP06Renewal {
        let id: String
        let name: String
        var statusText: String
        var tone: ArcaCapsuleTone
        var isLoading: Bool
        var progress: Double
        var startedAt: Date
        var endedAt: Date?
    }
    private let p06WorkSemaphore = DispatchSemaphore(value: 1)
    private var trackedRenewals: [String: TrackedP06Renewal] = [:]
    private var trackedRenewalOrder: [String] = []
    private var activeInstallBridges: [String: ArcaP06ProgressBridge] = [:]
    private var renewalBatchID: String = UUID().uuidString
    private var renewalBatchStartedAt: Date = Date()
    private var renewalBatchLogs: [ArcaTaskLogEntry] = []
    private var isListingInstalledApps = false
    var isListingApps: Bool { isListingInstalledApps }
    private var deviceProfilesByBundleID: [String: [ArcaDeviceProfileSummary]] = [:]
    private nonisolated static let portalIDsCacheLock = NSLock()
    private nonisolated(unsafe) static var cachedPortalAppIDs: [String: (rows: [Dict], fetchedAt: Date)] = [:]

    /// Ephemeral in-memory login failover context (cleared immediately on finish/cancel; NEVER persisted).
    private struct PendingLoginFailover {
        let email: String
        var password: String
        var triedOrigins: Set<String>
        let maxAttempts: Int
    }
    private var pendingLogin: PendingLoginFailover?
    private var reachedTwoFactorInCurrentAuth = false
    private static let savedAccountProfileKey = "arca.account.profileCache.v1"

    private let authStages = [
        "检查设置",
        "Mac 辅助服务",
        "Apple 账户",
        "输入验证码",
        "Apple 验证码校验",
        "开发者令牌",
        "开发者团队",
        "验证码未通过，请重试",
        "团队权限查询",
    ]

    private var authState = AuthCoordinatorState(defaultOrigin: "https://ani.sidestore.io")
    private var authBusy = false
    private var authStopping = false
    private var probingAnisette = false
    private var awaitingTwoFactor = false
    private var currentAuthStageText: String? = nil
    private var lastAuthNote: String? = nil
    private var lastVerifiedTeamName: String? = nil
    private var lastVerifiedTeamID: String? = nil
    private var lastVerifiedEmail: String? = nil
    private var lastVerifiedTier: AccountTier = .unknown
    private var isSyncingAccountProfile = false

    private static let savedHostIPKey = "arca.d13.hostIP.v1"

    private var pairingRecordSummary: String = "尚未检查配对记录"
    private var hasRPPairingRecord = false
    private var hasAnyPairingRecord = false
    private var cachedUDIDMasked: String? = nil
    private var cachedUDIDSource: String? = nil
    private var hostIP: String = UserDefaults.standard.string(forKey: "arca.d13.hostIP.v1") ?? "10.7.0.1"
    private var rpPort: String = ""
    private var pairingBusy = false
    private var lastPairingStatus: String? = nil

    private var activeDiscovery: ArcaLoopbackDiscovery?
    private var activeDeviceBridge: ArcaTrustedDeviceBridge?
    private var activeCapsuleKind: ActiveCapsuleKind = .none

    private(set) var isRefreshingResources = false
    private(set) var lastResourceError: String? = nil
    private var lastPortalVerifiedAt: Date? = nil
    private var lastPortalStatusSummary: String? = nil

    // Active P05 local signing session state
    private var activePackage: Package?
    private var activeWorkDir: URL?
    private var activeOriginalIPAURL: URL?
    private var activePreparedIPAURL: URL?
    private var activeCustomization = ArcaSigningCustomization()
    private var activePreprocessNotes: [String] = []
    private var activeIconPath: String?
    private var activeResolvedDevice: ResolvedDevice?
    private var activeSigningPlan: SigningPlan?
    private var activeProvider: CachedMaterialProvider?
    private var activePortal: ArcaResilientPortal?
    private var activeSignedBundle: SignedAppBundle?
    private var activePreflightMs: Int = 0
    private var signingBusy = false
    private var activeBatchRenewalToken: UUID?

    private var activeIPADownloader: ArcaURLIPADownloader?
    private var lastDownloadIPAURL: URL?
    private var lastDownloadIPACompletion: (@MainActor (URL) -> Void)?

    private var hasCheckedLaunch = false

    private enum ActiveCapsuleKind {
        case none
        case connectionCheck
        case auth
        case pairing
        case resourceRefresh
        case signing
        case renewal
        case ipaDownload
    }

    // MARK: - Init (Local-First, Zero Network Calls)

    init() {
        arcaActiveAuthStore = self
        cleanupStaleTempWorkspaces()
        hydrateLocalSessionState()
        hydrateLocalPairingState()
        hydrateCachedInstalledApps()
    }

    private func cleanupStaleTempWorkspaces() {
        let tmp = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
        guard let entries = try? FileManager.default.contentsOfDirectory(at: tmp, includingPropertiesForKeys: nil) else {
            return
        }
        for url in entries where url.lastPathComponent.hasPrefix("arca-sign-")
            || url.lastPathComponent.hasPrefix("arca-url-ipa-")
            || url.lastPathComponent.hasPrefix("arca-inbox-") {
            try? FileManager.default.removeItem(at: url)
        }
    }

    // MARK: - Cold-Start Hydration (0 Network Calls)

    private func hydrateLocalSessionState() {
        do {
            guard let saved = try ArcaCredentialStore.load() else {
                authState.applyLocalKeychainInspect(origin: nil, hasRecord: false, hasToken: false)
                account = .signedOut
                lastAuthNote = "冷启动本地优先（0 次网络请求）"
                return
            }
            let origin = saved["origin"] as? String
            let token = saved["token"] as? String ?? ""
            let adsid = saved["adsid"] as? String ?? ""
            let rec = saved["record"] as? [String: Any]
            let hasId = (rec?["identifier"] as? [Any])?.count == 16
            let hasAdi = !((rec?["adi_pb"] as? [Any]) ?? []).isEmpty
            let hasRecord = hasId && hasAdi
            let hasToken = !token.isEmpty && !adsid.isEmpty

            authState.applyLocalKeychainInspect(origin: origin, hasRecord: hasRecord, hasToken: hasToken)

            if hasRecord && hasToken {
                let fp = shortHash((origin ?? "") + "|" + adsid)
                let cachedTeam = resourceCache.loadTeam(accountFingerprint: fp, vault: signingVault)
                let savedProfile = Self.loadAccountProfile(adsid: adsid)
                let tier = savedProfile?.tier ?? Self.mapTier(cachedTeam?.tier)
                let resolvedTeamID = lastVerifiedTeamID ?? savedProfile?.teamID ?? cachedTeam?.teamID
                let teamDisplay = lastVerifiedTeamName ?? savedProfile?.teamName ?? cachedTeam?.teamID
                let resolvedEmail = lastVerifiedEmail ?? savedProfile?.email
                lastVerifiedTeamName = teamDisplay
                lastVerifiedTeamID = resolvedTeamID
                lastVerifiedEmail = resolvedEmail
                lastVerifiedTier = tier
                account = AccountSnapshot(
                    isSignedIn: true,
                    displayName: teamDisplay ?? "Apple 开发者账户",
                    maskedIdentifier: Self.maskADSID(adsid),
                    teamName: teamDisplay,
                    teamID: resolvedTeamID,
                    email: resolvedEmail,
                    tier: tier
                )
                if let cachedDev = ArcaManagedAppStore.loadCachedDevResources(adsidHash: shortHash(adsid)) {
                    appIDQuota = cachedDev.quota
                    certificates = cachedDev.certificates
                }
                lastAuthNote = "本机会话已就绪（冷启动 0 网络，复用钥匙串令牌）"
            } else {
                account = .signedOut
                lastAuthNote = "本机会话字段不完整，请重新登录"
            }
        } catch {
            authState.applyLocalKeychainInspect(
                origin: nil,
                hasRecord: false,
                hasToken: false,
                corruptedReason: "钥匙串不可读或格式异常，请解锁后重试"
            )
            account = .signedOut
            lastAuthNote = "钥匙串暂不可读（未删除原记录）"
        }
    }

    private func hydrateLocalPairingState() {
        let loaded = ArcaPairingVault.loadRecord()
        pairingRecordSummary = loaded.summary
        hasRPPairingRecord = (loaded.data != nil)
        hasAnyPairingRecord = ArcaPairingVault.exists()

        let hostProfile = ArcaHostProfileInspector.inspectHostProfile()
        if let cached = DeviceIdentityCache.loadValid(pairingRecord: loaded.data, hostProfile: hostProfile, from: signingVault) {
            cachedUDIDMasked = ArcaUDIDMasker.mask(cached.udid)
            cachedUDIDSource = DeviceResolutionSource.cachedTrustedService.label
        } else if case .single(let single) = hostProfile {
            cachedUDIDMasked = ArcaUDIDMasker.mask(single)
            cachedUDIDSource = DeviceResolutionSource.singleDeviceHostProfile.label
        } else {
            cachedUDIDMasked = nil
            cachedUDIDSource = nil
        }

        if hasRPPairingRecord {
            if !deviceState.isConnected {
                deviceState = .pairedNotConnected(deviceName: "本机 iPhone")
            }
        } else if hasAnyPairingRecord {
            deviceState = .pairedNotConnected(deviceName: "本机（仅 Lockdown）")
        } else {
            deviceState = .unpaired
        }
    }

    private func hydrateCachedInstalledApps() {
        guard hasRPPairingRecord,
              let cached = ArcaManagedAppStore.loadCachedInstalledApps(),
              !cached.apps.isEmpty else {
            return
        }
        let items: [InstalledAppItem] = cached.apps.map { app in
            let validity: SigningValiditySource = app.expirationDate.map { .expirationDate($0) } ?? .unknown
            let icon = ArcaManagedAppStore.cachedIcon(for: app.bundleID)
            let hint = ArcaManagedAppStore.hasArchive(forBundleID: app.bundleID)
                ? "Arca 托管 · 可续签"
                : "外部安装 · 导入 IPA 后可续签"
            return InstalledAppItem(
                id: app.bundleID,
                name: app.name,
                bundleIdentifier: app.bundleID,
                version: app.version,
                validitySource: validity,
                teamName: app.teamName,
                signingAccountHint: hint,
                icon: icon,
                renewalState: .idle
            )
        }
        installedApps = items
        for app in items.prefix(8) { ArcaTheme.prewarmLibraryIcon(app.icon) }
        let activeLimit: Int? = (account.tier == .freePersonal) ? 3 : nil
        activeSlots = ActiveSlotQuota(activeCount: items.count, limitCount: activeLimit)
    }

    private struct CachedAccountProfile: Codable {
        let fingerprint: String
        let teamName: String
        let teamID: String?
        let email: String?
        let tierRaw: String
        var tier: AccountTier { AccountTier(rawValue: tierRaw) ?? .unknown }
    }

    private static func saveAccountProfile(
        adsid: String,
        teamName: String,
        teamID: String?,
        email: String?,
        tier: AccountTier
    ) {
        let fp = shortHash(adsid)
        let existing = loadAccountProfile(adsid: adsid)
        let entry = CachedAccountProfile(
            fingerprint: fp,
            teamName: teamName,
            teamID: (teamID?.isEmpty == false) ? teamID : existing?.teamID,
            email: (email?.isEmpty == false) ? email : existing?.email,
            tierRaw: tier.rawValue
        )
        if let data = try? JSONEncoder().encode(entry) {
            UserDefaults.standard.set(data, forKey: savedAccountProfileKey)
        }
    }

    private static func loadAccountProfile(adsid: String) -> CachedAccountProfile? {
        guard let data = UserDefaults.standard.data(forKey: savedAccountProfileKey),
              let entry = try? JSONDecoder().decode(CachedAccountProfile.self, from: data),
              entry.fingerprint == shortHash(adsid) else {
            return nil
        }
        return entry
    }

    /// Creates a resilient Developer Portal client that automatically fails over across healthy
    /// vetted Anisette V3 servers when `saved.origin` is offline/timing out (zero re-login or 2FA).
    private func makeResilientPortal(saved: Dict) -> ArcaResilientPortal {
        let savedOrigin = (saved["origin"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let preferred = anisetteRegistry.resolvedOrigin(savedSessionOrigin: savedOrigin)
        let immediate = anisetteRegistry.shouldPreferImmediateMigration(for: savedOrigin)
        var candidates: [String] = []
        if !preferred.isEmpty {
            candidates.append(preferred)
        }
        for s in anisetteRegistry.rankedFailoverCandidates(excluding: Set(candidates)) {
            candidates.append(s.origin)
        }
        return ArcaResilientPortal(
            saved: saved,
            candidateOrigins: candidates,
            preferImmediateMigration: immediate,
            onOriginFailed: { [weak self] failedOrigin in
                DispatchQueue.main.async {
                    self?.anisetteRegistry.recordStageOneFailure(origin: failedOrigin)
                    self?.onChange?()
                }
            },
            onSessionMigrated: { [weak self] updated, newOrigin in
                _ = try? ArcaCredentialStore.save(updated)
                DispatchQueue.main.async {
                    guard let self else { return }
                    self.anisetteRegistry.recordLoginSuccess(origin: newOrigin)
                    self.authState.applyLocalKeychainInspect(origin: newOrigin, hasRecord: true, hasToken: true)
                    self.onChange?()
                }
            }
        )
    }

    private static func clearAccountProfile() {
        UserDefaults.standard.removeObject(forKey: savedAccountProfileKey)
    }

    private func probeBoundAnisetteSilently() {
        guard let origin = authState.keychain.savedOrigin, !origin.isEmpty else {
            probeAnisetteDirectory(includeOthers: false, force: false)
            return
        }
        DispatchQueue.global(qos: .utility).async {
            let rawPtr = origin.withCString { arca_probe_anisette($0) }
            var parsedObj: Dict = [:]
            if let rawPtr {
                defer { arca_free(rawPtr) }
                let data = Data(bytes: rawPtr, count: strlen(rawPtr))
                parsedObj = (try? JSONSerialization.jsonObject(with: data) as? Dict) ?? [:]
            }
            let probe = AnisetteProbeResult.parse(origin: origin, json: parsedObj)
            let state: ArcaAnisetteProbeState = (probe.reachable && probe.platformOk)
                ? .online(latencyMs: max(1, probe.latencyMs), platformOk: true)
                : (probe.reachable ? .online(latencyMs: max(1, probe.latencyMs), platformOk: false) : .offline(reason: probe.error))
            DispatchQueue.main.async {
                self.anisetteRegistry.setProbeState(state, for: origin)
                self.authState.applyAnisetteProbe(probe)
                if !(probe.reachable && probe.platformOk) {
                    self.anisetteRegistry.recordStageOneFailure(origin: origin)
                    self.probeAnisetteDirectory(includeOthers: false, force: false)
                }
                self.onChange?()
            }
        }
    }

    // MARK: - ArcaStoreProviding

    func checkConnectionOnLaunch() {
        guard !hasCheckedLaunch else { return }
        hasCheckedLaunch = true
        hydrateLocalPairingState()
        // Zero Anisette / Zero Apple network on normal cold start (matches SideStore local-first model).
        // Only perform a one-time silent team sync if upgrading from an older session missing Team ID.
        if account.isSignedIn && (account.teamID == nil || account.tier == .unknown) {
            syncAccountProfileSilently()
        }

        if hasRPPairingRecord {
            verifyLoopbackConnection(host: hostIP, port: rpPort, forceD13: true, silentUnlessError: true)
        }
    }

    func refreshAllApps() {
        let renewableIDs = installedApps.map(\.id)

        if !renewableIDs.isEmpty && hasRPPairingRecord && authState.keychain.hasSavedSession {
            runBatchAtomicRenewal(ids: renewableIDs)
            return
        }

        if hasRPPairingRecord {
            refreshInstalledApps(silent: false)
        } else {
            let now = Date()
            statusCapsule = ArcaStatusCapsuleModel(
                id: UUID().uuidString,
                title: "设备未配对",
                message: "请先配对本机",
                stageSummary: "未就绪",
                tone: .active,
                isLoading: false,
                progress: nil,
                startedAt: now,
                endedAt: now,
                logs: [
                    ArcaTaskLogEntry(timestamp: now, message: "尚未配置本机配对记录，无法读取或续签应用"),
                    ArcaTaskLogEntry(timestamp: now, message: "请前往「设置 → 设备配对」导入配对文件或本机自配对"),
                ],
                canCancel: false,
                canRetry: false,
                autoDismissAfter: 2.0
            )
            onChange?()
        }
    }

    /// Batch renewal engine:
    /// 1. Renews all non-self apps FIRST, coalescing eligible profile-only renewals into ONE single
    ///    CDTunnel + RSD + `MisagentClient` tunnel (slashing handshake latency & loopback drop risk).
    /// 2. Any app needing cert rotation / missing App ID seamlessly falls back to local `zsign` resign.
    /// 3. Renews Arca itself ONLY AFTER every other app in the batch has finished.
    private func runBatchAtomicRenewal(ids: [String]) {
        let selfID = Bundle.main.bundleIdentifier
        let uniqueIDs = ids.reduce(into: [String]()) { acc, id in
            if !acc.contains(id) { acc.append(id) }
        }
        guard !uniqueIDs.isEmpty else { return }

        if uniqueIDs.count == 1, let onlyID = uniqueIDs.first {
            renewApp(id: onlyID)
            return
        }

        guard activeBatchRenewalToken == nil else { return }
        guard authState.keychain.hasSavedSession, let saved = try? ArcaCredentialStore.load() else {
            for id in uniqueIDs {
                updateInstalledRenewal(id: id, state: .failed(reason: "请先登录 Apple 账户"))
            }
            return
        }
        guard let recordData = ArcaPairingVault.loadRecord().data else {
            for id in uniqueIDs {
                updateInstalledRenewal(id: id, state: .failed(reason: "缺少本机配对记录"))
            }
            return
        }

        let nonSelfIDs = uniqueIDs.filter { $0 != selfID }
        let includesSelf = (selfID != nil) && uniqueIDs.contains(selfID!)

        let token = UUID()
        activeBatchRenewalToken = token
        let now = Date()
        trackedRenewals.removeAll()
        trackedRenewalOrder.removeAll()
        renewalBatchLogs.removeAll()
        renewalBatchID = UUID().uuidString
        renewalBatchStartedAt = now

        let nameByID: [String: String] = Dictionary(
            uniqueKeysWithValues: installedApps.map { ($0.id, $0.name) }
        )
        let orderedDisplayIDs = nonSelfIDs + (includesSelf ? [selfID!] : [])
        for id in orderedDisplayIDs {
            let name = nameByID[id] ?? id
            let waitingSelf = (id == selfID && !nonSelfIDs.isEmpty)
            trackedRenewalOrder.append(id)
            trackedRenewals[id] = TrackedP06Renewal(
                id: id,
                name: name,
                statusText: waitingSelf ? L("Waiting for other apps…") : L("Queued…"),
                tone: .active,
                isLoading: true,
                progress: 0.08,
                startedAt: now,
                endedAt: nil
            )
            updateInstalledRenewal(
                id: id,
                state: .renewing(progress: 0.08, stage: waitingSelf ? L("Waiting for other apps…") : L("Queued…")),
                notify: false
            )
        }
        renewalBatchLogs.append(ArcaTaskLogEntry(
            timestamp: now,
            source: "Arca",
            message: L("Starting single-tunnel batch renewal for %lld apps", orderedDisplayIDs.count)
        ))
        activeCapsuleKind = .renewal
        rebuildRenewalCapsule()

        let host = hostIP
        let port = rpPort
        let knownTeamID = account.teamID ?? lastVerifiedTeamID
        let snapshotDeviceProfiles = deviceProfilesByBundleID
        let sem = p06WorkSemaphore
        let portal = makeResilientPortal(saved: saved)

        if nonSelfIDs.isEmpty {
            finishBatchSelfRenewal(token: token, nonSelfIDs: nonSelfIDs, includesSelf: includesSelf, selfID: selfID)
            return
        }

        DispatchQueue.global(qos: .userInitiated).async {
            sem.wait()
            var releasedEarly = false
            defer {
                if !releasedEarly { sem.signal() }
            }

            struct ReadyAppBatch {
                let id: String
                let name: String
                let profileBytes: [Data]
                let metas: [ArcaDeviceProfileSummary]
                let supersededUUIDs: Set<String>
            }

            do {
                let endpoint = try self.resolveEndpointSynchronously(host: host, port: port)
                let resolvedTeamID: String
                if let tid = knownTeamID, !tid.isEmpty {
                    resolvedTeamID = tid
                } else {
                    let teamsRes = try portal.call("teams", "", [:], false)
                    guard let teams = teamsRes["teams"] as? [Dict],
                          let tid = teams.first?["teamId"] as? String,
                          !tid.isEmpty else {
                        throw Issue("无法获取当前 Apple 账户团队 ID")
                    }
                    resolvedTeamID = tid
                }

                let cacheKey = "\(portal.accountFingerprint)/\(resolvedTeamID)"
                let idRows: [Dict] = try {
                    Self.portalIDsCacheLock.lock()
                    let cached = Self.cachedPortalAppIDs[cacheKey]
                    Self.portalIDsCacheLock.unlock()
                    if let cached, Date().timeIntervalSince(cached.fetchedAt) < 45 {
                        return cached.rows
                    }
                    let idsRes = try portal.call("ids", resolvedTeamID, [:], false)
                    let fetched = idsRes["appIds"] as? [Dict] ?? []
                    Self.portalIDsCacheLock.lock()
                    Self.cachedPortalAppIDs[cacheKey] = (rows: fetched, fetchedAt: Date())
                    Self.portalIDsCacheLock.unlock()
                    return fetched
                }()

                var readyApps: [ReadyAppBatch] = []
                var fallbackApps: [(id: String, name: String, archive: (manifest: ArcaManagedAppArchive, ipaURL: URL), reason: String)] = []
                var immediateFailures: [(id: String, name: String, reason: String)] = []

                for id in nonSelfIDs {
                    let appName = nameByID[id] ?? id
                    let fallbackArchive = ArcaManagedAppStore.loadArchive(forBundleID: id)

                    DispatchQueue.main.async {
                        self.trackedRenewals[id]?.statusText = L("Matching App ID…")
                        self.trackedRenewals[id]?.progress = 0.30
                        self.updateInstalledRenewal(id: id, state: .renewing(progress: 0.30, stage: L("Matching App ID…")), notify: false)
                        self.rebuildRenewalCapsule()
                    }

                    let lowerID = id.lowercased()
                    let installedProfileIDsLower = Set(
                        snapshotDeviceProfiles.keys
                            .map { $0.lowercased() }
                            .filter { $0 == lowerID || $0.hasPrefix(lowerID + ".") }
                    )
                    var matchingAppIDs: [(appIdId: String, identifier: String)] = idRows.compactMap { row in
                        guard let appIdId = row["appIdId"] as? String,
                              let identifier = row["identifier"] as? String else { return nil }
                        let lower = identifier.lowercased()
                        if !installedProfileIDsLower.isEmpty {
                            return installedProfileIDsLower.contains(lower) ? (appIdId, identifier) : nil
                        }
                        return (lower == lowerID || lower.hasPrefix(lowerID + ".")) ? (appIdId, identifier) : nil
                    }
                    if matchingAppIDs.isEmpty {
                        matchingAppIDs = idRows.compactMap { row in
                            guard let appIdId = row["appIdId"] as? String,
                                  let identifier = row["identifier"] as? String else { return nil }
                            let lower = identifier.lowercased()
                            return (lower == lowerID || lower.hasPrefix(lowerID + ".")) ? (appIdId, identifier) : nil
                        }
                    }

                    guard !matchingAppIDs.isEmpty else {
                        if let archive = fallbackArchive {
                            fallbackApps.append((id, appName, archive, L("No matching App ID. Falling back to full local signing.")))
                        } else {
                            immediateFailures.append((id, appName, L("No App ID for %@ in this Apple Account. Import the original IPA to reinstall.", id)))
                        }
                        continue
                    }

                    var freshBytes: [Data] = []
                    var freshMetas: [ArcaDeviceProfileSummary] = []
                    var superseded = Set<String>()
                    var needsFullResign = false
                    var perAppError: String? = nil

                    let totalProfiles = max(matchingAppIDs.count, 1)
                    for (pIdx, entry) in matchingAppIDs.enumerated() {
                        let frac = 0.40 + (Double(pIdx) / Double(totalProfiles)) * 0.30
                        DispatchQueue.main.async {
                            let stepText = totalProfiles > 1 ? "获取描述文件 \(pIdx + 1)/\(totalProfiles)…" : "获取新描述文件…"
                            self.trackedRenewals[id]?.statusText = stepText
                            self.trackedRenewals[id]?.progress = frac
                            self.updateInstalledRenewal(id: id, state: .renewing(progress: frac, stage: stepText), notify: false)
                            self.rebuildRenewalCapsule()
                        }

                        do {
                            let profRes = try portal.call("profile", resolvedTeamID, ["appIdId": entry.appIdId], true)
                            guard let profDict = profRes["provisioningProfile"] as? Dict,
                                  let rawProf = bytes(profDict["encodedProfile"]),
                                  !rawProf.isEmpty,
                                  let newMeta = ArcaP06DeviceBridge.parseProfileMetadata(rawProf) else {
                                perAppError = "Apple 未返回有效的描述文件（\(entry.identifier)）"
                                break
                            }
                            if let existingList = snapshotDeviceProfiles[entry.identifier]
                                ?? snapshotDeviceProfiles.first(where: { $0.key.lowercased() == entry.identifier.lowercased() })?.value {
                                let existingHashes = existingList.reduce(into: Set<Data>()) { $0.formUnion($1.certFingerprints) }
                                if !existingHashes.isEmpty && !newMeta.certFingerprints.isEmpty && existingHashes.isDisjoint(with: newMeta.certFingerprints) {
                                    needsFullResign = true
                                    break
                                }
                                for old in existingList where !old.uuid.isEmpty && old.uuid != newMeta.uuid {
                                    superseded.insert(old.uuid)
                                }
                            }
                            freshBytes.append(rawProf)
                            freshMetas.append(newMeta)
                        } catch {
                            perAppError = ArcaEngineErrorFormatter.message(for: error)
                            break
                        }
                    }

                    if needsFullResign {
                        if let archive = fallbackArchive {
                            fallbackApps.append((id, appName, archive, "检测到签名证书已更新，自动无缝回退到 zsign 完整重签"))
                        } else {
                            immediateFailures.append((id, appName, "签名证书已变更，仅刷新描述文件无法启动，请点击右上角「+」导入原 IPA 重新签名安装"))
                        }
                    } else if let err = perAppError {
                        immediateFailures.append((id, appName, err))
                    } else if !freshBytes.isEmpty {
                        readyApps.append(ReadyAppBatch(
                            id: id,
                            name: appName,
                            profileBytes: freshBytes,
                            metas: freshMetas,
                            supersededUUIDs: superseded
                        ))
                    }
                }

                // Single reused RSD + MisagentClient tunnel for ALL eligible apps in this batch!
                var batchWriteError: String? = nil
                var batchWriteCode: Int32 = 0
                if !readyApps.isEmpty {
                    let allProfiles = readyApps.flatMap(\.profileBytes)
                    let allSuperseded = Array(readyApps.reduce(into: Set<String>()) { $0.formUnion($1.supersededUUIDs) })
                    DispatchQueue.main.async {
                        for item in readyApps {
                            self.trackedRenewals[item.id]?.statusText = "写入描述文件…"
                            self.trackedRenewals[item.id]?.progress = 0.85
                            self.updateInstalledRenewal(id: item.id, state: .renewing(progress: 0.85, stage: "写入描述文件…"), notify: false)
                        }
                        self.renewalBatchLogs.append(ArcaTaskLogEntry(
                            timestamp: Date(),
                            source: "Arca",
                            message: "单隧道合并写入 \(readyApps.count) 个应用共 \(allProfiles.count) 份描述文件并清理 \(allSuperseded.count) 份旧记录"
                        ))
                        self.rebuildRenewalCapsule()
                    }

                    var activeEndpoint = endpoint
                    var rc = ArcaP06DeviceBridge.replaceProfiles(
                        record: recordData,
                        ip: activeEndpoint.ip,
                        port: activeEndpoint.port,
                        profilesToInstall: allProfiles,
                        uuidsToRemove: allSuperseded
                    )
                    if rc == 1 || rc == 2 || rc == 17 {
                        if port.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                            Self.invalidateCachedLoopbackPort(for: host)
                        }
                        Thread.sleep(forTimeInterval: 0.45)
                        if let fresh = try? self.resolveEndpointSynchronously(host: host, port: port, bypassCache: true) {
                            activeEndpoint = fresh
                        }
                        rc = ArcaP06DeviceBridge.replaceProfiles(
                            record: recordData,
                            ip: activeEndpoint.ip,
                            port: activeEndpoint.port,
                            profilesToInstall: allProfiles,
                            uuidsToRemove: allSuperseded
                        )
                    }
                    batchWriteCode = rc
                    if rc != 0 {
                        batchWriteError = ArcaP06DeviceBridge.errorMessage(for: rc)
                    }
                }

                releasedEarly = true
                sem.signal()

                DispatchQueue.main.async {
                    let end = Date()
                    for failure in immediateFailures {
                        self.trackedRenewals[failure.id]?.statusText = "失败"
                        self.trackedRenewals[failure.id]?.tone = .error
                        self.trackedRenewals[failure.id]?.isLoading = false
                        self.trackedRenewals[failure.id]?.endedAt = end
                        self.renewalBatchLogs.append(ArcaTaskLogEntry(timestamp: end, source: failure.name, message: "续签失败：\(failure.reason)"))
                        self.updateInstalledRenewal(id: failure.id, state: .failed(reason: failure.reason), notify: false)
                    }

                    if let writeErr = batchWriteError {
                        for item in readyApps {
                            if batchWriteCode == 17, let archive = ArcaManagedAppStore.loadArchive(forBundleID: item.id) {
                                fallbackApps.append((item.id, item.name, archive, "misagent 热更新未接受，自动无缝回退到 zsign 完整重签"))
                            } else {
                                self.trackedRenewals[item.id]?.statusText = "失败"
                                self.trackedRenewals[item.id]?.tone = .error
                                self.trackedRenewals[item.id]?.isLoading = false
                                self.trackedRenewals[item.id]?.endedAt = end
                                self.renewalBatchLogs.append(ArcaTaskLogEntry(timestamp: end, source: item.name, message: "续签失败：\(writeErr)"))
                                self.updateInstalledRenewal(id: item.id, state: .failed(reason: writeErr), notify: false)
                            }
                        }
                    } else {
                        for item in readyApps {
                            for meta in item.metas {
                                self.deviceProfilesByBundleID[meta.bundleID] = [meta]
                            }
                            self.trackedRenewals[item.id]?.statusText = "续签成功"
                            self.trackedRenewals[item.id]?.tone = .success
                            self.trackedRenewals[item.id]?.isLoading = false
                            self.trackedRenewals[item.id]?.progress = 1.0
                            self.trackedRenewals[item.id]?.endedAt = end
                            self.renewalBatchLogs.append(ArcaTaskLogEntry(timestamp: end, source: item.name, message: "单隧道原子续签完成（\(item.profileBytes.count) 份描述文件）"))
                            self.updateInstalledRenewal(id: item.id, state: .succeeded(note: "续签成功"), notify: false)
                        }
                    }

                    for fb in fallbackApps {
                        self.renewalBatchLogs.append(ArcaTaskLogEntry(timestamp: Date(), source: fb.name, message: fb.reason))
                        self.trackedRenewals[fb.id]?.isLoading = false
                        self.updateInstalledRenewal(id: fb.id, state: .idle, notify: false)
                        self.runFullArchiveResign(id: fb.id, appName: fb.name, saved: saved, recordData: recordData, archive: fb.archive)
                    }

                    self.rebuildRenewalCapsule()
                    self.finishBatchSelfRenewal(token: token, nonSelfIDs: nonSelfIDs, includesSelf: includesSelf, selfID: selfID)
                }
            } catch {
                let msg = ArcaEngineErrorFormatter.message(for: error)
                DispatchQueue.main.async {
                    let end = Date()
                    for id in orderedDisplayIDs {
                        let name = nameByID[id] ?? id
                        self.trackedRenewals[id]?.statusText = "失败"
                        self.trackedRenewals[id]?.tone = .error
                        self.trackedRenewals[id]?.isLoading = false
                        self.trackedRenewals[id]?.endedAt = end
                        self.renewalBatchLogs.append(ArcaTaskLogEntry(timestamp: end, source: name, message: "续签失败：\(msg)"))
                        self.updateInstalledRenewal(id: id, state: .failed(reason: msg), notify: false)
                    }
                    if self.activeBatchRenewalToken == token {
                        self.activeBatchRenewalToken = nil
                    }
                    self.rebuildRenewalCapsule()
                }
            }
        }
    }

    private func finishBatchSelfRenewal(
        token: UUID,
        nonSelfIDs: [String],
        includesSelf: Bool,
        selfID: String?
    ) {
        Task { @MainActor [weak self] in
            guard let self else { return }
            let waitDeadline = Date().addingTimeInterval(180)
            while Date() < waitDeadline {
                guard self.activeBatchRenewalToken == token else { return }
                let anyNonSelfLoading = nonSelfIDs.contains { self.trackedRenewals[$0]?.isLoading == true }
                if !anyNonSelfLoading { break }
                try? await Task.sleep(nanoseconds: 200_000_000)
            }
            guard self.activeBatchRenewalToken == token else { return }
            if includesSelf, let ownID = selfID {
                self.trackedRenewals[ownID]?.isLoading = false
                self.updateInstalledRenewal(id: ownID, state: .idle, notify: false)
                self.renewAppInternal(id: ownID, forceFullResign: false)
                let selfDeadline = Date().addingTimeInterval(120)
                while Date() < selfDeadline {
                    guard self.activeBatchRenewalToken == token else { return }
                    if self.trackedRenewals[ownID]?.isLoading != true { break }
                    try? await Task.sleep(nanoseconds: 200_000_000)
                }
            }
            if self.activeBatchRenewalToken == token {
                self.activeBatchRenewalToken = nil
            }
            if !self.trackedRenewals.values.contains(where: { $0.isLoading }) {
                self.refreshInstalledApps(silent: true)
            }
        }
    }

    func renewApp(id: String) {
        renewAppInternal(id: id, forceFullResign: false)
    }

    func forceFullResignApp(id: String) {
        renewAppInternal(id: id, forceFullResign: true)
    }

    private func renewAppInternal(id: String, forceFullResign: Bool) {
        guard let idx = installedApps.firstIndex(where: { $0.id == id }) else { return }
        if case .renewing = installedApps[idx].renewalState { return }
        let appName = installedApps[idx].name

        guard authState.keychain.hasSavedSession, let saved = try? ArcaCredentialStore.load() else {
            updateInstalledRenewal(id: id, state: .failed(reason: "请先登录 Apple 账户"))
            return
        }
        guard let recordData = ArcaPairingVault.loadRecord().data else {
            updateInstalledRenewal(id: id, state: .failed(reason: "缺少本机配对记录"))
            return
        }

        let localArchive = ArcaManagedAppStore.loadArchive(forBundleID: id)
        if !forceFullResign {
            // Smart Dual-Path Renewal v2:
            // Try 1.5s atomic misagent profile replacement FIRST (verifying AMFI cert fingerprint match
            // and cleaning up superseded UUIDs in ONE RSD tunnel). If cert rotated or misagent rejects
            // and a local archive exists, seamlessly falls back to full zsign + installation_proxy!
            runAtomicFastPathRenewal(
                id: id,
                appName: appName,
                saved: saved,
                recordData: recordData,
                fallbackArchive: localArchive
            )
            return
        }

        guard let archive = localArchive else {
            updateInstalledRenewal(id: id, state: .failed(reason: "缺少本地 IPA 存档，无法执行完整重签"))
            return
        }

        runFullArchiveResign(
            id: id,
            appName: appName,
            saved: saved,
            recordData: recordData,
            archive: archive
        )
    }

    private func runFullArchiveResign(
        id: String,
        appName: String,
        saved: Dict,
        recordData: Data,
        archive: (manifest: ArcaManagedAppArchive, ipaURL: URL)
    ) {
        let now = Date()
        let hasRunning = trackedRenewals.values.contains { $0.isLoading }
        if !hasRunning {
            trackedRenewals.removeAll()
            trackedRenewalOrder.removeAll()
            renewalBatchLogs.removeAll()
            renewalBatchID = UUID().uuidString
            renewalBatchStartedAt = now
        }

        updateInstalledRenewal(id: id, state: .renewing(progress: 0.08, stage: "准备完整重签…"), notify: false)
        trackedRenewals[id] = TrackedP06Renewal(
            id: id,
            name: appName,
            statusText: "准备完整重签…",
            tone: .active,
            isLoading: true,
            progress: 0.08,
            startedAt: now,
            endedAt: nil
        )
        if !trackedRenewalOrder.contains(id) {
            trackedRenewalOrder.append(id)
        }
        renewalBatchLogs.append(ArcaTaskLogEntry(timestamp: now, source: appName, message: "启动本地完整重签（zsign + 零压缩安装，保留应用数据）"))
        activeCapsuleKind = .renewal
        rebuildRenewalCapsule()

        let isSelfRefresh = (id == Bundle.main.bundleIdentifier)
        var bgTaskID: UIBackgroundTaskIdentifier = .invalid
        if isSelfRefresh {
            bgTaskID = UIApplication.shared.beginBackgroundTask(withName: "ArcaSelfRefresh") {
                if bgTaskID != .invalid {
                    UIApplication.shared.endBackgroundTask(bgTaskID)
                    bgTaskID = .invalid
                }
            }
            renewalBatchLogs.append(ArcaTaskLogEntry(timestamp: Date(), source: appName, message: "检测到自续签：安装最后一步 App 会短暂退出更新，重开即可查看新到期时间"))
            rebuildRenewalCapsule()
        }

        let host = hostIP
        let port = rpPort
        let vault = signingVault
        let cache = resourceCache
        let guardLock = submissionGuard
        let sem = p06WorkSemaphore
        let portal = makeResilientPortal(saved: saved)

        let bridge = ArcaP06ProgressBridge { [weak self] phase, pct in
            guard let self else { return }
            let frac: Double
            let stageText: String
            if phase == 1 {
                frac = 0.45 + Double(pct) * 0.25 / 100.0
                stageText = "传输包体 \(pct)%"
            } else {
                frac = 0.70 + Double(pct) * 0.28 / 100.0
                stageText = "系统安装 \(pct)%"
            }
            self.trackedRenewals[id]?.progress = frac
            self.trackedRenewals[id]?.statusText = stageText
            self.updateInstalledRenewal(id: id, state: .renewing(progress: frac, stage: stageText), notify: false)
            self.rebuildRenewalCapsule()
        }
        activeInstallBridges[id] = bridge

        DispatchQueue.global(qos: .userInitiated).async {
            sem.wait()
            defer {
                sem.signal()
                if bgTaskID != .invalid {
                    DispatchQueue.main.async {
                        UIApplication.shared.endBackgroundTask(bgTaskID)
                    }
                }
            }

            let tempRoot = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
            let workDir = tempRoot.appendingPathComponent("arca-renew-\(UUID().uuidString.prefix(8))", isDirectory: true)
            defer { try? FileManager.default.removeItem(at: workDir) }

            do {
                try FileManager.default.createDirectory(at: workDir, withIntermediateDirectories: true)
                DispatchQueue.main.async {
                    self.trackedRenewals[id]?.statusText = "解包并核验资源…"
                    self.trackedRenewals[id]?.progress = 0.16
                    self.updateInstalledRenewal(id: id, state: .renewing(progress: 0.16, stage: "解包并核验资源…"), notify: false)
                    self.renewalBatchLogs.append(ArcaTaskLogEntry(timestamp: Date(), source: appName, message: "读取本地存档并复用既有签名资源"))
                    self.rebuildRenewalCapsule()
                }

                let pkg = try Package(
                    input: archive.ipaURL,
                    work: workDir,
                    remove: Set(archive.manifest.excludedExtensionFolders)
                )
                let resolvedDevice = try self.resolveDeviceSynchronously(host: host, port: port, forceD13: false)
                let endpoint = try self.resolveEndpointSynchronously(host: host, port: port)

                let upstream = AppleAccountProvider(
                    api: portal,
                    vault: vault,
                    accountFingerprint: portal.accountFingerprint,
                    cache: cache,
                    guardLock: guardLock,
                    forceOnlineRefresh: true
                )
                let provider = CachedMaterialProvider(upstream: upstream)
                let plan = try provider.preparePlan(
                    package: pkg,
                    device: resolvedDevice,
                    allowDegradations: archive.manifest.allowDegradations
                )

                DispatchQueue.main.async {
                    self.trackedRenewals[id]?.statusText = "本地重签名中…"
                    self.trackedRenewals[id]?.progress = 0.32
                    self.updateInstalledRenewal(id: id, state: .renewing(progress: 0.32, stage: "本地重签名中…"), notify: false)
                    self.renewalBatchLogs.append(ArcaTaskLogEntry(timestamp: Date(), source: appName, message: "刷新描述文件并执行 zsign 本地重签名"))
                    self.rebuildRenewalCapsule()
                }

                let materials = try provider.fulfill(plan: plan)
                let signedBundle = try pkg.sign(plan: plan, materials: materials)
                // Zero-compression ZIP Store (level 0) cuts repack time & CPU waste for local installd!
                let packedIPA = try signedBundle.exportIPA(compressionLevel: 0)

                DispatchQueue.main.async {
                    self.trackedRenewals[id]?.statusText = "上传并覆盖安装…"
                    self.trackedRenewals[id]?.progress = 0.45
                    self.updateInstalledRenewal(id: id, state: .renewing(progress: 0.45, stage: "上传并覆盖安装…"), notify: false)
                    self.renewalBatchLogs.append(ArcaTaskLogEntry(timestamp: Date(), source: appName, message: "校验通过，通过 AFC + installation_proxy 原地覆盖更新"))
                    self.rebuildRenewalCapsule()
                }

                var activeEndpoint = endpoint
                var rc = ArcaP06DeviceBridge.installIPA(
                    record: recordData,
                    ip: activeEndpoint.ip,
                    port: activeEndpoint.port,
                    ipaURL: packedIPA,
                    isUpgrade: true,
                    bridge: bridge
                )
                // If cached loopback port was stale or tunnel reset on cold start (rc == 1 or 2), re-discover once locally.
                if (rc == 1 || rc == 2) && port.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    Self.invalidateCachedLoopbackPort(for: host)
                    Thread.sleep(forTimeInterval: 0.45)
                    if let fresh = try? self.resolveEndpointSynchronously(host: host, port: port, bypassCache: true) {
                        activeEndpoint = fresh
                        rc = ArcaP06DeviceBridge.installIPA(
                            record: recordData,
                            ip: activeEndpoint.ip,
                            port: activeEndpoint.port,
                            ipaURL: packedIPA,
                            isUpgrade: true,
                            bridge: bridge
                        )
                    }
                }
                guard rc == 0 else {
                    throw Issue(ArcaP06DeviceBridge.errorMessage(for: rc))
                }

                DispatchQueue.main.async {
                    self.activeInstallBridges.removeValue(forKey: id)
                    let end = Date()
                    self.trackedRenewals[id]?.statusText = "续签成功"
                    self.trackedRenewals[id]?.tone = .success
                    self.trackedRenewals[id]?.isLoading = false
                    self.trackedRenewals[id]?.progress = 1.0
                    self.trackedRenewals[id]?.endedAt = end
                    self.renewalBatchLogs.append(ArcaTaskLogEntry(timestamp: end, source: appName, message: "续签完成，正在回读新到期时间"))
                    self.updateInstalledRenewal(id: id, state: .succeeded(note: "续签成功"), notify: false)
                    self.rebuildRenewalCapsule()
                    if !self.trackedRenewals.values.contains(where: { $0.isLoading }) {
                        self.refreshInstalledApps(silent: true)
                    }
                }
            } catch {
                let msg = ArcaEngineErrorFormatter.message(for: error)
                DispatchQueue.main.async {
                    self.activeInstallBridges.removeValue(forKey: id)
                    let end = Date()
                    self.trackedRenewals[id]?.statusText = "失败"
                    self.trackedRenewals[id]?.tone = .error
                    self.trackedRenewals[id]?.isLoading = false
                    self.trackedRenewals[id]?.endedAt = end
                    self.renewalBatchLogs.append(ArcaTaskLogEntry(timestamp: end, source: appName, message: "失败：\(msg)"))
                    self.updateInstalledRenewal(id: id, state: .failed(reason: msg), notify: false)
                    self.rebuildRenewalCapsule()
                }
            }
        }
    }

    private func runAtomicFastPathRenewal(
        id: String,
        appName: String,
        saved: Dict,
        recordData: Data,
        fallbackArchive: (manifest: ArcaManagedAppArchive, ipaURL: URL)?
    ) {
        let now = Date()
        let hasRunning = trackedRenewals.values.contains { $0.isLoading }
        if !hasRunning {
            trackedRenewals.removeAll()
            trackedRenewalOrder.removeAll()
            renewalBatchLogs.removeAll()
            renewalBatchID = UUID().uuidString
            renewalBatchStartedAt = now
        }

        updateInstalledRenewal(id: id, state: .renewing(progress: 0.15, stage: "拉取描述文件…"), notify: false)
        trackedRenewals[id] = TrackedP06Renewal(
            id: id,
            name: appName,
            statusText: "极速续签中…",
            tone: .active,
            isLoading: true,
            progress: 0.15,
            startedAt: now,
            endedAt: nil
        )
        if !trackedRenewalOrder.contains(id) {
            trackedRenewalOrder.append(id)
        }
        renewalBatchLogs.append(ArcaTaskLogEntry(timestamp: now, source: appName, message: "启动极速原子续签（AMFI 证书校验 + 单隧道 misagent 热更新并清理旧描述文件）"))
        activeCapsuleKind = .renewal
        rebuildRenewalCapsule()

        let host = hostIP
        let port = rpPort
        let knownTeamID = account.teamID ?? lastVerifiedTeamID
        let snapshotDeviceProfiles = deviceProfilesByBundleID
        let sem = p06WorkSemaphore
        let portal = makeResilientPortal(saved: saved)

        DispatchQueue.global(qos: .userInitiated).async {
            sem.wait()
            var releasedSemaphoreEarly = false
            defer {
                if !releasedSemaphoreEarly { sem.signal() }
            }
            do {
                let endpoint = try self.resolveEndpointSynchronously(host: host, port: port)
                let resolvedTeamID: String
                if let tid = knownTeamID, !tid.isEmpty {
                    resolvedTeamID = tid
                } else {
                    let teamsRes = try portal.call("teams", "", [:], false)
                    guard let teams = teamsRes["teams"] as? [Dict],
                          let tid = teams.first?["teamId"] as? String,
                          !tid.isEmpty else {
                        throw Issue("无法获取当前 Apple 账户团队 ID")
                    }
                    resolvedTeamID = tid
                }

                DispatchQueue.main.async {
                    self.trackedRenewals[id]?.statusText = L("Matching App ID…")
                    self.trackedRenewals[id]?.progress = 0.30
                    self.updateInstalledRenewal(id: id, state: .renewing(progress: 0.30, stage: L("Matching App ID…")), notify: false)
                    self.rebuildRenewalCapsule()
                }

                // Share 45s in-memory App IDs cache across batch renewals (isolated by account + team!)
                let cacheKey = "\(portal.accountFingerprint)/\(resolvedTeamID)"
                let idRows: [Dict] = try {
                    Self.portalIDsCacheLock.lock()
                    let cached = Self.cachedPortalAppIDs[cacheKey]
                    Self.portalIDsCacheLock.unlock()
                    if let cached, Date().timeIntervalSince(cached.fetchedAt) < 45 {
                        return cached.rows
                    }
                    let idsRes = try portal.call("ids", resolvedTeamID, [:], false)
                    let fetched = idsRes["appIds"] as? [Dict] ?? []
                    Self.portalIDsCacheLock.lock()
                    Self.cachedPortalAppIDs[cacheKey] = (rows: fetched, fetchedAt: Date())
                    Self.portalIDsCacheLock.unlock()
                    return fetched
                }()

                let lowerID = id.lowercased()
                // Exact on-device profile identifier matching (avoids querying orphaned/deleted extension App IDs!)
                let installedProfileIDsLower = Set(
                    snapshotDeviceProfiles.keys
                        .map { $0.lowercased() }
                        .filter { $0 == lowerID || $0.hasPrefix(lowerID + ".") }
                )

                var matchingAppIDs: [(appIdId: String, identifier: String)] = idRows.compactMap { row in
                    guard let appIdId = row["appIdId"] as? String,
                          let identifier = row["identifier"] as? String else { return nil }
                    let lower = identifier.lowercased()
                    if !installedProfileIDsLower.isEmpty {
                        return installedProfileIDsLower.contains(lower) ? (appIdId, identifier) : nil
                    }
                    if lower == lowerID || lower.hasPrefix(lowerID + ".") {
                        return (appIdId, identifier)
                    }
                    return nil
                }
                if matchingAppIDs.isEmpty {
                    matchingAppIDs = idRows.compactMap { row in
                        guard let appIdId = row["appIdId"] as? String,
                              let identifier = row["identifier"] as? String else { return nil }
                        let lower = identifier.lowercased()
                        return (lower == lowerID || lower.hasPrefix(lowerID + ".")) ? (appIdId, identifier) : nil
                    }
                }

                guard !matchingAppIDs.isEmpty else {
                    if let archive = fallbackArchive {
                        releasedSemaphoreEarly = true
                        sem.signal()
                        DispatchQueue.main.async {
                            self.renewalBatchLogs.append(ArcaTaskLogEntry(timestamp: Date(), source: appName, message: L("No matching App ID. Falling back to full local signing.")))
                            self.trackedRenewals[id]?.isLoading = false
                            self.updateInstalledRenewal(id: id, state: .idle, notify: false)
                            self.runFullArchiveResign(id: id, appName: appName, saved: saved, recordData: recordData, archive: archive)
                        }
                        return
                    }
                    throw Issue(L("No App ID for %@ in this Apple Account. Import the original IPA to reinstall.", id))
                }

                // 1. Download all fresh profiles & verify AMFI certificate fingerprint compatibility BEFORE writing!
                var freshProfileBytes: [Data] = []
                var freshMetas: [ArcaDeviceProfileSummary] = []
                var supersededUUIDs = Set<String>()
                let totalProfiles = max(matchingAppIDs.count, 1)

                for (profileIdx, entry) in matchingAppIDs.enumerated() {
                    let frac = 0.40 + (Double(profileIdx) / Double(totalProfiles)) * 0.35
                    DispatchQueue.main.async {
                        let stepText = totalProfiles > 1 ? "获取描述文件 \(profileIdx + 1)/\(totalProfiles)…" : "获取新描述文件…"
                        self.trackedRenewals[id]?.statusText = stepText
                        self.trackedRenewals[id]?.progress = frac
                        self.updateInstalledRenewal(id: id, state: .renewing(progress: frac, stage: stepText), notify: false)
                        self.rebuildRenewalCapsule()
                    }

                    let profRes = try portal.call("profile", resolvedTeamID, ["appIdId": entry.appIdId], true)
                    guard let profDict = profRes["provisioningProfile"] as? Dict,
                          let rawProf = bytes(profDict["encodedProfile"]),
                          !rawProf.isEmpty,
                          let newMeta = ArcaP06DeviceBridge.parseProfileMetadata(rawProf) else {
                        throw Issue("Apple 未返回有效的描述文件（\(entry.identifier)）")
                    }

                    // AMFI Certificate Fingerprint Check:
                    // If the device already holds a profile for this identifier and its signing cert has ZERO overlap
                    // with the fresh profile's certs, profile-only swap would fail AMFI at launch -> auto-fallback to zsign!
                    if let existingList = snapshotDeviceProfiles[entry.identifier] ?? snapshotDeviceProfiles.first(where: { $0.key.lowercased() == entry.identifier.lowercased() })?.value {
                        let existingHashes = existingList.reduce(into: Set<Data>()) { $0.formUnion($1.certFingerprints) }
                        if !existingHashes.isEmpty && !newMeta.certFingerprints.isEmpty && existingHashes.isDisjoint(with: newMeta.certFingerprints) {
                            if let archive = fallbackArchive {
                                releasedSemaphoreEarly = true
                                sem.signal()
                                DispatchQueue.main.async {
                                    self.renewalBatchLogs.append(ArcaTaskLogEntry(timestamp: Date(), source: appName, message: "检测到签名证书已更新，自动无缝回退到 zsign 完整重签"))
                                    self.trackedRenewals[id]?.isLoading = false
                                    self.updateInstalledRenewal(id: id, state: .idle, notify: false)
                                    self.runFullArchiveResign(id: id, appName: appName, saved: saved, recordData: recordData, archive: archive)
                                }
                                return
                            }
                            throw Issue("签名证书已变更，仅刷新描述文件无法启动，请点击右上角「+」导入原 IPA 重新签名安装")
                        }
                        for old in existingList where !old.uuid.isEmpty && old.uuid != newMeta.uuid {
                            supersededUUIDs.insert(old.uuid)
                        }
                    }

                    freshProfileBytes.append(rawProf)
                    freshMetas.append(newMeta)
                }

                // 2. Atomically install ALL profiles + remove ALL superseded UUIDs over ONE single RSD + MisagentClient tunnel!
                DispatchQueue.main.async {
                    self.trackedRenewals[id]?.statusText = "写入描述文件…"
                    self.trackedRenewals[id]?.progress = 0.85
                    self.renewalBatchLogs.append(ArcaTaskLogEntry(timestamp: Date(), source: appName, message: "单隧道原子写入 \(freshProfileBytes.count) 份描述文件并清理 \(supersededUUIDs.count) 份旧记录"))
                    self.updateInstalledRenewal(id: id, state: .renewing(progress: 0.85, stage: "写入描述文件…"), notify: false)
                    self.rebuildRenewalCapsule()
                }

                var activeEndpoint = endpoint
                let removeList = Array(supersededUUIDs)
                var rc = ArcaP06DeviceBridge.replaceProfiles(
                    record: recordData,
                    ip: activeEndpoint.ip,
                    port: activeEndpoint.port,
                    profilesToInstall: freshProfileBytes,
                    uuidsToRemove: removeList
                )
                if rc == 1 || rc == 2 || rc == 17 {
                    if port.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        Self.invalidateCachedLoopbackPort(for: host)
                    }
                    Thread.sleep(forTimeInterval: 0.45)
                    if let fresh = try? self.resolveEndpointSynchronously(host: host, port: port, bypassCache: true) {
                        activeEndpoint = fresh
                    }
                    rc = ArcaP06DeviceBridge.replaceProfiles(
                        record: recordData,
                        ip: activeEndpoint.ip,
                        port: activeEndpoint.port,
                        profilesToInstall: freshProfileBytes,
                        uuidsToRemove: removeList
                    )
                }

                // If misagent still rejected (rc == 17) and we own a local IPA archive, fall back to full zsign!
                if rc == 17, let archive = fallbackArchive {
                    releasedSemaphoreEarly = true
                    sem.signal()
                    DispatchQueue.main.async {
                        self.renewalBatchLogs.append(ArcaTaskLogEntry(timestamp: Date(), source: appName, message: "misagent 热更新未接受，自动无缝回退到 zsign 完整重签"))
                        self.trackedRenewals[id]?.isLoading = false
                        self.updateInstalledRenewal(id: id, state: .idle, notify: false)
                        self.runFullArchiveResign(id: id, appName: appName, saved: saved, recordData: recordData, archive: archive)
                    }
                    return
                }
                guard rc == 0 else {
                    throw Issue(ArcaP06DeviceBridge.errorMessage(for: rc))
                }

                DispatchQueue.main.async {
                    for meta in freshMetas {
                        self.deviceProfilesByBundleID[meta.bundleID] = [meta]
                    }
                    let end = Date()
                    self.trackedRenewals[id]?.statusText = "续签成功"
                    self.trackedRenewals[id]?.tone = .success
                    self.trackedRenewals[id]?.isLoading = false
                    self.trackedRenewals[id]?.progress = 1.0
                    self.trackedRenewals[id]?.endedAt = end
                    self.renewalBatchLogs.append(ArcaTaskLogEntry(timestamp: end, source: appName, message: "极速原子续签完成（单隧道更新 \(freshProfileBytes.count) 份描述文件，已清理 \(removeList.count) 份旧文件）"))
                    self.updateInstalledRenewal(id: id, state: .succeeded(note: "续签成功"), notify: false)
                    self.rebuildRenewalCapsule()
                    if !self.trackedRenewals.values.contains(where: { $0.isLoading }) {
                        self.refreshInstalledApps(silent: true)
                    }
                }
            } catch {
                let msg = ArcaEngineErrorFormatter.message(for: error)
                DispatchQueue.main.async {
                    let end = Date()
                    self.trackedRenewals[id]?.statusText = "失败"
                    self.trackedRenewals[id]?.tone = .error
                    self.trackedRenewals[id]?.isLoading = false
                    self.trackedRenewals[id]?.endedAt = end
                    self.renewalBatchLogs.append(ArcaTaskLogEntry(timestamp: end, source: appName, message: "失败：\(msg)"))
                    self.updateInstalledRenewal(id: id, state: .failed(reason: msg), notify: false)
                    self.rebuildRenewalCapsule()
                }
            }
        }
    }

    private func rebuildRenewalCapsule() {
        let ordered = trackedRenewalOrder.compactMap { trackedRenewals[$0] }
        guard !ordered.isEmpty else {
            onChange?()
            return
        }
        let running = ordered.filter { $0.isLoading }
        let succeeded = ordered.filter { !$0.isLoading && $0.tone == .success }
        let failed = ordered.filter { !$0.isLoading && $0.tone == .error }
        let avgProgress = ordered.map(\.progress).reduce(0, +) / Double(ordered.count)
        let subItems: [ArcaCapsuleTaskItem] = ordered.map { item in
            ArcaCapsuleTaskItem(
                id: item.id,
                title: item.name,
                statusText: item.statusText,
                tone: item.tone,
                isLoading: item.isLoading,
                progress: item.progress,
                canCancel: item.isLoading
            )
        }

        // Low-noise capsule rule:
        // - Always show on ANY error so user can expand detailed logs.
        // - Show on multi-app batch renewals (ordered.count > 1) for aggregate progress.
        // - Stay quiet during single-app renewal & single-app success (the app card's own
        //   liquid progress pill + green checkmark already gives crisp, direct feedback!).
        if !running.isEmpty {
            if ordered.count == 1 && failed.isEmpty {
                if activeCapsuleKind == .renewal && statusCapsule?.tone != .error {
                    statusCapsule = nil
                }
                onChange?()
                return
            }
            let title = "并行续签（\(ordered.count) 个应用）"
            let message = succeeded.isEmpty
                ? "正在续签 \(running.count) 个应用"
                : "续签中 · \(succeeded.count)/\(ordered.count) 完成"
            statusCapsule = ArcaStatusCapsuleModel(
                id: renewalBatchID,
                title: title,
                message: message,
                stageSummary: "\(running.count) 个进行中 · \(succeeded.count) 个已完成",
                tone: .active,
                isLoading: true,
                progress: avgProgress,
                startedAt: renewalBatchStartedAt,
                endedAt: nil,
                logs: renewalBatchLogs,
                subTasks: subItems,
                canCancel: true,
                canRetry: false,
                autoDismissAfter: nil
            )
        } else {
            let end = ordered.compactMap(\.endedAt).max() ?? Date()
            if !failed.isEmpty {
                statusCapsule = ArcaStatusCapsuleModel(
                    id: renewalBatchID,
                    title: ordered.count == 1 ? "续签失败" : "续签结果",
                    message: ordered.count == 1 ? "\(failed[0].name) 续签失败" : "\(succeeded.count) 成功 · \(failed.count) 失败",
                    stageSummary: "请查看详情日志",
                    tone: .error,
                    isLoading: false,
                    progress: nil,
                    startedAt: renewalBatchStartedAt,
                    endedAt: end,
                    logs: renewalBatchLogs,
                    subTasks: subItems,
                    canCancel: false,
                    canRetry: false,
                    autoDismissAfter: nil
                )
            } else if ordered.count == 1 {
                if activeCapsuleKind == .renewal {
                    statusCapsule = nil
                    activeCapsuleKind = .none
                }
            } else if succeeded.isEmpty {
                statusCapsule = nil
                activeCapsuleKind = .none
            } else {
                let msg = "已完成 \(succeeded.count) 个应用续签"
                statusCapsule = ArcaStatusCapsuleModel(
                    id: renewalBatchID,
                    title: "续签完成",
                    message: msg,
                    stageSummary: "全部完成 · \(succeeded.count)/\(ordered.count)",
                    tone: .success,
                    isLoading: false,
                    progress: 1.0,
                    startedAt: renewalBatchStartedAt,
                    endedAt: end,
                    logs: renewalBatchLogs,
                    subTasks: subItems,
                    canCancel: false,
                    canRetry: false,
                    autoDismissAfter: 1.8
                )
            }
        }
        onChange?()
    }

    private func updateInstalledRenewal(id: String, state: AppRenewalState, notify: Bool = true) {
        guard let idx = installedApps.firstIndex(where: { $0.id == id }) else { return }
        switch state {
        case .succeeded(let note):
            ArcaDiagnosticLogStore.shared.record(
                category: .renewal,
                level: .success,
                message: "\(installedApps[idx].name) · \(note)"
            )
            recordPortalVerified(summary: L("Online · Renewal verified"))
        case .failed(let reason):
            ArcaDiagnosticLogStore.shared.record(
                category: .renewal,
                level: .error,
                message: "\(installedApps[idx].name) · \(reason)"
            )
        default:
            break
        }
        installedApps[idx].renewalState = state
        if notify { onChange?() }
    }

    func cancelActiveTask() {
        switch activeCapsuleKind {
        case .auth:
            cancelAuth()
        case .connectionCheck, .pairing:
            activeDiscovery?.cancel()
            activeDiscovery = nil
            activeDeviceBridge?.stop()
            activeDeviceBridge = nil
        case .resourceRefresh, .signing:
            cancelActiveSigning()
        case .renewal:
            activeBatchRenewalToken = nil
            for b in activeInstallBridges.values { b.cancel() }
            activeInstallBridges.removeAll()
            for id in trackedRenewalOrder where trackedRenewals[id]?.isLoading == true {
                trackedRenewals[id]?.isLoading = false
                trackedRenewals[id]?.statusText = "已取消"
                trackedRenewals[id]?.endedAt = Date()
                updateInstalledRenewal(id: id, state: .idle, notify: false)
            }
            rebuildRenewalCapsule()
        case .ipaDownload:
            activeIPADownloader?.cancel()
            activeIPADownloader = nil
            statusCapsule = nil
            activeCapsuleKind = .none
            onChange?()
        case .none:
            break
        }
    }

    func cancelSubTask(id: String) {
        if activeCapsuleKind == .renewal {
            activeInstallBridges[id]?.cancel()
            activeInstallBridges.removeValue(forKey: id)
            if var item = trackedRenewals[id], item.isLoading {
                item.isLoading = false
                item.statusText = "已取消"
                item.endedAt = Date()
                trackedRenewals[id] = item
                renewalBatchLogs.append(ArcaTaskLogEntry(timestamp: Date(), source: item.name, message: "用户已单独取消"))
                updateInstalledRenewal(id: id, state: .idle, notify: false)
                rebuildRenewalCapsule()
            }
            return
        }
        cancelActiveTask()
    }

    func retryActiveTask() {
        switch activeCapsuleKind {
        case .connectionCheck, .pairing:
            verifyLoopbackConnection(host: hostIP, port: rpPort, forceD13: true)
        case .resourceRefresh:
            refreshDeveloperResources()
        case .auth:
            if authState.keychain.hasSavedSession {
                verifySavedSession()
            }
        case .ipaDownload:
            if let retryURL = lastDownloadIPAURL, let completion = lastDownloadIPACompletion {
                downloadIPAFromURL(retryURL, onReady: completion)
            }
        case .signing, .renewal, .none:
            break
        }
    }

    func clearTransientCapsule(matchingID id: String) {
        guard statusCapsule?.id == id, statusCapsule?.autoDismissAfter != nil else { return }
        statusCapsule = nil
        activeCapsuleKind = .none
        onChange?()
    }

    func dismissCapsuleByUser() {
        guard statusCapsule != nil else { return }
        statusCapsule = nil
        activeCapsuleKind = .none
        onChange?()
    }

    func toggleSimulatedConnectionFault() {}

    // MARK: - Capsule Helpers

    private func beginCapsule(
        kind: ActiveCapsuleKind,
        title: String,
        message: String,
        stageSummary: String,
        log: String,
        progress: Double? = nil,
        canCancel: Bool = true
    ) {
        let now = Date()
        activeCapsuleKind = kind
        statusCapsule = ArcaStatusCapsuleModel(
            id: UUID().uuidString,
            title: title,
            message: message,
            stageSummary: stageSummary,
            tone: .active,
            isLoading: true,
            progress: progress,
            startedAt: now,
            endedAt: nil,
            logs: [ArcaTaskLogEntry(timestamp: now, message: log)],
            canCancel: canCancel,
            canRetry: false,
            autoDismissAfter: nil
        )
        onChange?()
    }

    private func appendCapsuleProgress(
        message: String? = nil,
        stageSummary: String? = nil,
        log: String,
        progress: Double? = nil
    ) {
        guard let existing = statusCapsule else { return }
        let now = Date()
        var logs = existing.logs
        logs.append(ArcaTaskLogEntry(timestamp: now, message: log))
        if logs.count > 24 { logs.removeFirst(logs.count - 24) }
        statusCapsule = ArcaStatusCapsuleModel(
            id: existing.id,
            title: existing.title,
            message: message ?? existing.message,
            stageSummary: stageSummary ?? existing.stageSummary,
            tone: .active,
            isLoading: true,
            progress: progress ?? existing.progress,
            startedAt: existing.startedAt,
            endedAt: nil,
            logs: logs,
            canCancel: existing.canCancel,
            canRetry: false,
            autoDismissAfter: nil
        )
        onChange?()
    }

    private func diagnosticCategory(for kind: ActiveCapsuleKind) -> ArcaDiagnosticCategory {
        switch kind {
        case .connectionCheck, .pairing: return .device
        case .auth: return .account
        case .resourceRefresh: return .portal
        case .signing, .ipaDownload: return .signing
        case .renewal: return .renewal
        case .none: return .system
        }
    }

    private func recordPortalVerified(summary: String) {
        lastPortalVerifiedAt = Date()
        lastPortalStatusSummary = summary
        authState.developerPortal = .readable(certs: true, appIDs: true, profiles: true)
    }

    private func finishCapsuleSuccess(
        title: String? = nil,
        message: String,
        stageSummary: String,
        log: String,
        autoDismissAfter: TimeInterval = 1.8
    ) {
        let now = Date()
        let prev = statusCapsule
        var logs = prev?.logs ?? []
        logs.append(ArcaTaskLogEntry(timestamp: now, message: log))
        ArcaDiagnosticLogStore.shared.record(
            category: diagnosticCategory(for: activeCapsuleKind),
            level: .success,
            message: "\(title ?? prev?.title ?? L("Completed")) · \(log)"
        )
        statusCapsule = ArcaStatusCapsuleModel(
            id: UUID().uuidString,
            title: title ?? prev?.title ?? "已完成",
            message: message,
            stageSummary: stageSummary,
            tone: .success,
            isLoading: false,
            progress: 1.0,
            startedAt: prev?.startedAt ?? now,
            endedAt: now,
            logs: logs,
            canCancel: false,
            canRetry: false,
            autoDismissAfter: autoDismissAfter
        )
        onChange?()
    }

    private func finishCapsuleError(
        kind: ActiveCapsuleKind,
        title: String,
        message: String,
        stageSummary: String,
        log: String,
        canRetry: Bool,
        autoDismissAfter: TimeInterval? = nil
    ) {
        let now = Date()
        let prev = statusCapsule
        var logs = prev?.logs ?? []
        logs.append(ArcaTaskLogEntry(timestamp: now, message: log))
        ArcaDiagnosticLogStore.shared.record(
            category: diagnosticCategory(for: kind),
            level: .error,
            message: "\(title) · \(log)"
        )
        activeCapsuleKind = kind
        statusCapsule = ArcaStatusCapsuleModel(
            id: UUID().uuidString,
            title: title,
            message: message,
            stageSummary: stageSummary,
            tone: .error,
            isLoading: false,
            progress: nil,
            startedAt: prev?.startedAt ?? now,
            endedAt: now,
            logs: logs,
            canCancel: false,
            canRetry: canRetry,
            autoDismissAfter: autoDismissAfter
        )
        onChange?()
    }

    // MARK: - P04 Auth API

    var authDetail: ArcaAuthDetailSnapshot {
        let verified: Bool
        if case .verifiedOnline = authState.appleAuth { verified = true } else { verified = false }
        let resolvedOrigin = anisetteRegistry.resolvedOrigin(savedSessionOrigin: authState.keychain.savedOrigin)
        let portalLabel: String = {
            if case .authRequired(let code) = authState.developerPortal {
                return L("Re-authorization required (%lld)", code)
            }
            if let err = lastResourceError, !err.isEmpty {
                return err
            }
            if let verifiedAt = lastPortalVerifiedAt {
                let time = DateFormatter.localizedString(from: verifiedAt, dateStyle: .none, timeStyle: .short)
                if let summary = lastPortalStatusSummary, !summary.isEmpty {
                    return "\(summary) · \(time)"
                }
                return L("Online · Verified at %@", time)
            }
            if case .readable = authState.developerPortal {
                return L("Online · Ready")
            }
            if authState.keychain.hasSavedSession, (!certificates.isEmpty || appIDQuota.used != nil) {
                let used = appIDQuota.used ?? 0
                return L("Cached · %lld App IDs, %lld certs", used, certificates.count)
            }
            return authState.keychain.hasSavedSession ? L("Not checked online yet") : L("Not Signed In")
        }()
        return ArcaAuthDetailSnapshot(
            defaultOrigin: resolvedOrigin,
            savedOrigin: authState.keychain.savedOrigin,
            hasSavedSession: authState.keychain.hasSavedSession,
            isVerifiedOnline: verified,
            isBusy: authBusy,
            isProbingAnisette: probingAnisette,
            awaitingTwoFactor: awaitingTwoFactor,
            currentStageText: currentAuthStageText,
            keychainLabel: authState.keychain.label,
            appleAuthLabel: authState.appleAuth.label,
            anisetteLabel: authState.anisette.label,
            developerPortalLabel: portalLabel,
            lastNote: lastAuthNote
        )
    }

    var manualAnisetteServerName: String? {
        guard anisetteRegistry.selectionMode == .manual else { return nil }
        let origin = anisetteRegistry.resolvedOrigin(savedSessionOrigin: authState.keychain.savedOrigin)
        return anisetteRegistry.displayName(forOrigin: origin)
    }

    var anisetteDirectory: ArcaAnisetteDirectorySnapshot {
        anisetteRegistry.snapshot(
            savedSessionOrigin: authState.keychain.savedOrigin,
            isProbingAll: probingDirectory
        )
    }

    func clearSuggestedFallbackServer() {
        suggestedFallbackServer = nil
    }

    func probeAnisetteDirectory(includeOthers: Bool, force: Bool) {
        guard !probingDirectory else { return }
        if !force && !anisetteRegistry.needsFreshProbe(ttl: 60) {
            return
        }
        var targets = ArcaAnisetteRegistry.builtInRecommended + anisetteRegistry.customServers
        if includeOthers {
            targets.append(contentsOf: ArcaAnisetteRegistry.builtInOthers)
        }
        guard !targets.isEmpty else { return }

        probingDirectory = true
        for server in targets {
            if force || anisetteRegistry.probeStates[server.origin] == nil {
                anisetteRegistry.setProbeState(.probing, for: server.origin)
            }
        }
        onChange?()

        let origins = targets.map(\.origin)
        DispatchQueue.global(qos: .userInitiated).async {
            let group = DispatchGroup()
            let limit = DispatchSemaphore(value: 4)
            for origin in origins {
                group.enter()
                DispatchQueue.global(qos: .userInitiated).async {
                    limit.wait()
                    defer {
                        limit.signal()
                        group.leave()
                    }
                    let rawPtr = origin.withCString { arca_probe_anisette($0) }
                    var parsedObj: Dict = [:]
                    if let rawPtr {
                        defer { arca_free(rawPtr) }
                        let data = Data(bytes: rawPtr, count: strlen(rawPtr))
                        parsedObj = (try? JSONSerialization.jsonObject(with: data) as? Dict) ?? [:]
                    }
                    let probe = AnisetteProbeResult.parse(origin: origin, json: parsedObj)
                    let state: ArcaAnisetteProbeState
                    if probe.reachable && probe.platformOk {
                        state = .online(latencyMs: max(1, probe.latencyMs), platformOk: true)
                    } else if probe.reachable {
                        state = .online(latencyMs: max(1, probe.latencyMs), platformOk: false)
                    } else {
                        state = .offline(reason: probe.error.isEmpty ? "离线" : probe.error)
                    }
                    DispatchQueue.main.async {
                        self.anisetteRegistry.setProbeState(state, for: origin)
                        self.onChange?()
                    }
                }
            }
            group.notify(queue: .main) {
                self.probingDirectory = false
                self.anisetteRegistry.markProbeBatchCompleted()
                self.onChange?()
            }
        }
    }

    func selectAnisetteAuto(clearingSessionIfNeeded: Bool) {
        if clearingSessionIfNeeded && authState.keychain.hasSavedSession {
            _ = signOut()
        } else if authState.keychain.hasSavedSession {
            arca_portal_invalidate()
        }
        anisetteRegistry.setAutoMode()
        suggestedFallbackServer = nil
        onChange?()
        probeAnisetteDirectory(includeOthers: false, force: false)
    }

    func selectAnisetteManual(origin: String, clearingSessionIfNeeded: Bool) {
        let norm = ArcaAnisetteRegistry.normalizeOrigin(origin) ?? origin
        if clearingSessionIfNeeded && authState.keychain.hasSavedSession && authState.keychain.savedOrigin != norm {
            _ = signOut()
        } else if authState.keychain.hasSavedSession && authState.keychain.savedOrigin != norm {
            arca_portal_invalidate()
        }
        anisetteRegistry.selectManual(origin: norm)
        suggestedFallbackServer = nil
        onChange?()
    }

    func addCustomAnisetteServer(
        name: String?,
        rawURL: String,
        selectImmediately: Bool,
        clearingSessionIfNeeded: Bool
    ) -> Result<ArcaAnisetteServer, Error> {
        let res = anisetteRegistry.addCustomServer(name: name, rawURL: rawURL)
        if case .success(let server) = res {
            if selectImmediately {
                selectAnisetteManual(origin: server.origin, clearingSessionIfNeeded: clearingSessionIfNeeded)
            }
            let origin = server.origin
            anisetteRegistry.setProbeState(.probing, for: origin)
            onChange?()
            DispatchQueue.global(qos: .userInitiated).async {
                let rawPtr = origin.withCString { arca_probe_anisette($0) }
                var parsedObj: Dict = [:]
                if let rawPtr {
                    defer { arca_free(rawPtr) }
                    let data = Data(bytes: rawPtr, count: strlen(rawPtr))
                    parsedObj = (try? JSONSerialization.jsonObject(with: data) as? Dict) ?? [:]
                }
                let probe = AnisetteProbeResult.parse(origin: origin, json: parsedObj)
                let state: ArcaAnisetteProbeState = (probe.reachable && probe.platformOk)
                    ? .online(latencyMs: max(1, probe.latencyMs), platformOk: true)
                    : (probe.reachable ? .online(latencyMs: max(1, probe.latencyMs), platformOk: false) : .offline(reason: probe.error))
                DispatchQueue.main.async {
                    self.anisetteRegistry.setProbeState(state, for: origin)
                    self.onChange?()
                }
            }
        }
        return res
    }

    func removeCustomAnisetteServer(origin: String) {
        anisetteRegistry.removeCustomServer(origin: origin)
        onChange?()
    }

    func checkOriginBindingConflict(for origin: String) -> Bool {
        let clean = origin.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let saved = try? ArcaCredentialStore.load(),
              let existing = saved["origin"] as? String,
              !existing.isEmpty else {
            return false
        }
        return existing != clean
    }

    func probeAnisette(origin: String) {
        guard !authBusy, !probingAnisette else { return }
        let clean = origin.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else {
            lastAuthNote = "请先填写 Mac V3 辅助服务 HTTPS 地址"
            onChange?()
            return
        }
        probingAnisette = true
        authState.anisette = .checking(origin: clean)
        lastAuthNote = "正在只读检测 Mac 辅助服务（不发送任何 Apple 凭据）…"
        beginCapsule(
            kind: .auth,
            title: "辅助服务检测",
            message: "正在检测辅助服务…",
            stageSummary: "只读检测",
            log: "请求 /v3/client_info：\(clean)",
            canCancel: false
        )

        DispatchQueue.global(qos: .userInitiated).async {
            let rawPtr = clean.withCString { arca_probe_anisette($0) }
            var parsedObj: Dict = [:]
            if let rawPtr {
                defer { arca_free(rawPtr) }
                let data = Data(bytes: rawPtr, count: strlen(rawPtr))
                parsedObj = (try? JSONSerialization.jsonObject(with: data) as? Dict) ?? [:]
            }
            let probe = AnisetteProbeResult.parse(origin: clean, json: parsedObj)
            DispatchQueue.main.async {
                self.probingAnisette = false
                self.authState.applyAnisetteProbe(probe)
                if probe.reachable && probe.platformOk {
                    self.lastAuthNote = "Mac 辅助服务可用（\(probe.latencyMs) ms，未触碰钥匙串或 Apple 账户）"
                    self.finishCapsuleSuccess(
                        title: "辅助服务可用",
                        message: "辅助服务正常",
                        stageSummary: "\(probe.latencyMs) ms",
                        log: "检测通过，延迟 \(probe.latencyMs) ms"
                    )
                } else {
                    self.lastAuthNote = "Mac 辅助服务异常（不影响已保存的本机会话，未自动切换服务器）"
                    self.finishCapsuleError(
                        kind: .auth,
                        title: "辅助服务异常",
                        message: "辅助服务不可用",
                        stageSummary: probe.substage,
                        log: self.authState.anisette.label,
                        canRetry: false,
                        autoDismissAfter: 3.5
                    )
                }
            }
        }
    }

    func signIn(origin: String, email: String, password: String) {
        guard !authBusy else { return }
        let cleanOrigin = ArcaAnisetteRegistry.normalizeOrigin(origin) ?? origin.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanEmail = email.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanOrigin.isEmpty, !cleanEmail.isEmpty, !password.isEmpty else {
            lastAuthNote = "请填写 Apple ID 和密码"
            onChange?()
            return
        }
        // Set up 1-click multi-node failover (in-memory only, wiped immediately on finish/cancel).
        // Fresh login starts with saved = nil so stale adi_pb never poisons a new login.
        pendingLogin = PendingLoginFailover(
            email: cleanEmail,
            password: password,
            triedOrigins: [cleanOrigin],
            maxAttempts: 5
        )
        executeAuth(origin: cleanOrigin, email: cleanEmail, password: password, saved: nil, restore: false, isFailoverRetry: false)
    }

    private func clearPendingLogin() {
        pendingLogin?.password = ""
        pendingLogin = nil
    }

    func syncAccountProfileSilently() {
        guard !isSyncingAccountProfile, !authBusy else { return }
        guard let saved = try? ArcaCredentialStore.load(),
              let origin = saved["origin"] as? String,
              let adsid = saved["adsid"] as? String,
              !origin.isEmpty, !adsid.isEmpty else {
            return
        }
        isSyncingAccountProfile = true
        let existingEmail = lastVerifiedEmail ?? account.email
        let portal = makeResilientPortal(saved: saved)
        DispatchQueue.global(qos: .utility).async {
            do {
                let teamsRes = try portal.call("teams", "", [:], false)
                let rawTeams = teamsRes["teams"] as? [Dict] ?? []
                guard let first = rawTeams.first,
                      let teamID = first["teamId"] as? String,
                      !teamID.isEmpty else {
                    DispatchQueue.main.async { self.isSyncingAccountProfile = false }
                    return
                }
                let teamName = (first["name"] as? String) ?? teamID
                let memberships = first["memberships"] as? [Dict] ?? []
                let mNames = memberships.compactMap { ($0["name"] as? String)?.lowercased() }
                let detectedTier: AccountTier
                if mNames.contains(where: { $0.contains("free") }) {
                    detectedTier = .freePersonal
                } else if mNames.contains(where: { $0.contains("developer program") || $0.contains("enterprise") }) {
                    detectedTier = .paidDeveloper
                } else {
                    detectedTier = .unknown
                }
                DispatchQueue.main.async {
                    self.isSyncingAccountProfile = false
                    self.lastVerifiedTeamName = teamName
                    self.lastVerifiedTeamID = teamID
                    self.lastVerifiedTier = detectedTier
                    Self.saveAccountProfile(
                        adsid: adsid,
                        teamName: teamName,
                        teamID: teamID,
                        email: existingEmail,
                        tier: detectedTier
                    )
                    self.account = AccountSnapshot(
                        isSignedIn: true,
                        displayName: teamName,
                        maskedIdentifier: Self.maskADSID(adsid),
                        teamName: teamName,
                        teamID: teamID,
                        email: existingEmail,
                        tier: detectedTier
                    )
                    self.onChange?()
                    if self.hasRPPairingRecord {
                        self.refreshInstalledApps(silent: true)
                    }
                }
            } catch {
                DispatchQueue.main.async {
                    self.isSyncingAccountProfile = false
                }
            }
        }
    }

    func runFullDiagnostics() {
        ArcaDiagnosticLogStore.shared.record(
            category: .system,
            level: .info,
            message: L("Started full service diagnostics")
        )
        if hasRPPairingRecord && !pairingBusy {
            verifyLoopbackConnection(host: hostIP, port: rpPort, forceD13: true, silentUnlessError: true)
        }
        if !probingAnisette {
            probeAnisette(origin: anisetteDirectory.activeOrigin)
        }
        if authState.keychain.hasSavedSession && !isRefreshingResources {
            refreshDeveloperResources(silent: true)
        }
    }

    func verifySavedSession() {
        guard !authBusy else { return }
        do {
            guard let saved = try ArcaCredentialStore.load(),
                  let origin = saved["origin"] as? String,
                  !origin.isEmpty else {
                lastAuthNote = "本机钥匙串无已保存会话，请先登录"
                onChange?()
                return
            }
            clearPendingLogin()
            executeAuth(origin: origin, email: "", password: "", saved: saved, restore: true, isFailoverRetry: false)
        } catch {
            lastAuthNote = "无法读取钥匙串，请在解锁后重试"
            onChange?()
        }
    }

    private func executeAuth(
        origin: String,
        email: String,
        password: String,
        saved: [String: Any]?,
        restore: Bool,
        isFailoverRetry: Bool
    ) {
        let payload: [String: Any] = [
            "origin": origin,
            "email": restore ? "" : email,
            "password": restore ? "" : password,
            "saved": saved as Any? ?? NSNull(),
            "restore": restore,
            "consent": true,
            "skip_checks": true,
        ]
        guard let input = try? JSONSerialization.data(withJSONObject: payload) else {
            clearPendingLogin()
            lastAuthNote = "登录参数构造失败"
            onChange?()
            return
        }

        arcaActiveAuthStore = self
        authBusy = true
        authStopping = false
        awaitingTwoFactor = false
        reachedTwoFactorInCurrentAuth = false
        let displayName = anisetteRegistry.displayName(forOrigin: origin)

        if isFailoverRetry, let pending = pendingLogin {
            let attempt = pending.triedOrigins.count
            currentAuthStageText = "自动切换 \(displayName) (\(attempt)/\(pending.maxAttempts))…"
            authState.appleAuth = .verifying(stage: currentAuthStageText ?? "")
            lastAuthNote = currentAuthStageText
            appendCapsuleProgress(
                message: "切换节点重试 (\(attempt)/\(pending.maxAttempts))…",
                stageSummary: displayName,
                log: "上一个节点不可用，已自动切换到 \(displayName)（\(origin)）继续登录"
            )
        } else {
            currentAuthStageText = restore ? "正在验证已保存会话…" : "正在连接 \(displayName) 登录…"
            authState.appleAuth = .verifying(stage: currentAuthStageText ?? "")
            lastAuthNote = currentAuthStageText
            beginCapsule(
                kind: .auth,
                title: restore ? "验证 Apple 会话" : "Apple 账户登录",
                message: restore ? "验证会话中…" : "登录中…",
                stageSummary: displayName,
                log: restore ? "使用已保存令牌向 Apple 发起会话验证" : "通过 \(displayName) 启动 SRP 认证（不向辅助服务发送密码）",
                canCancel: true
            )
        }

        DispatchQueue.global(qos: .userInitiated).async {
            let reply = arcaRunAuthFFI(input)
            DispatchQueue.main.async {
                self.finishAuth(reply, origin: origin, restored: restore)
            }
        }
    }

    func handleAuthProgress(_ stage: Int) {
        if authStopping {
            arca_cancel()
            return
        }
        guard authBusy, authStages.indices.contains(stage) else { return }
        let label = authStages[stage]
        currentAuthStageText = label
        authState.appleAuth = .verifying(stage: label)
        if stage == 3 || stage == 4 || stage == 7 {
            reachedTwoFactorInCurrentAuth = true
        }
        if stage == 3 || stage == 7 {
            awaitingTwoFactor = true
            twoFactorInfo = Self.readTwoFactorChallengeInfo()
            lastAuthNote = (stage == 7) ? "验证码未通过，请重新输入 6 位数字验证码" : "请在登录页输入 Apple 6 位双重认证验证码"
            appendCapsuleProgress(message: "等待双重验证码", stageSummary: label, log: label)
        } else {
            awaitingTwoFactor = false
            appendCapsuleProgress(message: label, stageSummary: "步骤 \(stage + 1)/\(authStages.count)", log: label)
        }
    }

    private static func readTwoFactorChallengeInfo() -> ArcaTwoFactorChallengeInfo? {
        guard let ptr = arca_auth_2fa_info() else { return nil }
        defer { arca_free(ptr) }
        let data = Data(bytes: ptr, count: strlen(ptr))
        guard let obj = (try? JSONSerialization.jsonObject(with: data)) as? Dict else { return nil }
        let isSMS = (obj["sms"] as? Bool) ?? false
        let selID = obj["selectedNumberId"] as? Int
        let rawNums = obj["numbers"] as? [Dict] ?? []
        let nums: [ArcaTwoFactorNumber] = rawNums.compactMap { row in
            guard let id = row["id"] as? Int, let masked = row["masked"] as? String else { return nil }
            let lastTwo = (row["lastTwo"] as? String) ?? ""
            return ArcaTwoFactorNumber(id: id, masked: masked, lastTwo: lastTwo)
        }
        return ArcaTwoFactorChallengeInfo(isSMS: isSMS, numbers: nums, selectedNumberID: selID)
    }

    func submitTwoFactorCode(_ code: String) -> Bool {
        let trimmed = code.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.withCString({ arca_auth_2fa_action($0) }) == 1 else {
            lastAuthNote = "请输入有效的 6 位数字验证码"
            onChange?()
            return false
        }
        awaitingTwoFactor = false
        lastAuthNote = "已提交验证码，等待 Apple 校验…"
        appendCapsuleProgress(message: "校验验证码…", stageSummary: "2FA 校验", log: "已提交 6 位双重认证验证码")
        return true
    }

    func sendTwoFactorSMS(numberID: Int) -> Bool {
        let cmd = "sms:\(numberID)"
        guard cmd.withCString({ arca_auth_2fa_action($0) }) == 1 else {
            return false
        }
        awaitingTwoFactor = false
        lastAuthNote = "正在发送短信验证码…"
        appendCapsuleProgress(message: "发送短信验证码…", stageSummary: "短信 2FA", log: "已请求 Apple 发送短信验证码")
        return true
    }

    func resendTwoFactorCode() -> Bool {
        guard "resend".withCString({ arca_auth_2fa_action($0) }) == 1 else {
            return false
        }
        awaitingTwoFactor = false
        lastAuthNote = "正在重新发送验证码…"
        appendCapsuleProgress(message: "重新发送验证码…", stageSummary: "2FA 重发", log: "已请求重新发送验证码")
        return true
    }

    func cancelAuth() {
        guard authBusy else { return }
        authStopping = true
        awaitingTwoFactor = false
        clearPendingLogin()
        arca_cancel()
        lastAuthNote = "正在取消认证…"
        appendCapsuleProgress(message: "正在取消…", stageSummary: "取消中", log: "用户取消认证操作")
    }

    func signOut() -> Result<Void, Error> {
        guard !authBusy else {
            return .failure(Issue("认证任务进行中，请先取消后再退出"))
        }
        do {
            try ArcaCredentialStore.remove()
            arca_portal_invalidate()
            Self.portalIDsCacheLock.lock()
            Self.cachedPortalAppIDs.removeAll()
            Self.portalIDsCacheLock.unlock()
            resourceCache.invalidate(vault: signingVault)
            Self.clearAccountProfile()
            ArcaManagedAppStore.clearCachedInstalledApps()
            ArcaManagedAppStore.clearCachedDevResources()
            authState.applySessionCleared()
            account = .signedOut
            appIDQuota = .unavailable
            certificates = []
            installedApps = []
            activeSlots = .unavailable
            lastVerifiedTeamName = nil
            lastVerifiedTeamID = nil
            lastVerifiedEmail = nil
            lastVerifiedTier = .unknown
            lastPortalVerifiedAt = nil
            lastPortalStatusSummary = nil
            lastResourceError = nil
            lastAuthNote = "本机钥匙串会话已清除（未撤销任何证书）"
            finishCapsuleSuccess(
                title: "已退出登录",
                message: "会话已清除",
                stageSummary: "本机清理",
                log: "已清除本机钥匙串会话（未撤销证书）"
            )
            return .success(())
        } catch {
            lastAuthNote = "钥匙串清除失败"
            onChange?()
            return .failure(error)
        }
    }

    private func attemptLoginAutoFailover(failedOrigin: String) -> Bool {
        guard var pending = pendingLogin,
              !reachedTwoFactorInCurrentAuth,
              pending.triedOrigins.count < pending.maxAttempts else {
            return false
        }
        anisetteRegistry.recordStageOneFailure(origin: failedOrigin)
        guard let next = anisetteRegistry.rankedFailoverCandidates(excluding: pending.triedOrigins).first else {
            return false
        }
        pending.triedOrigins.insert(next.origin)
        pendingLogin = pending
        executeAuth(
            origin: next.origin,
            email: pending.email,
            password: pending.password,
            saved: nil,
            restore: false,
            isFailoverRetry: true
        )
        return true
    }

    private func finishAuth(_ data: Data?, origin: String, restored: Bool) {
        let stopped = authStopping
        let reached2FA = reachedTwoFactorInCurrentAuth
        authStopping = false
        awaitingTwoFactor = false
        twoFactorInfo = nil

        if stopped {
            authBusy = false
            currentAuthStageText = nil
            clearPendingLogin()
            hydrateLocalSessionState()
            lastAuthNote = "已取消"
            finishCapsuleError(
                kind: .auth,
                title: "已取消",
                message: "已取消认证",
                stageSummary: "用户取消",
                log: "认证流程已取消，原记录未修改",
                canRetry: false,
                autoDismissAfter: 1.8
            )
            return
        }

        guard let data,
              let result = (try? JSONSerialization.jsonObject(with: data)) as? Dict else {
            if !restored && !reached2FA && attemptLoginAutoFailover(failedOrigin: origin) {
                return
            }
            authBusy = false
            currentAuthStageText = nil
            clearPendingLogin()
            lastAuthNote = "认证引擎未返回有效结果"
            finishCapsuleError(
                kind: .auth,
                title: "认证失败",
                message: "认证响应无效",
                stageSummary: "解析失败",
                log: "认证引擎未返回可解析数据",
                canRetry: restored,
                autoDismissAfter: 3.5
            )
            return
        }

        if result["cancelled"] != nil {
            authBusy = false
            currentAuthStageText = nil
            clearPendingLogin()
            hydrateLocalSessionState()
            lastAuthNote = "已取消"
            finishCapsuleError(
                kind: .auth,
                title: "已取消",
                message: "已取消认证",
                stageSummary: "用户取消",
                log: "认证引擎确认取消",
                canRetry: false,
                autoDismissAfter: 1.8
            )
            return
        }

        if result["timeout"] != nil {
            if !restored && !reached2FA && attemptLoginAutoFailover(failedOrigin: origin) {
                return
            }
            authBusy = false
            currentAuthStageText = nil
            clearPendingLogin()
            authState.applyAuthTimeout(origin: origin, restored: restored)
            lastAuthNote = "网络请求超时，请稍后重试（原会话未删除）"
            finishCapsuleError(
                kind: .auth,
                title: "请求超时",
                message: "认证请求超时",
                stageSummary: "超时",
                log: "认证过程超时，原钥匙串会话保持不变",
                canRetry: restored,
                autoDismissAfter: 3.5
            )
            return
        }

        let diag = AuthDiagnostic.parse(result["diag"] as? Dict)
        if let failedStage = result["failed"] as? Int, authStages.indices.contains(failedStage) {
            let code = result["code"] as? Int ?? 0
            let appleEc = diag?.appleEc
            let stageName = authStages[failedStage]
            let isIdentityRejected22410 = (code == -22410 || appleEc == -22410)
            let isExplicitCredentialOrAccountError: Bool = {
                if failedStage == 3 || failedStage == 4 || failedStage == 7 { return true }
                guard let ec = appleEc else { return false }
                // -22410 is virtual Mac identity rejection (node/header issue), NOT wrong password
                return ec != -22410 && ec != 0
            }()
            let isNodeOrIdentityFailure: Bool =
                !isExplicitCredentialOrAccountError && (
                    failedStage == 1
                    || isIdentityRejected22410
                    || code == 503
                    || diag?.appleHsc == 503
                    || diag?.httpCode == 503
                    || diag?.reason == "apple_transport"
                    || (failedStage == 2 && appleEc == nil)
                )

            if !restored && !reached2FA && isNodeOrIdentityFailure && attemptLoginAutoFailover(failedOrigin: origin) {
                return
            }

            let triedCount = pendingLogin?.triedOrigins.count ?? 1
            authBusy = false
            currentAuthStageText = nil
            clearPendingLogin()

            authState.applyAuthFailure(
                stageIndex: failedStage,
                stageName: stageName,
                code: code,
                restored: restored,
                origin: origin,
                diag: diag
            )
            if failedStage == 1 || isIdentityRejected22410 {
                anisetteRegistry.recordStageOneFailure(origin: origin)
            }

            if let ec = appleEc, ec == -20101 || ec == -22406 {
                lastAuthNote = "Apple ID 或密码不正确，请检查后重试"
            } else if let ec = appleEc, ec == -20209 {
                lastAuthNote = "该 Apple 账户已被锁定，请先前往苹果官网解锁"
            } else if let ec = appleEc, ec == 5405 || ec == -5405 {
                lastAuthNote = "该账户已达到 Apple 关联设备数量上限 (5405)"
            } else if restored && (code == 401 || code == -80046) {
                lastAuthNote = "Apple 会话令牌已过期，请退出后重新登录"
            } else if isNodeOrIdentityFailure && triedCount > 1 {
                lastAuthNote = "已自动尝试 \(triedCount) 个 Anisette 节点均未连通，请检查当前网络或代理后重试"
            } else if isIdentityRejected22410 {
                lastAuthNote = "Apple 拒绝了当前节点的虚拟 Mac 身份（-22410），请稍后重试"
            } else {
                lastAuthNote = authState.appleAuth.label
            }
            finishCapsuleError(
                kind: .auth,
                title: "认证未通过",
                message: isNodeOrIdentityFailure && triedCount > 1 ? "已试 \(triedCount) 个节点未连通" : (isIdentityRejected22410 ? "节点身份被拒 (-22410)" : stageName + "失败"),
                stageSummary: code == 0 ? stageName : "代码 \(code)",
                log: lastAuthNote ?? authState.appleAuth.label,
                canRetry: restored,
                autoDismissAfter: 4.0
            )
            return
        }

        let loginEmail = pendingLogin?.email ?? lastVerifiedEmail ?? account.email
        authBusy = false
        currentAuthStageText = nil
        clearPendingLogin()

        guard let saved = result["saved"] as? [String: Any],
              let teams = result["teams"] as? [[String: Any]],
              let checks = result["checks"] as? [Int] else {
            lastAuthNote = "未取得完整团队响应"
            finishCapsuleError(
                kind: .auth,
                title: "认证异常",
                message: "团队响应不完整",
                stageSummary: "响应缺失",
                log: "Apple 未返回完整的会话或团队字段",
                canRetry: false,
                autoDismissAfter: 3.5
            )
            return
        }

        var savedOK = false
        do {
            try ArcaCredentialStore.save(saved)
            savedOK = true
        } catch {
            savedOK = false
        }

        let firstTeam = teams.first
        let teamID = (firstTeam?["id"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? lastVerifiedTeamID
        let teamName = (firstTeam?["name"] as? String) ?? "个人团队"
        let rawType = (firstTeam?["type"] as? String ?? "").lowercased()
        let tier: AccountTier = rawType == "free" ? .freePersonal : (rawType == "paid" ? .paidDeveloper : .unknown)
        let teamSummary = teams.isEmpty
            ? "未返回可用团队"
            : teams.map {
                let tName = ($0["name"] as? String) ?? "未命名团队"
                let tKind = ["free": "免费", "paid": "付费"][$0["type"] as? String ?? ""] ?? "未知"
                return "\(tName) · \(tKind)"
            }.joined(separator: " / ")

        lastVerifiedTeamName = teamName
        lastVerifiedTeamID = teamID
        lastVerifiedEmail = loginEmail
        lastVerifiedTier = tier
        let adsid = saved["adsid"] as? String ?? ""
        Self.saveAccountProfile(adsid: adsid, teamName: teamName, teamID: teamID, email: loginEmail, tier: tier)
        account = AccountSnapshot(
            isSignedIn: true,
            displayName: teamName,
            maskedIdentifier: Self.maskADSID(adsid),
            teamName: teamName,
            teamID: teamID,
            email: loginEmail,
            tier: tier
        )

        authState.applyAuthSuccess(
            origin: origin,
            teamsSummary: teamSummary,
            checks: checks,
            diag: diag,
            savedToKeychain: savedOK
        )
        anisetteRegistry.recordLoginSuccess(origin: origin)
        suggestedFallbackServer = nil
        lastAuthNote = savedOK ? "认证通过并已保存到本机钥匙串" : "认证通过，但钥匙串保存失败"
        finishCapsuleSuccess(
            title: restored ? "会话已验证" : "登录成功",
            message: restored ? "会话验证通过" : "已登录 \(teamName)",
            stageSummary: teamName,
            log: "\(teamSummary)（节点：\(anisetteRegistry.displayName(forOrigin: origin))，\(savedOK ? "已写入钥匙串" : "钥匙串写入失败")）"
        )
        if hasRPPairingRecord {
            refreshInstalledApps(silent: true)
        }
        // Automatically fetch & cache App IDs + Certificates silently right after sign-in (matches SideStore)
        // without blocking login sheet dismissal (reuses the cached 25s Anisette + 10m Portal session).
        if !restored {
            refreshDeveloperResources(silent: true)
        }
    }

    // MARK: - D13 Pairing & Loopback Verification API

    var pairingDetail: ArcaPairingDetailSnapshot {
        ArcaPairingDetailSnapshot(
            recordSummary: pairingRecordSummary,
            hasRPPairingRecord: hasRPPairingRecord,
            hasAnyRecord: hasAnyPairingRecord,
            cachedUDIDMasked: cachedUDIDMasked,
            cachedUDIDSource: cachedUDIDSource,
            hostIP: hostIP,
            rpPort: rpPort,
            isBusy: pairingBusy,
            lastStatusText: lastPairingStatus
        )
    }

    func updatePairingEndpoint(host: String, port: String) {
        let trimmedHost = host.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedHost.isEmpty {
            hostIP = trimmedHost
            UserDefaults.standard.set(trimmedHost, forKey: Self.savedHostIPKey)
        }
        rpPort = port.trimmingCharacters(in: .whitespacesAndNewlines)
        onChange?()
    }

    func importPairingFile(url: URL, fromPicker: Bool) {
        guard !pairingBusy else { return }
        pairingBusy = true
        beginCapsule(
            kind: .pairing,
            title: "导入配对记录",
            message: "正在校验配对文件…",
            stageSummary: "结构校验",
            log: "检查配对文件格式与大小上限（128 KiB）",
            canCancel: false
        )

        let tempRoot = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
        DispatchQueue.global(qos: .userInitiated).async {
            let result: Result<String, Error> = Result {
                let removable = ImportFile.removable(url, picker: fromPicker, temporary: tempRoot)
                var accessed = false
                if !fromPicker {
                    accessed = url.startAccessingSecurityScopedResource()
                }
                defer {
                    if accessed { url.stopAccessingSecurityScopedResource() }
                    if removable {
                        _ = try? FileManager.default.removeItem(at: url)
                    }
                }
                if !fromPicker {
                    let values = try url.resourceValues(forKeys: [.isUbiquitousItemKey, .ubiquitousItemDownloadingStatusKey])
                    try ImportFile.checkCloud(
                        ubiquitous: values.isUbiquitousItem == true,
                        downloaded: values.ubiquitousItemDownloadingStatus == .current || values.ubiquitousItemDownloadingStatus == .downloaded
                    )
                }
                var coordError: NSError?
                var dataResult: Result<Data, Error>?
                NSFileCoordinator().coordinate(readingItemAt: url, options: .withoutChanges, error: &coordError) { target in
                    dataResult = Result { try ImportFile.readDocument(target) }
                }
                if let coordError {
                    throw ImportFailure.classify(coordError, fallback: .coordination)
                }
                guard let dataResult else { throw ImportFailure.coordination }
                let bytes = try dataResult.get()
                var steps: [String] = []
                try ImportFile.process(bytes, report: { steps.append($0) }, save: { try ArcaPairingVault.saveImported($0) })
                DeviceIdentityCache.invalidate(in: self.signingVault)
                return steps.last ?? "配对记录已保存并回读"
            }

            DispatchQueue.main.async {
                self.pairingBusy = false
                self.hydrateLocalPairingState()
                switch result {
                case .success(let summary):
                    self.lastPairingStatus = summary + "（已保存不代表已连接，将检测回环通道）"
                    self.finishCapsuleSuccess(
                        title: "配对记录已导入",
                        message: "配对文件已保存",
                        stageSummary: "已写入钥匙串",
                        log: summary
                    )
                    if self.hasRPPairingRecord {
                        self.verifyLoopbackConnection(host: self.hostIP, port: self.rpPort, forceD13: true)
                    }
                case .failure(let error):
                    let msg = ArcaEngineErrorFormatter.message(for: error)
                    self.lastPairingStatus = "导入失败：\(msg)"
                    self.finishCapsuleError(
                        kind: .pairing,
                        title: "配对导入失败",
                        message: "配对文件无效",
                        stageSummary: "导入失败",
                        log: msg,
                        canRetry: false,
                        autoDismissAfter: 4.0
                    )
                }
            }
        }
    }

    func runSelfPairing(host: String, port: String) {
        guard !pairingBusy else { return }
        updatePairingEndpoint(host: host, port: port)
        pairingBusy = true
        beginCapsule(
            kind: .pairing,
            title: "本机自配对（D13）",
            message: "发现回环端口…",
            stageSummary: "Bonjour 发现",
            log: "在回环接口搜索 _remotepairing._tcp 服务",
            canCancel: true
        )

        resolveEndpoint(host: hostIP, manualPort: rpPort) { [weak self] endpoint in
            guard let self else { return }
            guard let endpoint else {
                self.pairingBusy = false
                self.lastPairingStatus = "未发现可用的本机 RP 端口。请确认 Surge / LocalDevVPN 回环已开启，或手动填写高位端口。"
                self.finishCapsuleError(
                    kind: .pairing,
                    title: "自配对未完成",
                    message: "未发现回环端口",
                    stageSummary: "端口发现失败",
                    log: self.lastPairingStatus ?? "",
                    canRetry: false,
                    autoDismissAfter: nil
                )
                return
            }

            self.rpPort = String(endpoint.port)
            self.appendCapsuleProgress(
                message: "等待系统配对确认…",
                stageSummary: "\(endpoint.host):\(endpoint.port)",
                log: "已定位回环端点 \(endpoint.host):\(endpoint.port)，启动 D13 自配对"
            )

            let bridge = ArcaTrustedDeviceBridge(
                store: { bytes in ArcaPairingVault.addSelfPaired(bytes) },
                onStage: { [weak self] _, text in
                    self?.appendCapsuleProgress(message: text, stageSummary: "D13 握手", log: text)
                }
            )
            self.activeDeviceBridge = bridge

            DispatchQueue.global(qos: .userInitiated).async {
                let code = bridge.createSelfPairing(ip: endpoint.ip, port: endpoint.port)
                DispatchQueue.main.async {
                    self.activeDeviceBridge = nil
                    self.pairingBusy = false
                    if code == 0 {
                        DeviceIdentityCache.invalidate(in: self.signingVault)
                        self.hydrateLocalPairingState()
                        self.lastPairingStatus = "本机自配对记录已保存并回读，正在验证回环连接…"
                        self.finishCapsuleSuccess(
                            title: "本机自配对成功",
                            message: "配对记录已保存",
                            stageSummary: "已回读",
                            log: "新 RPPairing 记录已写入钥匙串并回读一致"
                        )
                        self.verifyLoopbackConnection(host: self.hostIP, port: self.rpPort, forceD13: true)
                    } else {
                        let msg = RPEndpoint.message(for: code, isPairing: true)
                        self.lastPairingStatus = "本机自配对失败（\(code)）：\(msg)"
                        self.finishCapsuleError(
                            kind: .pairing,
                            title: "本机自配对失败",
                            message: "自配对未通过",
                            stageSummary: "错误 \(code)",
                            log: msg,
                            canRetry: false,
                            autoDismissAfter: 4.5
                        )
                    }
                }
            }
        }
    }

    func verifyLoopbackConnection(host: String, port: String, forceD13: Bool) {
        verifyLoopbackConnection(host: host, port: port, forceD13: forceD13, silentUnlessError: false)
    }

    private func verifyLoopbackConnection(host: String, port: String, forceD13: Bool, silentUnlessError: Bool) {
        guard !pairingBusy else { return }
        updatePairingEndpoint(host: host, port: port)
        let loaded = ArcaPairingVault.loadRecord()
        guard let recordData = loaded.data else {
            hydrateLocalPairingState()
            lastPairingStatus = loaded.summary
            onChange?()
            return
        }

        pairingBusy = true
        if !silentUnlessError {
            beginCapsule(
                kind: .connectionCheck,
                title: "设备回环检测",
                message: "正在检测本机连接…",
                stageSummary: "发现端口",
                log: "检查回环通道与可信设备服务（D13）",
                canCancel: true
            )
        } else {
            onChange?()
        }

        let manual = !rpPort.isEmpty
        resolveEndpoint(host: hostIP, manualPort: rpPort) { [weak self] endpoint in
            guard let self else { return }
            guard let endpoint else {
                self.pairingBusy = false
                self.deviceState = .pairedNotConnected(deviceName: "本机 iPhone")
                self.lastPairingStatus = "未发现 _remotepairing._tcp 回环端口，请确认 LocalDevVPN / Surge 回环已开启。"
                self.finishCapsuleError(
                    kind: .connectionCheck,
                    title: "设备连接异常",
                    message: "设备未连接",
                    stageSummary: "未发现回环端口",
                    log: self.lastPairingStatus ?? "",
                    canRetry: true,
                    autoDismissAfter: nil
                )
                return
            }
            self.runUDIDVerification(
                recordData: recordData,
                endpoint: endpoint,
                manualPort: manual,
                retried: false,
                silentUnlessError: silentUnlessError
            )
        }
    }

    private func runUDIDVerification(
        recordData: Data,
        endpoint: RPEndpoint,
        manualPort: Bool,
        retried: Bool,
        silentUnlessError: Bool
    ) {
        if !silentUnlessError {
            appendCapsuleProgress(
                message: "连接本机回环…",
                stageSummary: "\(endpoint.host):\(endpoint.port)",
                log: "向 \(endpoint.host):\(endpoint.port) 发起 D13 握手与 UDID 校验"
            )
        }

        let bridge = ArcaTrustedDeviceBridge(onStage: { [weak self] step, text in
            guard !silentUnlessError else { return }
            self?.appendCapsuleProgress(
                message: step >= 8 ? "校验本机 UDID…" : "建立回环隧道…",
                stageSummary: "阶段 \(step)/10",
                log: text
            )
        })
        activeDeviceBridge = bridge

        DispatchQueue.global(qos: .userInitiated).async {
            let outcome = bridge.fetchUDID(record: recordData, ip: endpoint.ip, port: endpoint.port)
            DispatchQueue.main.async {
                self.activeDeviceBridge = nil
                if outcome.code == 0, let udid = outcome.udid {
                    self.pairingBusy = false
                    self.rpPort = String(endpoint.port)
                    Self.loopbackCacheLock.lock()
                    Self.cachedLoopbackPorts[self.hostIP] = (port: Int(endpoint.port), updatedAt: Date())
                    Self.loopbackCacheLock.unlock()
                    _ = try? DeviceIdentityCache.save(udid: udid, pairingRecord: recordData, in: self.signingVault)
                    let masked = ArcaUDIDMasker.mask(udid)
                    self.cachedUDIDMasked = masked
                    self.cachedUDIDSource = DeviceResolutionSource.trustedService.label
                    self.deviceState = .connected(
                        deviceName: "本机 iPhone",
                        transportNote: "回环 \(endpoint.host):\(endpoint.port) · UDID \(masked)"
                    )
                    self.lastPairingStatus = "可信设备服务已验证在线（\(endpoint.host):\(endpoint.port)，UDID \(masked)）"
                    if silentUnlessError {
                        ArcaDiagnosticLogStore.shared.record(
                            category: .device,
                            level: .success,
                            message: L("Loopback connected (%@:%lld)", endpoint.host, Int(endpoint.port))
                        )
                        if self.activeCapsuleKind == .connectionCheck && self.statusCapsule?.tone == .error {
                            self.statusCapsule = nil
                            self.activeCapsuleKind = .none
                        }
                        self.onChange?()
                    } else {
                        self.finishCapsuleSuccess(
                            title: "设备连接",
                            message: "本机已连接",
                            stageSummary: "D13 在线",
                            log: "回环 \(endpoint.host):\(endpoint.port) 验证通过，UDID \(masked)",
                            autoDismissAfter: 1.5
                        )
                    }
                    self.refreshInstalledApps(silent: true)
                    return
                }

                // Auto-retry Bonjour discovery once if port rotated
                if RPEndpoint.shouldRetryDiscovery(result: outcome.code, stage: outcome.stage, manualPort: manualPort, retried: retried) {
                    if !silentUnlessError {
                        self.appendCapsuleProgress(
                            message: "重新发现回环端口…",
                            stageSummary: "端口重试",
                            log: "原端口连接未通，自动重新发现 _remotepairing._tcp"
                        )
                    }
                    self.resolveEndpoint(host: self.hostIP, manualPort: "") { [weak self] fresh in
                        guard let self else { return }
                        if let fresh {
                            self.runUDIDVerification(
                                recordData: recordData,
                                endpoint: fresh,
                                manualPort: false,
                                retried: true,
                                silentUnlessError: silentUnlessError
                            )
                        } else {
                            self.completeConnectionFailure(code: outcome.code)
                        }
                    }
                    return
                }

                self.completeConnectionFailure(code: outcome.code)
            }
        }
    }

    private func completeConnectionFailure(code: Int32) {
        pairingBusy = false
        deviceState = .pairedNotConnected(deviceName: "本机 iPhone")
        let msg = RPEndpoint.message(for: code, isPairing: false)
        lastPairingStatus = "回环检测未通过（\(code)）：\(msg)"
        finishCapsuleError(
            kind: .connectionCheck,
            title: "设备连接异常",
            message: "设备未连接",
            stageSummary: "错误 \(code)",
            log: msg,
            canRetry: true,
            autoDismissAfter: nil
        )
    }

    func exportPairingRecordFile() -> Result<URL, Error> {
        let loaded = ArcaPairingVault.loadRecord()
        guard let bytes = loaded.data, !bytes.isEmpty else {
            return .failure(Issue("本机尚未保存可导出的 RPPairing 配对记录"))
        }
        let dir = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
            .appendingPathComponent("arca-pair-export-\(UUID().uuidString)", isDirectory: true)
        do {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let dest = dir.appendingPathComponent("Arca.plist")
            try bytes.write(to: dest, options: .atomic)
            return .success(dest)
        } catch {
            return .failure(Issue("配对文件导出失败"))
        }
    }

    func deletePairingRecord() {
        guard !pairingBusy else { return }
        _ = ArcaPairingVault.delete()
        DeviceIdentityCache.invalidate(in: signingVault)
        deviceState = .unpaired
        hydrateLocalPairingState()
        lastPairingStatus = "本机配对记录与缓存 UDID 已删除"
        finishCapsuleSuccess(
            title: "配对记录已删除",
            message: "已删除配对记录",
            stageSummary: "已清理",
            log: "已清除钥匙串中的本机配对记录与 UDID 缓存"
        )
    }

    private func resolveEndpoint(host: String, manualPort: String, completion: @escaping (RPEndpoint?) -> Void) {
        let trimmedPort = manualPort.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedPort.isEmpty {
            completion(RPEndpoint(host, trimmedPort))
            return
        }
        let discovery = ArcaLoopbackDiscovery()
        activeDiscovery = discovery
        discovery.find { [weak self] port in
            self?.activeDiscovery = nil
            guard let port else {
                completion(nil)
                return
            }
            completion(RPEndpoint(host, String(port)))
        }
    }

    // MARK: - P05 Read-Only Developer Portal Resources

    func refreshDeveloperResources() {
        refreshDeveloperResources(silent: false)
    }

    func refreshDeveloperResources(silent: Bool) {
        guard !isRefreshingResources else { return }
        guard let saved = try? ArcaCredentialStore.load() else {
            if !silent {
                lastResourceError = "尚未登录 Apple 账户，无法查询开发者资源"
                onChange?()
            }
            return
        }

        isRefreshingResources = true
        lastResourceError = nil
        if !silent && (activeCapsuleKind == .none || statusCapsule?.tone != .active) {
            beginCapsule(
                kind: .resourceRefresh,
                title: "刷新开发者资源",
                message: L("Checking App IDs and certificates…"),
                stageSummary: "只读查询",
                log: "向 Apple 开发者门户发起只读查询（不执行任何写入）",
                canCancel: true
            )
        }

        let vault = signingVault
        let cache = resourceCache
        let portal = makeResilientPortal(saved: saved)
        DispatchQueue.global(qos: .userInitiated).async {
            do {
                let teamsRes = try portal.call("teams", "", [:], false)
                guard let teams = teamsRes["teams"] as? [Dict], let first = teams.first,
                      let teamID = first["teamId"] as? String, !teamID.isEmpty else {
                    throw Issue("Apple 未返回可用的开发者团队")
                }
                let teamName = (first["name"] as? String) ?? teamID
                let detectedTier = TeamTier.detect(from: first)
                cache.saveTeam(
                    CachedTeamRecord(
                        accountFingerprint: portal.accountFingerprint,
                        teamID: teamID,
                        tier: detectedTier,
                        cachedAt: Date()
                    ),
                    vault: vault
                )

                let certsRes = try portal.call("certs", teamID, [:], false)
                let certDicts = certsRes["certificates"] as? [Dict] ?? []
                let localKey = try? vault.read(teamID + ".key")
                let parsedCerts: [CertificateSummary] = certDicts.map { row in
                    let name = (row["name"] as? String)
                        ?? (row["certificateType"] as? String)
                        ?? "Apple Development"
                    let expiry = row["expirationDate"] as? Date
                    let hasLocalKey: Bool
                    if let key = localKey, let certBytes = bytes(row["certContent"]) {
                        hasLocalKey = validLeaf(key, certBytes)
                    } else {
                        hasLocalKey = false
                    }
                    return CertificateSummary(name: name, expirationDate: expiry, hasLocalPrivateKey: hasLocalKey)
                }

                let idsRes = try portal.call("ids", teamID, [:], false)
                let idDicts = idsRes["appIds"] as? [Dict] ?? []
                let records: [AppIDRecord] = idDicts.compactMap { row in
                    guard let appIdId = row["appIdId"] as? String,
                          let identifier = row["identifier"] as? String else { return nil }
                    let name = (row["name"] as? String) ?? identifier
                    let expiry = row["expirationDate"] as? Date
                    return AppIDRecord(id: appIdId, name: name, identifier: identifier, expirationDate: expiry)
                }.sorted { ($0.expirationDate ?? .distantFuture) < ($1.expirationDate ?? .distantFuture) }

                let availableQty = idsRes["availableQuantity"] as? Int
                let limit: Int? = availableQty.map { records.count + $0 }
                let quota = AppIDQuotaSnapshot(used: records.count, limit: limit, records: records)
                let adsid = saved["adsid"] as? String ?? ""

                DispatchQueue.main.async {
                    self.isRefreshingResources = false
                    self.lastResourceError = nil
                    self.certificates = parsedCerts
                    self.appIDQuota = quota
                    ArcaManagedAppStore.saveCachedDevResources(
                        adsidHash: shortHash(adsid),
                        quota: quota,
                        certificates: parsedCerts
                    )
                    let resolvedEmail = self.lastVerifiedEmail ?? self.account.email
                    self.lastVerifiedTeamName = teamName
                    self.lastVerifiedTeamID = teamID
                    self.lastVerifiedTier = Self.mapTier(detectedTier)
                    Self.saveAccountProfile(
                        adsid: adsid,
                        teamName: teamName,
                        teamID: teamID,
                        email: resolvedEmail,
                        tier: Self.mapTier(detectedTier)
                    )
                    self.account = AccountSnapshot(
                        isSignedIn: true,
                        displayName: teamName,
                        maskedIdentifier: Self.maskADSID(adsid),
                        teamName: teamName,
                        teamID: teamID,
                        email: resolvedEmail,
                        tier: Self.mapTier(detectedTier)
                    )
                    let summaryText = L("Online · %lld App IDs, %lld certs", records.count, parsedCerts.count)
                    self.recordPortalVerified(summary: summaryText)
                    ArcaDiagnosticLogStore.shared.record(
                        category: .portal,
                        level: .success,
                        message: summaryText
                    )
                    if self.activeCapsuleKind == .resourceRefresh {
                        self.finishCapsuleSuccess(
                            title: "开发者资源已同步",
                            message: "资源已更新",
                            stageSummary: L("App IDs %lld · Certificates %lld", records.count, parsedCerts.count),
                            log: L("Synced %lld App IDs and %lld certificates without making changes.", records.count, parsedCerts.count)
                        )
                    } else {
                        self.onChange?()
                    }
                }
            } catch {
                let msg = ArcaEngineErrorFormatter.message(for: error)
                DispatchQueue.main.async {
                    self.isRefreshingResources = false
                    self.lastResourceError = msg
                    ArcaDiagnosticLogStore.shared.record(
                        category: .portal,
                        level: .error,
                        message: msg
                    )
                    if let portalErr = error as? PortalError, portalErr.isAuthExpired {
                        self.authState.developerPortal = .authRequired(code: portalErr.code)
                    }
                    if self.activeCapsuleKind == .resourceRefresh {
                        self.finishCapsuleError(
                            kind: .resourceRefresh,
                            title: "资源刷新失败",
                            message: "无法获取资源",
                            stageSummary: "只读失败",
                            log: msg,
                            canRetry: true,
                            autoDismissAfter: 4.0
                        )
                    } else {
                        self.onChange?()
                    }
                }
            }
        }
    }

    // MARK: - P05 Local IPA Signing & Verified Export

    func prepareSigningSession(
        ipaURL: URL,
        fromPicker: Bool,
        allowDegradations: Bool,
        forceOnline: Bool,
        completion: @escaping (Result<ArcaSigningPlanViewModel, Error>) -> Void
    ) {
        guard !signingBusy else {
            completion(.failure(Issue("已有签名任务正在进行，请稍候。")))
            return
        }
        guard let saved = try? ArcaCredentialStore.load() else {
            completion(.failure(Issue("尚未登录 Apple 账户。请先前往「设置 → Apple 账户」完成登录。")))
            return
        }

        cleanupActiveSigningSession()
        signingBusy = true

        beginCapsule(
            kind: .signing,
            title: "IPA 签名预检",
            message: "正在解包并分析 IPA…",
            stageSummary: "步骤 1/3 · 解包",
            log: "安全复制并单次解包 \(ipaURL.lastPathComponent)（纯只读，不写入账户）",
            progress: 0.2,
            canCancel: true
        )

        let tempRoot = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
        let workDir = tempRoot.appendingPathComponent("arca-sign-\(UUID().uuidString.prefix(8))", isDirectory: true)
        let vault = signingVault
        let cache = resourceCache
        let guardLock = submissionGuard
        let host = hostIP
        let port = rpPort
        let portal = makeResilientPortal(saved: saved)

        DispatchQueue.global(qos: .userInitiated).async {
            do {
                try FileManager.default.createDirectory(at: workDir, withIntermediateDirectories: true)
                let originalIPA = workDir.appendingPathComponent("original.ipa")
                var accessed = false
                if !fromPicker {
                    accessed = ipaURL.startAccessingSecurityScopedResource()
                }
                defer {
                    if accessed { ipaURL.stopAccessingSecurityScopedResource() }
                }
                try IPAImportPolicy.copyIntoWorkspace(ipaURL, to: originalIPA, fromPicker: fromPicker, temporary: tempRoot)

                let defaultCustomization = ArcaSigningCustomization()
                let preResult = try ArcaIPAPreprocessor.process(
                    originalIPA: originalIPA,
                    workDir: workDir,
                    options: defaultCustomization
                )
                let pkg = try Package(input: preResult.ipaURL, work: workDir)
                let iconPath = ArcaAppIconExtractor.extractIconPath(
                    from: pkg.app,
                    info: pkg.parts[0].info,
                    outputDir: workDir
                )

                DispatchQueue.main.async {
                    let preSuffix = preResult.summaryNotes.isEmpty ? "" : " · " + preResult.summaryNotes.joined(separator: "、")
                    self.appendCapsuleProgress(
                        message: "确认本机 UDID…",
                        stageSummary: "步骤 2/3 · 设备",
                        log: "解包完成（\(pkg.unpackMs) ms），识别主应用 \(pkg.displayName) 与 \(pkg.allExtensions.count) 个扩展\(preSuffix)",
                        progress: 0.5
                    )
                }

                let resolvedDevice = try self.resolveDeviceSynchronously(host: host, port: port, forceD13: false)

                DispatchQueue.main.async {
                    self.appendCapsuleProgress(
                        message: "只读预检开发者资源…",
                        stageSummary: "步骤 3/3 · 预检",
                        log: "已确定本机 UDID（\(ArcaUDIDMasker.mask(resolvedDevice.udid))），执行只读资源与权限预检",
                        progress: 0.78
                    )
                }

                let tPre = Date()
                let upstream = AppleAccountProvider(
                    api: portal,
                    vault: vault,
                    accountFingerprint: portal.accountFingerprint,
                    cache: cache,
                    guardLock: guardLock,
                    forceOnlineRefresh: forceOnline
                )
                let provider = CachedMaterialProvider(upstream: upstream)
                let plan = try provider.preparePlan(
                    package: pkg,
                    device: resolvedDevice,
                    allowDegradations: allowDegradations
                )
                let preflightMs = Int(Date().timeIntervalSince(tPre) * 1000)
                let vm = Self.makePlanViewModel(
                    plan: plan,
                    package: pkg,
                    iconPath: iconPath,
                    customization: defaultCustomization,
                    preprocessNotes: preResult.summaryNotes
                )

                DispatchQueue.main.async {
                    self.signingBusy = false
                    self.activeWorkDir = workDir
                    self.activeOriginalIPAURL = originalIPA
                    self.activePreparedIPAURL = preResult.ipaURL
                    self.activeCustomization = defaultCustomization
                    self.activePreprocessNotes = preResult.summaryNotes
                    self.activePackage = pkg
                    self.activeIconPath = iconPath
                    self.activeResolvedDevice = resolvedDevice
                    self.activePortal = portal
                    self.activeProvider = provider
                    self.activeSigningPlan = plan
                    self.activePreflightMs = preflightMs
                    self.finishCapsuleSuccess(
                        title: "预检就绪",
                        message: "签名计划已生成",
                        stageSummary: "只读完成 · \(preflightMs) ms",
                        log: "预检完成（未写入账户），请在界面核对影响并确认签名",
                        autoDismissAfter: 1.8
                    )
                    completion(.success(vm))
                }
            } catch {
                try? FileManager.default.removeItem(at: workDir)
                let msg = ArcaEngineErrorFormatter.message(for: error)
                DispatchQueue.main.async {
                    self.signingBusy = false
                    self.finishCapsuleError(
                        kind: .signing,
                        title: "签名预检失败",
                        message: "预检未通过",
                        stageSummary: "未写入账户",
                        log: msg,
                        canRetry: false,
                        autoDismissAfter: 4.0
                    )
                    completion(.failure(error))
                }
            }
        }
    }

    func rebuildSigningPlan(
        excludedExtensionFolders: Set<String>,
        allowDegradations: Bool,
        forceOnline: Bool,
        completion: @escaping (Result<ArcaSigningPlanViewModel, Error>) -> Void
    ) {
        guard !signingBusy else {
            completion(.failure(Issue("签名任务进行中，请稍候。")))
            return
        }
        guard let pkg = activePackage,
              let resolvedDevice = activeResolvedDevice,
              let portal = activePortal else {
            completion(.failure(Issue("当前没有活动的解包会话，请重新导入 IPA。")))
            return
        }

        signingBusy = true
        let vault = signingVault
        let cache = resourceCache
        let guardLock = submissionGuard
        let iconPath = activeIconPath
        let customization = activeCustomization
        let preprocessNotes = activePreprocessNotes

        DispatchQueue.global(qos: .userInitiated).async {
            do {
                pkg.setExcludedExtensions(excludedExtensionFolders)
                let tPre = Date()
                let upstream = AppleAccountProvider(
                    api: portal,
                    vault: vault,
                    accountFingerprint: portal.accountFingerprint,
                    cache: cache,
                    guardLock: guardLock,
                    forceOnlineRefresh: forceOnline
                )
                let provider = CachedMaterialProvider(upstream: upstream)
                let plan = try provider.preparePlan(
                    package: pkg,
                    device: resolvedDevice,
                    allowDegradations: allowDegradations
                )
                let preflightMs = Int(Date().timeIntervalSince(tPre) * 1000)
                let vm = Self.makePlanViewModel(
                    plan: plan,
                    package: pkg,
                    iconPath: iconPath,
                    customization: customization,
                    preprocessNotes: preprocessNotes
                )
                DispatchQueue.main.async {
                    self.signingBusy = false
                    self.activeProvider = provider
                    self.activeSigningPlan = plan
                    self.activePreflightMs = preflightMs
                    completion(.success(vm))
                }
            } catch {
                DispatchQueue.main.async {
                    self.signingBusy = false
                    completion(.failure(error))
                }
            }
        }
    }

    func applySigningCustomization(
        _ customization: ArcaSigningCustomization,
        excludedExtensionFolders: Set<String>,
        allowDegradations: Bool,
        forceOnline: Bool,
        completion: @escaping (Result<ArcaSigningPlanViewModel, Error>) -> Void
    ) {
        guard !signingBusy else {
            completion(.failure(Issue("签名任务进行中，请稍候。")))
            return
        }
        guard let workDir = activeWorkDir,
              let originalIPA = activeOriginalIPAURL,
              let resolvedDevice = activeResolvedDevice,
              let portal = activePortal else {
            completion(.failure(Issue("当前没有活动的解包会话，请重新导入 IPA。")))
            return
        }

        signingBusy = true
        let vault = signingVault
        let cache = resourceCache
        let guardLock = submissionGuard
        let previousPrepared = activePreparedIPAURL

        DispatchQueue.global(qos: .userInitiated).async {
            do {
                let preResult = try ArcaIPAPreprocessor.process(
                    originalIPA: originalIPA,
                    workDir: workDir,
                    options: customization
                )
                let unpackDir = workDir.appendingPathComponent("pkg-\(UUID().uuidString.prefix(8))", isDirectory: true)
                try FileManager.default.createDirectory(at: unpackDir, withIntermediateDirectories: true)
                let pkg = try Package(input: preResult.ipaURL, work: unpackDir)
                pkg.setExcludedExtensions(excludedExtensionFolders)
                let iconPath = ArcaAppIconExtractor.extractIconPath(
                    from: pkg.app,
                    info: pkg.parts[0].info,
                    outputDir: unpackDir
                )

                let tPre = Date()
                let upstream = AppleAccountProvider(
                    api: portal,
                    vault: vault,
                    accountFingerprint: portal.accountFingerprint,
                    cache: cache,
                    guardLock: guardLock,
                    forceOnlineRefresh: forceOnline
                )
                let provider = CachedMaterialProvider(upstream: upstream)
                let plan = try provider.preparePlan(
                    package: pkg,
                    device: resolvedDevice,
                    allowDegradations: allowDegradations
                )
                let preflightMs = Int(Date().timeIntervalSince(tPre) * 1000)
                let vm = Self.makePlanViewModel(
                    plan: plan,
                    package: pkg,
                    iconPath: iconPath,
                    customization: customization,
                    preprocessNotes: preResult.summaryNotes
                )

                if let previousPrepared,
                   previousPrepared != originalIPA,
                   previousPrepared != preResult.ipaURL {
                    try? FileManager.default.removeItem(at: previousPrepared)
                }

                DispatchQueue.main.async {
                    self.signingBusy = false
                    self.activePreparedIPAURL = preResult.ipaURL
                    self.activeCustomization = customization
                    self.activePreprocessNotes = preResult.summaryNotes
                    self.activePackage = pkg
                    self.activeIconPath = iconPath
                    self.activeProvider = provider
                    self.activeSigningPlan = plan
                    self.activePreflightMs = preflightMs
                    completion(.success(vm))
                }
            } catch {
                DispatchQueue.main.async {
                    self.signingBusy = false
                    completion(.failure(error))
                }
            }
        }
    }

    func executeSigningPlan(
        planID: UUID,
        allowDegradations: Bool,
        completion: @escaping (Result<ArcaSignedResultViewModel, Error>) -> Void
    ) {
        guard !signingBusy else {
            completion(.failure(Issue("签名任务正在执行中，请勿重复提交。")))
            return
        }
        guard let pkg = activePackage,
              let plan = activeSigningPlan,
              plan.id == planID,
              let provider = activeProvider,
              let portal = activePortal else {
            completion(.failure(Issue("签名计划已失效或已变更，请重新预检。")))
            return
        }
        guard plan.allowDegradations == allowDegradations else {
            completion(.failure(Issue("权限降级选项已变更，请先刷新签名计划后再确认。")))
            return
        }

        signingBusy = true
        let startMetrics = portal.metrics
        let preflightMs = activePreflightMs

        beginCapsule(
            kind: .signing,
            title: "本地 IPA 签名",
            message: "获取签名材料…",
            stageSummary: "步骤 1/2 · 准备材料",
            log: "用户已确认签名计划（\(plan.appDisplayName)），开始准备证书与描述文件",
            progress: 0.35,
            canCancel: true
        )

        DispatchQueue.global(qos: .userInitiated).async {
            do {
                let materials = try provider.fulfill(plan: plan)
                DispatchQueue.main.async {
                    self.appendCapsuleProgress(
                        message: "本地签名与页哈希校验…",
                        stageSummary: "步骤 2/2 · zsign",
                        log: materials.usedCache
                            ? "命中本机签名材料缓存，执行 zsign 与零拷贝代码页完整性验证"
                            : "已获取签名材料与描述文件，执行 zsign 与零拷贝代码页完整性验证",
                        progress: 0.72
                    )
                }

                let endMetrics = portal.metrics
                var runMetrics = SigningRunMetrics()
                runMetrics.preflightMs = preflightMs
                runMetrics.portalDelta = PortalMetrics(
                    anisetteCalls: max(0, endMetrics.anisetteCalls - startMetrics.anisetteCalls),
                    anisetteCacheHits: max(0, endMetrics.anisetteCacheHits - startMetrics.anisetteCacheHits),
                    appleCalls: max(0, endMetrics.appleCalls - startMetrics.appleCalls)
                )

                let bundle = try pkg.sign(
                    plan: plan,
                    materials: materials,
                    baseMetrics: runMetrics
                )

                let resultVM = ArcaSignedResultViewModel(
                    planID: bundle.planID,
                    appDisplayName: plan.appDisplayName,
                    mappedRootBundleID: bundle.mappedRootBundleID,
                    teamID: bundle.teamID,
                    verifiedMachOCount: bundle.integrity.verifiedMachOCount,
                    verifiedComponentCount: bundle.integrity.verifiedComponentCount,
                    unpackMs: bundle.metrics.unpackMs,
                    preflightMs: bundle.metrics.preflightMs,
                    signMs: bundle.metrics.signMs,
                    verifyMs: bundle.metrics.verifyMs,
                    anisetteCalls: bundle.metrics.portalDelta.anisetteCalls,
                    appleCalls: bundle.metrics.portalDelta.appleCalls,
                    usedCachedMaterials: bundle.metrics.usedCachedMaterials,
                    earliestExpiry: bundle.profileEarliestExpiry,
                    exportedIPAURL: bundle.exportedIPAURL
                )

                DispatchQueue.main.async {
                    self.signingBusy = false
                    self.activeSignedBundle = bundle
                    self.finishCapsuleSuccess(
                        title: "签名完成并已验证",
                        message: "签名验证通过",
                        stageSummary: "\(bundle.integrity.verifiedMachOCount) 个二进制已校验",
                        log: "zsign \(bundle.metrics.signMs) ms · 校验 \(bundle.metrics.verifyMs) ms · 可直接导出已签名 IPA",
                        autoDismissAfter: 2.2
                    )
                    // Refresh read-only portal view after a write so Settings reflects real counts
                    if !materials.usedCache {
                        self.refreshDeveloperResources()
                    }
                    completion(.success(resultVM))
                }
            } catch {
                let msg = ArcaEngineErrorFormatter.message(for: error)
                DispatchQueue.main.async {
                    self.signingBusy = false
                    self.finishCapsuleError(
                        kind: .signing,
                        title: "签名未完成",
                        message: "签名失败",
                        stageSummary: "已中止",
                        log: msg,
                        canRetry: false,
                        autoDismissAfter: 5.0
                    )
                    completion(.failure(error))
                }
            }
        }
    }

    func exportSignedIPA(planID: UUID, completion: @escaping (Result<URL, Error>) -> Void) {
        guard let bundle = activeSignedBundle, bundle.planID == planID else {
            completion(.failure(Issue("未找到已验证的签名产物，请重新执行签名。")))
            return
        }
        beginCapsule(
            kind: .signing,
            title: "封装已签名 IPA",
            message: "流式打包与校验…",
            stageSummary: "p5_pack_verified",
            log: "执行流式 ZIP 封装与 SHA-256 / CRC 校验",
            progress: 0.6,
            canCancel: false
        )

        DispatchQueue.global(qos: .userInitiated).async {
            do {
                let url = try bundle.exportIPA(compressionLevel: 1)
                DispatchQueue.main.async {
                    self.finishCapsuleSuccess(
                        title: "IPA 已就绪",
                        message: "已封装并校验",
                        stageSummary: "可导出",
                        log: "已通过流式校验，弹出系统导出面板",
                        autoDismissAfter: 1.8
                    )
                    completion(.success(url))
                }
            } catch {
                let msg = ArcaEngineErrorFormatter.message(for: error)
                DispatchQueue.main.async {
                    self.finishCapsuleError(
                        kind: .signing,
                        title: "导出封装失败",
                        message: "打包失败",
                        stageSummary: "校验失败",
                        log: msg,
                        canRetry: false,
                        autoDismissAfter: 4.0
                    )
                    completion(.failure(error))
                }
            }
        }
    }

    func cancelActiveSigning() {
        Portal.cancelActive()
    }

    func cleanupActiveSigningSession() {
        if let bundle = activeSignedBundle {
            bundle.cleanup()
        } else if let dir = activeWorkDir {
            try? FileManager.default.removeItem(at: dir)
        }
        activeSignedBundle = nil
        activePackage = nil
        activeWorkDir = nil
        activeOriginalIPAURL = nil
        activePreparedIPAURL = nil
        activeCustomization = ArcaSigningCustomization()
        activePreprocessNotes = []
        activeIconPath = nil
        activeResolvedDevice = nil
        activeSigningPlan = nil
        activeProvider = nil
        activePortal = nil
    }

    // MARK: - Synchronous Device Identity Resolution (Off-Main Queue)

    private nonisolated func resolveDeviceSynchronously(host: String, port: String, forceD13: Bool) throws -> ResolvedDevice {
        let hostProfile = ArcaHostProfileInspector.inspectHostProfile()
        let loaded = ArcaPairingVault.loadRecord()
        let vault = ArcaSigningVault()

        if !forceD13,
           let cached = DeviceIdentityCache.loadValid(pairingRecord: loaded.data, hostProfile: hostProfile, from: vault) {
            return ResolvedDevice(udid: cached.udid, source: .cachedTrustedService)
        }

        guard let recordData = loaded.data else {
            return try DeviceIdentityResolver.resolve(trusted: .noPairingRecord, hostProfile: hostProfile)
        }

        let endpoint: RPEndpoint?
        let trimmedPort = port.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedPort.isEmpty {
            endpoint = RPEndpoint(host, trimmedPort)
        } else {
            let sem = DispatchSemaphore(value: 0)
            var discoveredPort: Int?
            DispatchQueue.main.async {
                let disc = ArcaLoopbackDiscovery()
                disc.find(timeout: 4.0) { p in
                    discoveredPort = p
                    sem.signal()
                }
            }
            _ = sem.wait(timeout: .now() + 5.0)
            endpoint = discoveredPort.flatMap { RPEndpoint(host, String($0)) }
        }

        guard let endpoint else {
            return try DeviceIdentityResolver.resolve(
                trusted: .unavailable("未发现本机 _remotepairing._tcp 回环端口"),
                hostProfile: hostProfile
            )
        }

        let bridge = ArcaTrustedDeviceBridge(onStage: { _, _ in })
        let outcome = bridge.fetchUDID(record: recordData, ip: endpoint.ip, port: endpoint.port)
        if outcome.code == 0, let udid = outcome.udid {
            _ = try? DeviceIdentityCache.save(udid: udid, pairingRecord: recordData, in: vault)
            return try DeviceIdentityResolver.resolve(trusted: .resolved(udid), hostProfile: hostProfile)
        }
        return try DeviceIdentityResolver.resolve(
            trusted: .unavailable(RPEndpoint.message(for: outcome.code, isPairing: false)),
            hostProfile: hostProfile
        )
    }

    // MARK: - View Model Mapping Helpers

    private nonisolated static func makePlanViewModel(
        plan: SigningPlan,
        package: Package,
        iconPath: String?,
        customization: ArcaSigningCustomization = ArcaSigningCustomization(),
        preprocessNotes: [String] = []
    ) -> ArcaSigningPlanViewModel {
        let info = package.parts[0].info
        let shortVer = info["CFBundleShortVersionString"] as? String
        let buildVer = info["CFBundleVersion"] as? String
        let versionText: String? = {
            if let s = shortVer, let b = buildVer, !s.isEmpty, !b.isEmpty, s != b { return "\(s) (\(b))" }
            return shortVer ?? buildVer
        }()

        let excludedNames = Set(plan.removedExtensions.map { $0.folderName })
        let extItems: [ArcaSigningExtensionItem] = package.allExtensions.map { ext in
            ArcaSigningExtensionItem(
                folderName: ext.folderName,
                bundleID: ext.bundleID,
                displayName: ext.displayName,
                typeLabel: ext.typeLabel,
                impactSummary: ext.impactSummary,
                isCoreLikely: ext.isCoreLikely,
                isExcluded: excludedNames.contains(ext.folderName)
            )
        }

        let findingItems: [ArcaSigningEntitlementFindingItem] = plan.entitlementReport.findings.compactMap { f in
            switch f.disposition {
            case .preserved, .rewritten:
                return nil
            case .strippedSafeMetadata:
                return ArcaSigningEntitlementFindingItem(
                    componentName: f.componentName,
                    key: f.key,
                    dispositionLabel: "自动清理",
                    reason: f.reason,
                    isBlocker: false,
                    requiresDegradationConsent: false
                )
            case .provisionedViaPortal:
                return ArcaSigningEntitlementFindingItem(
                    componentName: f.componentName,
                    key: f.key,
                    dispositionLabel: "门户配置",
                    reason: f.reason,
                    isBlocker: false,
                    requiresDegradationConsent: false
                )
            case .degradedWithConsent:
                return ArcaSigningEntitlementFindingItem(
                    componentName: f.componentName,
                    key: f.key,
                    dispositionLabel: "需确认降级",
                    reason: f.reason,
                    isBlocker: false,
                    requiresDegradationConsent: true
                )
            case .blocked:
                return ArcaSigningEntitlementFindingItem(
                    componentName: f.componentName,
                    key: f.key,
                    dispositionLabel: "安全拦截",
                    reason: f.reason,
                    isBlocker: true,
                    requiresDegradationConsent: false
                )
            }
        }

        let profileFetchCount = max(0, plan.plans.count - plan.cachedProfiles.count)
        let certSummary = plan.identity == nil
            ? "已有 \(plan.certCount) 张，本次需新签发 1 张（绝不撤销已有证书）"
            : "复用本机私钥匹配的开发证书（不新签发、不撤销）"
        let groupsSummary: String? = plan.entitlementReport.appGroupMappings.isEmpty
            ? nil
            : "共 \(plan.entitlementReport.appGroupMappings.count) 组（新建 \(plan.missingGroupCount)，复用 \(plan.entitlementReport.appGroupMappings.count - plan.missingGroupCount)）"
        let profilesSummary = "复用 \(plan.cachedProfiles.count) 份，需申请 \(profileFetchCount) 份"

        var writes: [String] = []
        if plan.needsDevice {
            writes.append("在开发者团队中注册本机 UDID（\(ArcaUDIDMasker.mask(plan.device))）")
        }
        if plan.identity == nil {
            writes.append("新申请 1 张开发证书（不撤销任何已有证书）")
        }
        if plan.missingAppIDCount > 0 {
            writes.append(L("Register %lld new App IDs", plan.missingAppIDCount))
        }
        if plan.missingGroupCount > 0 {
            writes.append("创建 \(plan.missingGroupCount) 个 App Group")
        }
        if profileFetchCount > 0 {
            writes.append("获取或更新 \(profileFetchCount) 份描述文件")
        }

        return ArcaSigningPlanViewModel(
            planID: plan.id,
            appDisplayName: plan.appDisplayName,
            originalRootBundleID: plan.rootBundleID,
            mappedRootBundleID: plan.plans.first?.mapped ?? plan.rootBundleID,
            appVersion: versionText,
            appIconPath: iconPath,
            ipaSHA256Prefix: String(plan.ipaSHA256.prefix(12)),
            teamID: plan.team,
            teamTierLabel: plan.teamTier.label,
            deviceSummary: "\(ArcaUDIDMasker.mask(plan.device)) · \(plan.deviceSource.label)",
            needsDeviceRegistration: plan.needsDevice,
            registeredDeviceSummary: plan.registeredDeviceSummary,
            certificateSummary: certSummary,
            needsNewCertificate: plan.identity == nil,
            quotaSummary: plan.quotaState.summary.replacingOccurrences(of: "App ID", with: L("App ID")),
            quotaBlocksRegistration: plan.quotaState.blocksRegistration,
            earliestAppIDExpiry: plan.earliestExpiry,
            appGroupsSummary: groupsSummary,
            profilesSummary: profilesSummary,
            usedCachedMaterials: plan.providerKind == .cachedMaterial,
            extensions: extItems,
            findings: findingItems,
            hasBlockers: plan.entitlementReport.hasBlockers,
            requiresDegradationConsent: plan.entitlementReport.requiresDegradationConsent,
            allowDegradations: plan.allowDegradations,
            canProceed: plan.canProceed,
            willPerformAccountWrites: !writes.isEmpty,
            writeImpactBullets: writes,
            fullSummary: plan.summary,
            customization: customization,
            preprocessNotes: preprocessNotes
        )
    }

    private nonisolated static func mapTier(_ tier: TeamTier?) -> AccountTier {
        switch tier {
        case .free: return .freePersonal
        case .paid: return .paidDeveloper
        case .unknown, .none: return .unknown
        }
    }

    private nonisolated static func maskADSID(_ raw: String) -> String? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count >= 6 else { return nil }
        return "ID \(trimmed.prefix(4))••••\(trimmed.suffix(3))"
    }

    // MARK: - P06 Direct Installation, Real Installed Apps & Uninstall

    func hasArchivedIPA(forBundleID bundleID: String) -> Bool {
        ArcaManagedAppStore.hasArchive(forBundleID: bundleID)
    }

    func refreshInstalledApps(silent: Bool) {
        guard !isListingInstalledApps else { return }
        guard let recordData = ArcaPairingVault.loadRecord().data else {
            if !silent {
                let now = Date()
                statusCapsule = ArcaStatusCapsuleModel(
                    id: UUID().uuidString,
                    title: "尚未配对本机",
                    message: "请先导入配对文件",
                    stageSummary: "未配对",
                    tone: .active,
                    isLoading: false,
                    progress: nil,
                    startedAt: now,
                    endedAt: now,
                    logs: [
                        ArcaTaskLogEntry(timestamp: now, message: "读取已安装应用需要本机 RPPairing 配对记录"),
                        ArcaTaskLogEntry(timestamp: now, message: "请前往「设置 → 设备配对」导入配对文件或执行本机自配对"),
                    ],
                    canCancel: false,
                    canRetry: false,
                    autoDismissAfter: 2.2
                )
                onChange?()
            }
            return
        }
        isListingInstalledApps = true
        // Quiet pull-to-refresh: UIRefreshControl already provides native feedback;
        // only pop the status capsule if listing fails!

        let host = hostIP
        let port = rpPort
        let isSignedIn = account.isSignedIn
        let currentTeamID = (account.teamID ?? lastVerifiedTeamID)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .uppercased()
        let accountTier = account.tier
        let defaultTeamName = account.teamName ?? "开发者签名"

        // If signed in without a cached Team ID yet (e.g. upgraded from an older build),
        // fetch Team ID silently in parallel so the library immediately filters to this Apple ID.
        if isSignedIn && (currentTeamID == nil || currentTeamID?.isEmpty == true) {
            syncAccountProfileSilently()
        }

        DispatchQueue.global(qos: .userInitiated).async {
            do {
                let endpoint = try self.resolveEndpointSynchronously(host: host, port: port)
                let listed = try ArcaP06DeviceBridge.listInstalledApps(
                    record: recordData,
                    ip: endpoint.ip,
                    port: endpoint.port
                )
                // Strictly filter to apps signed by the currently signed-in Apple ID's Team ID
                // (or locally archived by Arca), avoiding clutter from unrelated sideloaded/enterprise apps.
                let filteredApps = listed.apps.filter { app in
                    let hasArchive = ArcaManagedAppStore.hasArchive(forBundleID: app.bundleID)
                    guard isSignedIn else {
                        return hasArchive
                    }
                    guard let targetTeam = currentTeamID, !targetTeam.isEmpty else {
                        return hasArchive
                    }
                    let appTeam = app.teamID.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
                    if !appTeam.isEmpty {
                        return appTeam == targetTeam
                    }
                    return hasArchive
                }
                let items: [InstalledAppItem] = filteredApps.map { app in
                    let expiry = listed.expiryByBundleID[app.bundleID]
                    let validity: SigningValiditySource = expiry.map { .expirationDate($0) } ?? .unknown
                    let icon: AppIconDescriptor = app.iconPath.map { .iconFile(path: $0) }
                        ?? ArcaManagedAppStore.cachedIcon(for: app.bundleID)
                    let hint = ArcaManagedAppStore.hasArchive(forBundleID: app.bundleID)
                        ? "Arca 托管 · 可续签"
                        : "本账户已装 · 导入 IPA 后可续签"
                    return InstalledAppItem(
                        id: app.bundleID,
                        name: app.name,
                        bundleIdentifier: app.bundleID,
                        version: app.version.isEmpty ? "—" : app.version,
                        validitySource: validity,
                        teamName: defaultTeamName,
                        signingAccountHint: hint,
                        icon: icon,
                        renewalState: .idle
                    )
                }.sorted { lhs, rhs in
                    let lExp: Date = { if case .expirationDate(let d) = lhs.validitySource { return d }; return .distantFuture }()
                    let rExp: Date = { if case .expirationDate(let d) = rhs.validitySource { return d }; return .distantFuture }()
                    if lExp != rExp { return lExp < rExp }
                    return lhs.name.localizedCaseInsensitiveCompare(rhs.name) == .orderedAscending
                }

                let activeLimit: Int? = (accountTier == .freePersonal) ? 3 : nil
                let slots = ActiveSlotQuota(activeCount: items.count, limitCount: activeLimit)

                DispatchQueue.main.async {
                    self.isListingInstalledApps = false
                    self.deviceProfilesByBundleID = listed.profilesByBundleID
                    // Preserve any active renewing/failed card states so background list refresh
                    // NEVER desyncs bottom cards from the top status capsule!
                    let priorStates = Dictionary(uniqueKeysWithValues: self.installedApps.map { ($0.id, $0.renewalState) })
                    var mergedItems = items
                    for i in mergedItems.indices {
                        let appID = mergedItems[i].id
                        if let prior = priorStates[appID] {
                            switch prior {
                            case .renewing:
                                mergedItems[i].renewalState = prior
                            case .failed where self.trackedRenewals[appID]?.tone == .error:
                                mergedItems[i].renewalState = prior
                            default:
                                break
                            }
                        }
                    }
                    self.installedApps = mergedItems
                    self.activeSlots = slots
                    ArcaManagedAppStore.saveCachedInstalledApps(items)
                    if ArcaAutoRefreshManager.shared.settings.expiryReminderEnabled {
                        ArcaAutoRefreshManager.shared.rescheduleExpiryReminders(for: items)
                    }
                    if !self.deviceState.isConnected {
                        self.deviceState = .connected(
                            deviceName: "本机 iPhone",
                            transportNote: "回环 \(endpoint.host):\(endpoint.port)"
                        )
                    }
                    self.onChange?()
                }
            } catch {
                let msg = ArcaEngineErrorFormatter.message(for: error)
                DispatchQueue.main.async {
                    self.isListingInstalledApps = false
                    if !silent {
                        self.finishCapsuleError(
                            kind: .connectionCheck,
                            title: "读取已装应用失败",
                            message: "读取失败",
                            stageSummary: "连接未就绪",
                            log: msg,
                            canRetry: true,
                            autoDismissAfter: 3.5
                        )
                    } else {
                        self.onChange?()
                    }
                }
            }
        }
    }

    func installSignedPlan(
        planID: UUID,
        allowDegradations: Bool,
        completion: @escaping (Result<ArcaSignedResultViewModel, Error>) -> Void
    ) {
        guard !signingBusy else {
            completion(.failure(Issue("当前有签名/安装任务正在进行，请稍候。")))
            return
        }
        guard let pkg = activePackage,
              let plan = activeSigningPlan,
              plan.id == planID,
              let provider = activeProvider,
              let portal = activePortal,
              let workDir = activeWorkDir else {
            completion(.failure(Issue("签名计划已失效，请重新预检。")))
            return
        }
        guard let recordData = ArcaPairingVault.loadRecord().data else {
            completion(.failure(Issue("尚未导入或创建本机配对记录，请先前往「设置 → 设备配对」。")))
            return
        }

        let mappedRoot = plan.plans.first?.mapped ?? plan.rootBundleID
        let managed = ArcaManagedAppStore.hasArchive(forBundleID: mappedRoot)
        let keepArchive = GeneralPreferences.archiveNewApps || managed
        let alreadyInstalled = installedApps.contains { $0.id == mappedRoot }
        if GeneralPreferences.blockDuplicates && (alreadyInstalled || managed) {
            completion(.failure(Issue(L("This app is already installed or archived. Change Duplicate Installs in General to replace it."))))
            return
        }
        if !alreadyInstalled && plan.teamTier == .free && installedApps.count >= 3 {
            completion(.failure(Issue("免费个人 Apple 账户在本机最多同时激活 3 个侧载应用（当前已激活 \(installedApps.count) 个）。请先长按卸载 1 个不再需要的应用，或改用「仅签名并导出 IPA」。")))
            return
        }

        signingBusy = true
        let startMetrics = portal.metrics
        let preflightMs = activePreflightMs
        let host = hostIP
        let port = rpPort
        let excludedNames = Set(plan.removedExtensions.map(\.folderName))
        let sourceIPA = activePreparedIPAURL ?? activeOriginalIPAURL ?? workDir.appendingPathComponent("original.ipa")

        beginCapsule(
            kind: .signing,
            title: "签名并安装 \(plan.appDisplayName)",
            message: "准备签名材料…",
            stageSummary: "步骤 1/3 · 签名",
            log: "用户已确认，开始执行本地签名并直接安装到本机",
            progress: 0.12,
            canCancel: true
        )

        let installBridge = ArcaP06ProgressBridge { [weak self] phase, pct in
            guard let self else { return }
            if phase == 1 {
                self.appendCapsuleProgress(
                    message: "传输包体 \(pct)%…",
                    stageSummary: "步骤 2/3 · AFC 传输",
                    log: pct == 0 || pct == 50 || pct == 100 ? "AFC 上传进度 \(pct)%" : "传输中 \(pct)%",
                    progress: 0.45 + Double(pct) * 0.25 / 100.0
                )
            } else {
                self.appendCapsuleProgress(
                    message: "正在安装 \(pct)%…",
                    stageSummary: "步骤 3/3 · installd",
                    log: pct == 0 || pct == 50 || pct == 100 ? "系统安装进度 \(pct)%" : "安装中 \(pct)%",
                    progress: 0.70 + Double(pct) * 0.28 / 100.0
                )
            }
        }
        activeInstallBridges[mappedRoot] = installBridge

        DispatchQueue.global(qos: .userInitiated).async {
            do {
                let endpoint = try self.resolveEndpointSynchronously(host: host, port: port)
                let materials = try provider.fulfill(plan: plan)

                DispatchQueue.main.async {
                    self.appendCapsuleProgress(
                        message: "本地签名与校验…",
                        stageSummary: "步骤 1/3 · zsign",
                        log: "已获取签名材料，执行 zsign 重签名与零拷贝页哈希校验",
                        progress: 0.30
                    )
                }

                let endMetrics = portal.metrics
                var runMetrics = SigningRunMetrics()
                runMetrics.preflightMs = preflightMs
                runMetrics.portalDelta = PortalMetrics(
                    anisetteCalls: max(0, endMetrics.anisetteCalls - startMetrics.anisetteCalls),
                    anisetteCacheHits: max(0, endMetrics.anisetteCacheHits - startMetrics.anisetteCacheHits),
                    appleCalls: max(0, endMetrics.appleCalls - startMetrics.appleCalls)
                )

                let bundle = try pkg.sign(plan: plan, materials: materials, baseMetrics: runMetrics)
                // Zero-compression ZIP Store (level 0) slashes repack time for direct local installation!
                let packedIPA = try bundle.exportIPA(compressionLevel: 0)

                DispatchQueue.main.async {
                    self.appendCapsuleProgress(
                        message: "上传到本机安装队列…",
                        stageSummary: "步骤 2/3 · AFC",
                        log: "签名校验通过（\(bundle.metrics.signMs) ms），开始流式推送到 PublicStaging",
                        progress: 0.45
                    )
                }

                let rc = ArcaP06DeviceBridge.installIPA(
                    record: recordData,
                    ip: endpoint.ip,
                    port: endpoint.port,
                    ipaURL: packedIPA,
                    isUpgrade: alreadyInstalled,
                    bridge: installBridge
                )
                guard rc == 0 else {
                    throw Issue(ArcaP06DeviceBridge.errorMessage(for: rc))
                }

                // Do not replace a renewal source until the installation succeeds.
                let archiveNote: String
                if keepArchive {
                    do {
                        try ArcaManagedAppStore.saveArchive(
                            fromIPA: sourceIPA,
                            mappedBundleID: bundle.mappedRootBundleID,
                            originalBundleID: plan.rootBundleID,
                            displayName: plan.appDisplayName,
                            excludedExtensionFolders: excludedNames,
                            allowDegradations: allowDegradations
                        )
                        archiveNote = "已保存续签所需的原始 IPA"
                    } catch {
                        archiveNote = "安装成功，但续签存档未更新，请保留原始 IPA"
                    }
                } else {
                    archiveNote = "已按通用设置跳过新应用存档"
                }

                let resultVM = ArcaSignedResultViewModel(
                    planID: bundle.planID,
                    appDisplayName: plan.appDisplayName,
                    mappedRootBundleID: bundle.mappedRootBundleID,
                    teamID: bundle.teamID,
                    verifiedMachOCount: bundle.integrity.verifiedMachOCount,
                    verifiedComponentCount: bundle.integrity.verifiedComponentCount,
                    unpackMs: bundle.metrics.unpackMs,
                    preflightMs: bundle.metrics.preflightMs,
                    signMs: bundle.metrics.signMs,
                    verifyMs: bundle.metrics.verifyMs,
                    anisetteCalls: bundle.metrics.portalDelta.anisetteCalls,
                    appleCalls: bundle.metrics.portalDelta.appleCalls,
                    usedCachedMaterials: bundle.metrics.usedCachedMaterials,
                    earliestExpiry: bundle.profileEarliestExpiry,
                    exportedIPAURL: packedIPA
                )

                DispatchQueue.main.async {
                    self.signingBusy = false
                    self.activeInstallBridges.removeValue(forKey: mappedRoot)
                    self.activeSignedBundle = bundle
                    self.finishCapsuleSuccess(
                        title: "安装完成",
                        message: "\(plan.appDisplayName) 已安装",
                        stageSummary: "已安装到桌面",
                        log: archiveNote,
                        autoDismissAfter: 2.2
                    )
                    self.refreshInstalledApps(silent: true)
                    completion(.success(resultVM))
                }
            } catch {
                let msg = ArcaEngineErrorFormatter.message(for: error)
                DispatchQueue.main.async {
                    self.signingBusy = false
                    self.activeInstallBridges.removeValue(forKey: mappedRoot)
                    self.finishCapsuleError(
                        kind: .signing,
                        title: "安装未完成",
                        message: "安装失败",
                        stageSummary: "已中止",
                        log: msg,
                        canRetry: false,
                        autoDismissAfter: 5.0
                    )
                    completion(.failure(error))
                }
            }
        }
    }

    func uninstallInstalledApp(bundleID: String) {
        guard let recordData = ArcaPairingVault.loadRecord().data else { return }
        let name = installedApps.first(where: { $0.id == bundleID })?.name ?? bundleID
        beginCapsule(
            kind: .signing,
            title: "卸载 \(name)",
            message: "正在卸载 \(name)…",
            stageSummary: "installation_proxy",
            log: "请求系统卸载 \(bundleID)",
            progress: 0.4,
            canCancel: false
        )

        let host = hostIP
        let port = rpPort
        let bridge = ArcaP06ProgressBridge { _, _ in }

        DispatchQueue.global(qos: .userInitiated).async {
            do {
                let endpoint = try self.resolveEndpointSynchronously(host: host, port: port)
                let rc = ArcaP06DeviceBridge.uninstallApp(
                    record: recordData,
                    ip: endpoint.ip,
                    port: endpoint.port,
                    bundleID: bundleID,
                    bridge: bridge
                )
                guard rc == 0 else {
                    throw Issue(ArcaP06DeviceBridge.errorMessage(for: rc))
                }
                ArcaManagedAppStore.removeArchive(forBundleID: bundleID)
                DispatchQueue.main.async {
                    self.installedApps.removeAll { $0.id == bundleID }
                    self.finishCapsuleSuccess(
                        title: "已卸载",
                        message: "\(name) 已卸载",
                        stageSummary: "已清理",
                        log: "已卸载应用并清理本地续签存档",
                        autoDismissAfter: 1.8
                    )
                    self.refreshInstalledApps(silent: true)
                }
            } catch {
                let msg = ArcaEngineErrorFormatter.message(for: error)
                DispatchQueue.main.async {
                    self.finishCapsuleError(
                        kind: .signing,
                        title: "卸载失败",
                        message: "卸载未完成",
                        stageSummary: "失败",
                        log: msg,
                        canRetry: false,
                        autoDismissAfter: 4.0
                    )
                }
            }
        }
    }

    func refreshAllAppsForShortcut() async -> ArcaShortcutRefreshOutcome {
        let outcome = await refreshAppsForAutoRefresh(thresholdDays: nil, excludedBundleIDs: [])
        switch outcome {
        case .succeeded(let count, _):
            return .succeeded(count: count)
        case .notSignedIn:
            return .notSignedIn
        case .notPaired:
            return .notPaired
        case .vpnNotConnected:
            return .vpnNotConnected
        case .sessionExpired:
            return .sessionExpired
        case .noEligibleApps, .skippedFresh:
            return .noRenewableApps
        case .partialFailure(let s, let f, let d):
            return .partialFailure(succeeded: s, failed: f, detail: d)
        case .failed(let d):
            return .failed(detail: d)
        default:
            return .failed(detail: L("Refresh deferred."))
        }
    }

    func refreshAppsForAutoRefresh(
        thresholdDays: Int?,
        excludedBundleIDs: Set<String>
    ) async -> ArcaAutoRefreshOutcome {
        guard authState.keychain.hasSavedSession, (try? ArcaCredentialStore.load()) != nil else {
            return .notSignedIn
        }
        guard ArcaPairingVault.loadRecord().data != nil else {
            return .notPaired
        }

        // Refresh live installed app list over local loopback first (verifies VPN/D13 is active).
        if !isListingInstalledApps {
            refreshInstalledApps(silent: false)
        }
        let listDeadline = Date().addingTimeInterval(35)
        while isListingInstalledApps && Date() < listDeadline {
            try? await Task.sleep(nanoseconds: 200_000_000)
        }

        if !deviceState.isConnected && installedApps.isEmpty {
            return .vpnNotConnected
        }

        let includedApps = installedApps.filter { !excludedBundleIDs.contains($0.id) }
        guard !includedApps.isEmpty else {
            return .noEligibleApps
        }

        var minDays: Int? = nil
        var dueApps: [InstalledAppItem] = []
        for app in includedApps {
            switch app.validityStatus() {
            case .expired:
                minDays = 0
                dueApps.append(app)
            case .expiringSoon(let d), .valid(let d):
                if minDays == nil || d < minDays! { minDays = d }
                if let thresholdDays {
                    if d <= thresholdDays { dueApps.append(app) }
                } else {
                    dueApps.append(app)
                }
            case .unknown:
                dueApps.append(app)
            }
        }

        let skippedCount = includedApps.count - dueApps.count
        if dueApps.isEmpty {
            return .skippedFresh(minDays: minDays)
        }

        // Single-tunnel batch renewal: non-self apps share ONE RSD tunnel, and Arca itself runs strictly LAST.
        let renewableIDs = dueApps.map(\.id)
        runBatchAtomicRenewal(ids: renewableIDs)

        let renewDeadline = Date().addingTimeInterval(180)
        while Date() < renewDeadline {
            let stillRunning = activeBatchRenewalToken != nil || renewableIDs.contains { id in
                trackedRenewals[id]?.isLoading == true
            }
            if !stillRunning { break }
            try? await Task.sleep(nanoseconds: 250_000_000)
        }

        var succeededCount = 0
        var failures: [(name: String, reason: String)] = []
        for id in renewableIDs {
            guard let app = installedApps.first(where: { $0.id == id }) else { continue }
            switch app.renewalState {
            case .succeeded:
                succeededCount += 1
            case .failed(let reason):
                failures.append((app.name, reason))
            case .unavailable(let reason):
                failures.append((app.name, reason))
            case .renewing:
                failures.append((app.name, L("Refresh timed out")))
            case .idle:
                if trackedRenewals[id]?.tone == .success {
                    succeededCount += 1
                } else {
                    failures.append((app.name, L("Cancelled")))
                }
            }
        }

        if failures.isEmpty && succeededCount > 0 {
            return .succeeded(count: succeededCount, skipped: skippedCount)
        }

        let combinedReasons = failures.map { "\($0.name): \($0.reason)" }.joined(separator: "; ")
        if succeededCount == 0 {
            if combinedReasons.contains("401") || combinedReasons.contains("-80046") || combinedReasons.contains("会话") || combinedReasons.contains("重新登录") {
                return .sessionExpired
            }
            if combinedReasons.contains("回环") || combinedReasons.contains("LocalDevVPN") || combinedReasons.contains("端口") {
                return .vpnNotConnected
            }
            return .failed(detail: combinedReasons.isEmpty ? L("Refresh did not complete") : combinedReasons)
        }
        return .partialFailure(succeeded: succeededCount, failed: failures.count, detail: combinedReasons)
    }

    // MARK: - Direct URL IPA Download (Import IPA from URL)

    func downloadIPAFromURL(
        _ url: URL,
        onReady: @escaping @MainActor (URL) -> Void
    ) {
        activeIPADownloader?.cancel()
        activeIPADownloader = nil

        lastDownloadIPAURL = url
        lastDownloadIPACompletion = onReady

        let rawName = url.lastPathComponent.trimmingCharacters(in: .whitespacesAndNewlines)
        let displayName = (!rawName.isEmpty && rawName != "/") ? rawName : (url.host ?? "IPA")
        let hostText = url.host ?? url.absoluteString

        beginCapsule(
            kind: .ipaDownload,
            title: L("Downloading IPA"),
            message: L("Downloading %@", displayName),
            stageSummary: L("Connecting…"),
            log: L("Downloading %@ from %@", displayName, hostText),
            progress: 0.0,
            canCancel: true
        )

        let downloader = ArcaURLIPADownloader(
            url: url,
            onProgress: { [weak self] written, expected in
                guard let self, self.activeCapsuleKind == .ipaDownload, let existing = self.statusCapsule else { return }
                let writtenStr = ByteCountFormatter.string(fromByteCount: written, countStyle: .file)
                let stageText: String
                let msgText: String
                let progressVal: Double?
                if expected > 0 {
                    let ratio = min(max(Double(written) / Double(expected), 0.0), 1.0)
                    let pct = Int((ratio * 100).rounded())
                    let totalStr = ByteCountFormatter.string(fromByteCount: expected, countStyle: .file)
                    msgText = L("Downloading %@ %lld%%", displayName, pct)
                    stageText = "\(writtenStr) / \(totalStr)"
                    progressVal = ratio
                } else {
                    msgText = L("Downloading %@", displayName)
                    stageText = L("Downloaded %@", writtenStr)
                    progressVal = nil
                }
                self.statusCapsule = ArcaStatusCapsuleModel(
                    id: existing.id,
                    title: existing.title,
                    message: msgText,
                    stageSummary: stageText,
                    tone: .active,
                    isLoading: true,
                    progress: progressVal,
                    startedAt: existing.startedAt,
                    endedAt: nil,
                    logs: existing.logs,
                    canCancel: true,
                    canRetry: false,
                    autoDismissAfter: nil
                )
                self.onChange?()
            },
            onCompletion: { [weak self] result in
                guard let self else { return }
                self.activeIPADownloader = nil
                switch result {
                case .success(let localIPAURL):
                    let finalName = localIPAURL.lastPathComponent
                    let sizeBytes = ((try? FileManager.default.attributesOfItem(atPath: localIPAURL.path))?[.size] as? NSNumber)?.int64Value ?? 0
                    let sizeStr = ByteCountFormatter.string(fromByteCount: sizeBytes, countStyle: .file)
                    ArcaTheme.successNotificationHaptic()
                    self.finishCapsuleSuccess(
                        title: L("IPA Downloaded"),
                        message: L("Ready · %@", finalName),
                        stageSummary: sizeStr,
                        log: L("Verified IPA archive %@ (%@). Opening signing preflight…", finalName, sizeStr),
                        autoDismissAfter: 1.5
                    )
                    onReady(localIPAURL)

                case .failure(let err):
                    if case .cancelled = err {
                        if self.activeCapsuleKind == .ipaDownload {
                            self.statusCapsule = nil
                            self.activeCapsuleKind = .none
                            self.onChange?()
                        }
                        return
                    }
                    self.finishCapsuleError(
                        kind: .ipaDownload,
                        title: L("Download Failed"),
                        message: L("Download Failed"),
                        stageSummary: displayName,
                        log: err.localizedDescription,
                        canRetry: true
                    )
                }
            }
        )

        activeIPADownloader = downloader
        downloader.start()
    }

    private nonisolated static let loopbackCacheLock = NSLock()
    private nonisolated(unsafe) static var cachedLoopbackPorts: [String: (port: Int, updatedAt: Date)] = [:]

    private nonisolated static func invalidateCachedLoopbackPort(for host: String) {
        loopbackCacheLock.lock()
        cachedLoopbackPorts.removeValue(forKey: host)
        loopbackCacheLock.unlock()
    }

    private nonisolated func resolveEndpointSynchronously(
        host: String,
        port: String,
        bypassCache: Bool = false
    ) throws -> RPEndpoint {
        let trimmedPort = port.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedPort.isEmpty, let ep = RPEndpoint(host, trimmedPort) {
            return ep
        }
        if !bypassCache {
            Self.loopbackCacheLock.lock()
            let cached = Self.cachedLoopbackPorts[host]
            Self.loopbackCacheLock.unlock()
            if let cached, Date().timeIntervalSince(cached.updatedAt) < 180,
               let ep = RPEndpoint(host, String(cached.port)) {
                return ep
            }
        }
        let sem = DispatchSemaphore(value: 0)
        var discoveredPort: Int?
        var retainedDiscovery: ArcaLoopbackDiscovery?
        DispatchQueue.main.async {
            let disc = ArcaLoopbackDiscovery()
            retainedDiscovery = disc
            disc.find(timeout: 4.5) { p in
                discoveredPort = p
                retainedDiscovery = nil
                sem.signal()
            }
        }
        _ = sem.wait(timeout: .now() + 5.5)
        _ = retainedDiscovery
        guard let p = discoveredPort, let ep = RPEndpoint(host, String(p)) else {
            throw Issue("未发现本机 _remotepairing._tcp 回环端口，请确认 LocalDevVPN / Surge 回环已开启。")
        }
        Self.loopbackCacheLock.lock()
        Self.cachedLoopbackPorts[host] = (port: p, updatedAt: Date())
        Self.loopbackCacheLock.unlock()
        return ep
    }
}
#endif
