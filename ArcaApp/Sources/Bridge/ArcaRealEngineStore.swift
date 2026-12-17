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
    /// Honest empty list until P06 (installation_proxy + installed apps inspection) is implemented.
    private(set) var installedApps: [InstalledAppItem] = []
    private(set) var statusCapsule: ArcaStatusCapsuleModel? = nil

    var canRenew: Bool { false }
    var onChange: (() -> Void)?

    // MARK: - Engine Internals

    private let signingVault = ArcaSigningVault()
    private let resourceCache = ResourceCache()
    private let submissionGuard = SubmissionGuard()
    private let anisetteRegistry = ArcaAnisetteRegistry()
    private var probingDirectory = false
    private(set) var suggestedFallbackServer: ArcaAnisetteServer? = nil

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
    private var lastVerifiedTier: AccountTier = .unknown

    private var pairingRecordSummary: String = "尚未检查配对记录"
    private var hasRPPairingRecord = false
    private var hasAnyPairingRecord = false
    private var cachedUDIDMasked: String? = nil
    private var cachedUDIDSource: String? = nil
    private var hostIP: String = "127.0.0.1"
    private var rpPort: String = ""
    private var pairingBusy = false
    private var lastPairingStatus: String? = nil

    private var activeDiscovery: ArcaLoopbackDiscovery?
    private var activeDeviceBridge: ArcaTrustedDeviceBridge?
    private var activeCapsuleKind: ActiveCapsuleKind = .none

    private(set) var isRefreshingResources = false
    private(set) var lastResourceError: String? = nil

    // Active P05 local signing session state
    private var activePackage: Package?
    private var activeWorkDir: URL?
    private var activeIconPath: String?
    private var activeResolvedDevice: ResolvedDevice?
    private var activeSigningPlan: SigningPlan?
    private var activeProvider: CachedMaterialProvider?
    private var activePortal: Portal?
    private var activeSignedBundle: SignedAppBundle?
    private var activePreflightMs: Int = 0
    private var signingBusy = false

    private var hasCheckedLaunch = false

    private enum ActiveCapsuleKind {
        case none
        case connectionCheck
        case auth
        case pairing
        case resourceRefresh
        case signing
    }

    // MARK: - Init (Local-First, Zero Network Calls)

    init() {
        arcaActiveAuthStore = self
        cleanupStaleTempWorkspaces()
        hydrateLocalSessionState()
        hydrateLocalPairingState()
    }

    private func cleanupStaleTempWorkspaces() {
        let tmp = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
        guard let entries = try? FileManager.default.contentsOfDirectory(at: tmp, includingPropertiesForKeys: nil) else {
            return
        }
        for url in entries where url.lastPathComponent.hasPrefix("arca-sign-") {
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
                let tier = Self.mapTier(cachedTeam?.tier)
                let teamDisplay = lastVerifiedTeamName ?? cachedTeam?.teamID
                account = AccountSnapshot(
                    isSignedIn: true,
                    displayName: teamDisplay ?? "Apple 开发者账户",
                    maskedIdentifier: Self.maskADSID(adsid),
                    teamName: teamDisplay,
                    tier: tier
                )
                lastAuthNote = "本机会话已加载（冷启动未联网，可按需验证或直接签名预检）"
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

    // MARK: - ArcaStoreProviding

    func checkConnectionOnLaunch() {
        guard !hasCheckedLaunch else { return }
        hasCheckedLaunch = true
        hydrateLocalPairingState()

        if hasRPPairingRecord {
            verifyLoopbackConnection(host: hostIP, port: rpPort, forceD13: true)
        } else {
            let now = Date()
            statusCapsule = ArcaStatusCapsuleModel(
                id: UUID().uuidString,
                title: "设备状态",
                message: "尚未配对设备",
                stageSummary: "未配对",
                tone: .active,
                isLoading: false,
                progress: nil,
                startedAt: now,
                endedAt: now,
                logs: [
                    ArcaTaskLogEntry(timestamp: now, message: "尚未导入或创建本机 RPPairing 配对记录"),
                    ArcaTaskLogEntry(timestamp: now, message: "前往「设置 → 设备配对」导入配对文件或本机自配对"),
                ],
                canCancel: false,
                canRetry: false,
                autoDismissAfter: 1.8
            )
            activeCapsuleKind = .connectionCheck
            onChange?()
        }
    }

    func refreshAllApps() {
        // In D13+P04+P05 stage (pre-P06), top Refresh checks real loopback connection
        // and refreshes real read-only Developer Portal resources if signed in.
        if hasRPPairingRecord {
            verifyLoopbackConnection(host: hostIP, port: rpPort, forceD13: true)
        }
        if authState.keychain.hasSavedSession {
            refreshDeveloperResources()
        } else if !hasRPPairingRecord {
            let now = Date()
            statusCapsule = ArcaStatusCapsuleModel(
                id: UUID().uuidString,
                title: "状态检查",
                message: "请先登录与配对",
                stageSummary: "未就绪",
                tone: .active,
                isLoading: false,
                progress: nil,
                startedAt: now,
                endedAt: now,
                logs: [
                    ArcaTaskLogEntry(timestamp: now, message: "尚未登录 Apple 账户，且尚未配对本机"),
                    ArcaTaskLogEntry(timestamp: now, message: "前往「设置」完成登录与设备配对后即可开始本地签名"),
                ],
                canCancel: false,
                canRetry: false,
                autoDismissAfter: 2.0
            )
            onChange?()
        }
    }

    func renewApp(id: String) {
        // Not implemented until P06; never fabricate renewal.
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
        case .none:
            break
        }
    }

    func cancelSubTask(id: String) {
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
        case .signing, .none:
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
            developerPortalLabel: authState.developerPortal.label,
            lastNote: lastAuthNote
        )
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
            let limit = DispatchSemaphore(value: 6)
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
        }
        anisetteRegistry.setAutoMode()
        suggestedFallbackServer = nil
        onChange?()
        if !authState.keychain.hasSavedSession {
            probeAnisetteDirectory(includeOthers: false, force: false)
        }
    }

    func selectAnisetteManual(origin: String, clearingSessionIfNeeded: Bool) {
        let norm = ArcaAnisetteRegistry.normalizeOrigin(origin) ?? origin
        if clearingSessionIfNeeded && authState.keychain.hasSavedSession && authState.keychain.savedOrigin != norm {
            _ = signOut()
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
        let cleanOrigin = origin.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanEmail = email.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanOrigin.isEmpty, !cleanEmail.isEmpty, !password.isEmpty else {
            lastAuthNote = "请填写服务地址、Apple ID 和密码"
            onChange?()
            return
        }
        // Fresh login starts with saved = nil so stale adi_pb never poisons a new Apple ID;
        // existing Keychain session remains untouched until the new login succeeds.
        executeAuth(origin: cleanOrigin, email: cleanEmail, password: password, saved: nil, restore: false)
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
            executeAuth(origin: origin, email: "", password: "", saved: saved, restore: true)
        } catch {
            lastAuthNote = "无法读取钥匙串，请在解锁后重试"
            onChange?()
        }
    }

    private func executeAuth(origin: String, email: String, password: String, saved: [String: Any]?, restore: Bool) {
        let payload: [String: Any] = [
            "origin": origin,
            "email": restore ? "" : email,
            "password": restore ? "" : password,
            "saved": saved as Any? ?? NSNull(),
            "restore": restore,
            "consent": true,
        ]
        guard let input = try? JSONSerialization.data(withJSONObject: payload) else {
            lastAuthNote = "登录参数构造失败"
            onChange?()
            return
        }

        arcaActiveAuthStore = self
        authBusy = true
        authStopping = false
        awaitingTwoFactor = false
        currentAuthStageText = restore ? "正在验证已保存会话…" : "正在登录 Apple 账户…"
        authState.appleAuth = .verifying(stage: currentAuthStageText ?? "")
        lastAuthNote = currentAuthStageText

        beginCapsule(
            kind: .auth,
            title: restore ? "验证 Apple 会话" : "Apple 账户登录",
            message: restore ? "验证会话中…" : "登录中…",
            stageSummary: "连接 Apple",
            log: restore ? "使用已保存令牌向 Apple 发起会话验证" : "开始 SRP 认证流程（不向辅助服务发送密码）",
            canCancel: true
        )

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
        if stage == 3 || stage == 7 {
            awaitingTwoFactor = true
            lastAuthNote = (stage == 7) ? "验证码未通过，请重新输入 6 位数字验证码" : "请在登录页输入 Apple 6 位双重认证验证码"
            appendCapsuleProgress(message: "等待双重验证码", stageSummary: label, log: label)
        } else {
            awaitingTwoFactor = false
            appendCapsuleProgress(message: label, stageSummary: "步骤 \(stage + 1)/\(authStages.count)", log: label)
        }
    }

    func submitTwoFactorCode(_ code: String) -> Bool {
        let trimmed = code.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.withCString({ arca_code($0) }) == 1 else {
            lastAuthNote = "请输入有效的 6 位数字验证码"
            onChange?()
            return false
        }
        awaitingTwoFactor = false
        lastAuthNote = "已提交验证码，等待 Apple 校验…"
        appendCapsuleProgress(message: "校验验证码…", stageSummary: "2FA 校验", log: "已提交 6 位双重认证验证码")
        return true
    }

    func cancelAuth() {
        guard authBusy else { return }
        authStopping = true
        awaitingTwoFactor = false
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
            resourceCache.invalidate(vault: signingVault)
            authState.applySessionCleared()
            account = .signedOut
            appIDQuota = .unavailable
            certificates = []
            lastVerifiedTeamName = nil
            lastVerifiedTier = .unknown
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

    private func finishAuth(_ data: Data?, origin: String, restored: Bool) {
        let stopped = authStopping
        authBusy = false
        authStopping = false
        awaitingTwoFactor = false
        currentAuthStageText = nil

        if stopped {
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
            let stageName = authStages[failedStage]
            authState.applyAuthFailure(
                stageIndex: failedStage,
                stageName: stageName,
                code: code,
                restored: restored,
                origin: origin,
                diag: diag
            )
            if failedStage == 1 {
                anisetteRegistry.recordStageOneFailure(origin: origin)
                if !restored && !authState.keychain.hasSavedSession {
                    suggestedFallbackServer = anisetteRegistry.nextHealthyFallback(excluding: origin)
                }
            }
            lastAuthNote = authState.appleAuth.label
            finishCapsuleError(
                kind: .auth,
                title: "认证未通过",
                message: stageName + "失败",
                stageSummary: code == 0 ? stageName : "代码 \(code)",
                log: authState.appleAuth.label,
                canRetry: restored,
                autoDismissAfter: 4.0
            )
            return
        }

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
        lastVerifiedTier = tier
        let adsid = saved["adsid"] as? String ?? ""
        account = AccountSnapshot(
            isSignedIn: true,
            displayName: teamName,
            maskedIdentifier: Self.maskADSID(adsid),
            teamName: teamName,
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
            message: restored ? "会话验证通过" : "Apple 账户已登录",
            stageSummary: teamName,
            log: "\(teamSummary)（\(savedOK ? "已写入钥匙串" : "钥匙串写入失败")）"
        )

        // Automatically query read-only App IDs & Certificates once online verification succeeds.
        refreshDeveloperResources()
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
        if !trimmedHost.isEmpty { hostIP = trimmedHost }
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
        beginCapsule(
            kind: .connectionCheck,
            title: "设备回环检测",
            message: "正在检测本机连接…",
            stageSummary: "发现端口",
            log: "检查回环通道与可信设备服务（D13）",
            canCancel: true
        )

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
                retried: false
            )
        }
    }

    private func runUDIDVerification(recordData: Data, endpoint: RPEndpoint, manualPort: Bool, retried: Bool) {
        appendCapsuleProgress(
            message: "连接本机回环…",
            stageSummary: "\(endpoint.host):\(endpoint.port)",
            log: "向 \(endpoint.host):\(endpoint.port) 发起 D13 握手与 UDID 校验"
        )

        let bridge = ArcaTrustedDeviceBridge(onStage: { [weak self] step, text in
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
                    _ = try? DeviceIdentityCache.save(udid: udid, pairingRecord: recordData, in: self.signingVault)
                    let masked = ArcaUDIDMasker.mask(udid)
                    self.cachedUDIDMasked = masked
                    self.cachedUDIDSource = DeviceResolutionSource.trustedService.label
                    self.deviceState = .connected(
                        deviceName: "本机 iPhone",
                        transportNote: "回环 \(endpoint.host):\(endpoint.port) · UDID \(masked)"
                    )
                    self.lastPairingStatus = "可信设备服务已验证在线（\(endpoint.host):\(endpoint.port)，UDID \(masked)）"
                    self.finishCapsuleSuccess(
                        title: "设备连接",
                        message: "本机已连接",
                        stageSummary: "D13 在线",
                        log: "回环 \(endpoint.host):\(endpoint.port) 验证通过，UDID \(masked)",
                        autoDismissAfter: 1.8
                    )
                    return
                }

                // Auto-retry Bonjour discovery once if port rotated
                if RPEndpoint.shouldRetryDiscovery(result: outcome.code, stage: outcome.stage, manualPort: manualPort, retried: retried) {
                    self.appendCapsuleProgress(
                        message: "重新发现回环端口…",
                        stageSummary: "端口重试",
                        log: "原端口连接未通，自动重新发现 _remotepairing._tcp"
                    )
                    self.resolveEndpoint(host: self.hostIP, manualPort: "") { [weak self] fresh in
                        guard let self else { return }
                        if let fresh {
                            self.runUDIDVerification(recordData: recordData, endpoint: fresh, manualPort: false, retried: true)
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
        guard !isRefreshingResources else { return }
        guard let saved = try? ArcaCredentialStore.load() else {
            lastResourceError = "尚未登录 Apple 账户，无法查询开发者资源"
            onChange?()
            return
        }

        isRefreshingResources = true
        lastResourceError = nil
        if activeCapsuleKind == .none || statusCapsule?.tone != .active {
            beginCapsule(
                kind: .resourceRefresh,
                title: "刷新开发者资源",
                message: "查询 App IDs 与证书…",
                stageSummary: "只读查询",
                log: "向 Apple 开发者门户发起只读查询（不执行任何写入）",
                canCancel: true
            )
        }

        let vault = signingVault
        let cache = resourceCache
        DispatchQueue.global(qos: .userInitiated).async {
            let portal = Portal(saved: saved) { updated in
                _ = try? ArcaCredentialStore.save(updated)
            }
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
                    self.lastVerifiedTeamName = teamName
                    self.lastVerifiedTier = Self.mapTier(detectedTier)
                    self.account = AccountSnapshot(
                        isSignedIn: true,
                        displayName: teamName,
                        maskedIdentifier: Self.maskADSID(adsid),
                        teamName: teamName,
                        tier: Self.mapTier(detectedTier)
                    )
                    self.authState.developerPortal = .readable(certs: true, appIDs: true, profiles: true)
                    if self.activeCapsuleKind == .resourceRefresh {
                        self.finishCapsuleSuccess(
                            title: "开发者资源已同步",
                            message: "资源已更新",
                            stageSummary: "App IDs \(records.count) · 证书 \(parsedCerts.count)",
                            log: "只读同步完成：\(records.count) 个 App ID，\(parsedCerts.count) 张证书"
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

        DispatchQueue.global(qos: .userInitiated).async {
            do {
                try FileManager.default.createDirectory(at: workDir, withIntermediateDirectories: true)
                let destIPA = workDir.appendingPathComponent("input.ipa")
                var accessed = false
                if !fromPicker {
                    accessed = ipaURL.startAccessingSecurityScopedResource()
                }
                defer {
                    if accessed { ipaURL.stopAccessingSecurityScopedResource() }
                }
                try IPAImportPolicy.copyIntoWorkspace(ipaURL, to: destIPA, fromPicker: fromPicker, temporary: tempRoot)

                let pkg = try Package(input: destIPA, work: workDir)
                let iconPath = ArcaAppIconExtractor.extractIconPath(
                    from: pkg.app,
                    info: pkg.parts[0].info,
                    outputDir: workDir
                )

                DispatchQueue.main.async {
                    self.appendCapsuleProgress(
                        message: "确认本机 UDID…",
                        stageSummary: "步骤 2/3 · 设备",
                        log: "解包完成（\(pkg.unpackMs) ms），识别主应用 \(pkg.displayName) 与 \(pkg.allExtensions.count) 个扩展",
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
                let portal = Portal(saved: saved) { updated in
                    _ = try? ArcaCredentialStore.save(updated)
                }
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
                let vm = Self.makePlanViewModel(plan: plan, package: pkg, iconPath: iconPath)

                DispatchQueue.main.async {
                    self.signingBusy = false
                    self.activeWorkDir = workDir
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
                let vm = Self.makePlanViewModel(plan: plan, package: pkg, iconPath: iconPath)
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
        iconPath: String?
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
            writes.append("注册 \(plan.missingAppIDCount) 个新的 App ID")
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
            quotaSummary: plan.quotaState.summary,
            quotaBlocksRegistration: plan.quotaState.blocksRegistration,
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
            fullSummary: plan.summary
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
}
#endif
