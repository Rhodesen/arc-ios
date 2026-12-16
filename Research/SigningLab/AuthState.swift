import Foundation

// MARK: - 4-Axis Decoupled Authentication State Model (Zero UIKit Dependency)

enum AnisetteServiceStatus: Equatable {
    case unchecked(origin: String)
    case checking(origin: String)
    case healthy(origin: String, latencyMs: Int, reprovisioned: Bool)
    case degraded(origin: String, substage: String, httpCode: Int?, anisetteCode: Int?, reason: String)
    case unavailable(origin: String, substage: String, httpCode: Int?, anisetteCode: Int?, reason: String)

    var label: String {
        switch self {
        case .unchecked(let origin):
            return "未检测（\(origin)）"
        case .checking(let origin):
            return "检测中（\(origin)）…"
        case .healthy(let origin, let ms, let reprov):
            let extra = reprov ? " · 已自动刷新注册材料" : ""
            return "可用（\(origin) · \(ms) ms\(extra)）"
        case .degraded(let origin, let sub, let http, let ani, let reason):
            return "受限（\(origin) · \(Self.formatDetail(substage: sub, http: http, ani: ani, reason: reason))）"
        case .unavailable(let origin, let sub, let http, let ani, let reason):
            return "不可用（\(origin) · \(Self.formatDetail(substage: sub, http: http, ani: ani, reason: reason))）"
        }
    }

    static func substageLabel(_ raw: String) -> String {
        switch raw {
        case "client_info": return "元数据 /v3/client_info"
        case "get_headers": return "获取认证头 /v3/get_headers"
        case "provisioning_ws", "ws_connect": return "注册通道 WebSocket 连接"
        case "ws_step_0", "ws_step_1", "ws_step_2", "ws_step_3": return "设备注册握手（\(raw)）"
        case "timeout": return "请求超时"
        case "origin": return "服务地址校验"
        case "": return "辅助服务阶段"
        default: return raw
        }
    }

    private static func formatDetail(substage: String, http: Int?, ani: Int?, reason: String) -> String {
        var parts = [substageLabel(substage)]
        if let http, http != 0 { parts.append("HTTP \(http)") }
        if let ani, ani != 0 { parts.append("Anisette \(ani)") }
        if !reason.isEmpty { parts.append(reason) }
        return parts.joined(separator: " · ")
    }
}

enum KeychainSessionStatus: Equatable {
    case absent
    case unreadable(reason: String)
    case corrupted(reason: String)
    case present(origin: String, hasRecord: Bool, hasToken: Bool)

    var hasSavedSession: Bool {
        if case .present(_, let hasRecord, let hasToken) = self {
            return hasRecord && hasToken
        }
        return false
    }

    var savedOrigin: String? {
        if case .present(let origin, _, _) = self { return origin }
        return nil
    }

    var label: String {
        switch self {
        case .absent:
            return "无本机会话"
        case .unreadable(let reason):
            return "暂时不可读（\(reason)）"
        case .corrupted(let reason):
            return "记录损坏或字段不完整（\(reason)，未静默删除）"
        case .present(let origin, let hasRecord, let hasToken):
            if hasRecord && hasToken {
                return "已保存（绑定 \(origin)，字段完整）"
            }
            return "已保存但材料不完整（record=\(hasRecord ? "有" : "缺")，token=\(hasToken ? "有" : "缺")）"
        }
    }
}

enum AppleAuthStatus: Equatable {
    case signedOut
    case savedLocallyUnverified(origin: String)
    case verifying(stage: String)
    case verifiedOnline(teamsSummary: String)
    case sessionExpired(code: Int, stage: String)
    case temporarilyBlockedByAnisette(substage: String, httpCode: Int?, anisetteCode: Int?, reason: String)
    case failed(stage: String, code: Int, detail: String)

    var label: String {
        switch self {
        case .signedOut:
            return "未登录"
        case .savedLocallyUnverified:
            return "本地已保存（冷启动未在线重验，可直接进入签名预检）"
        case .verifying(let stage):
            return "在线验证中：\(stage)"
        case .verifiedOnline(let teams):
            return "已在线验证（\(teams)）"
        case .sessionExpired(let code, let stage):
            return "Apple 会话已过期或被拒（\(stage) · \(code)，原记录未删除，需重新登录）"
        case .temporarilyBlockedByAnisette(let sub, let http, let ani, let reason):
            var codes = [AnisetteServiceStatus.substageLabel(sub)]
            if let http, http != 0 { codes.append("HTTP \(http)") }
            if let ani, ani != 0 { codes.append("Anisette \(ani)") }
            if !reason.isEmpty { codes.append(reason) }
            return "受 Mac 辅助服务异常阻塞（原已保存会话未失效、未退出登录：\(codes.joined(separator: " · "))）"
        case .failed(let stage, let code, let detail):
            let c = code == 0 ? "" : " (\(code))"
            return "认证未通过：\(stage)\(c)\(detail.isEmpty ? "" : " · " + detail)"
        }
    }
}

enum DeveloperPortalStatus: Equatable {
    case notChecked
    case readable(certs: Bool, appIDs: Bool, profiles: Bool)
    case partialFailure(detail: String)
    case authRequired(code: Int)

    var label: String {
        switch self {
        case .notChecked:
            return "未在线检查"
        case .readable(let c, let i, let p):
            return "只读可用（证书=\(c ? "可" : "否") · App IDs=\(i ? "可" : "否") · 描述文件=\(p ? "可" : "否")）"
        case .partialFailure(let detail):
            return "部分可读（\(detail)）"
        case .authRequired(let code):
            return "需要重新授权（\(code)）"
        }
    }
}

struct AuthDiagnostic: Equatable {
    let substage: String
    let httpCode: Int?
    let anisetteCode: Int?
    let reprovisioned: Bool

    static func parse(_ dict: Dict?) -> AuthDiagnostic? {
        guard let dict else { return nil }
        let sub = dict["substage"] as? String ?? ""
        let http = dict["httpCode"] as? Int
        let ani = dict["anisetteCode"] as? Int
        let reprov = (dict["reprovisioned"] as? Bool) ?? false
        if sub.isEmpty && (http == nil || http == 0) && (ani == nil || ani == 0) && !reprov {
            return nil
        }
        return AuthDiagnostic(
            substage: sub,
            httpCode: (http == 0) ? nil : http,
            anisetteCode: (ani == 0) ? nil : ani,
            reprovisioned: reprov
        )
    }
}

struct AnisetteProbeResult: Equatable {
    let origin: String
    let reachable: Bool
    let platformOk: Bool
    let httpCode: Int
    let latencyMs: Int
    let substage: String
    let error: String

    static func parse(origin: String, json: Dict) -> AnisetteProbeResult {
        AnisetteProbeResult(
            origin: origin,
            reachable: (json["reachable"] as? Bool) ?? false,
            platformOk: (json["platformOk"] as? Bool) ?? false,
            httpCode: json["httpCode"] as? Int ?? 0,
            latencyMs: json["latencyMs"] as? Int ?? 0,
            substage: json["stage"] as? String ?? "client_info",
            error: json["error"] as? String ?? ""
        )
    }
}

/// Pure, deterministic, thread-safe coordinator keeping all 4 authentication axes decoupled.
struct AuthCoordinatorState: Equatable {
    var defaultOrigin: String
    var keychain: KeychainSessionStatus = .absent
    var anisette: AnisetteServiceStatus
    var appleAuth: AppleAuthStatus = .signedOut
    var developerPortal: DeveloperPortalStatus = .notChecked
    var localLoadCount: Int = 0
    var onlineAuthCount: Int = 0

    init(defaultOrigin: String = "https://ani.sidestore.io") {
        self.defaultOrigin = defaultOrigin
        self.anisette = .unchecked(origin: defaultOrigin)
    }

    /// Cold-start / local-first hydration: NEVER triggers network calls, NEVER wipes corrupted Keychain.
    mutating func applyLocalKeychainInspect(
        origin: String?,
        hasRecord: Bool,
        hasToken: Bool,
        readError: String? = nil,
        corruptedReason: String? = nil
    ) {
        localLoadCount += 1
        if let readError {
            keychain = .unreadable(reason: readError)
            // Keep existing appleAuth if already verified; otherwise do not fabricate signed-in
            if case .verifiedOnline = appleAuth { } else { appleAuth = .signedOut }
            return
        }
        if let corruptedReason {
            keychain = .corrupted(reason: corruptedReason)
            appleAuth = .signedOut
            return
        }
        guard let origin, !origin.isEmpty else {
            keychain = .absent
            appleAuth = .signedOut
            developerPortal = .notChecked
            return
        }
        keychain = .present(origin: origin, hasRecord: hasRecord, hasToken: hasToken)
        if case .unchecked = anisette {
            anisette = .unchecked(origin: origin)
        }
        if hasRecord && hasToken {
            switch appleAuth {
            case .verifiedOnline, .temporarilyBlockedByAnisette, .sessionExpired:
                break // Preserve richer runtime state across hot foreground resumes!
            case .signedOut, .savedLocallyUnverified, .verifying, .failed:
                appleAuth = .savedLocallyUnverified(origin: origin)
            }
        } else {
            appleAuth = .failed(stage: "钥匙串检查", code: 0, detail: "本地会话字段缺失，需重新登录")
        }
    }

    /// Independent read-only Anisette probe result: NEVER alters Keychain or signs user out!
    mutating func applyAnisetteProbe(_ probe: AnisetteProbeResult) {
        if probe.reachable && probe.platformOk {
            anisette = .healthy(origin: probe.origin, latencyMs: probe.latencyMs, reprovisioned: false)
            // If Apple auth was previously blocked only by Anisette and Keychain is intact, restore local saved state!
            if case .temporarilyBlockedByAnisette = appleAuth, let orig = keychain.savedOrigin {
                appleAuth = .savedLocallyUnverified(origin: orig)
            }
        } else if probe.reachable && !probe.platformOk {
            anisette = .degraded(
                origin: probe.origin,
                substage: probe.substage,
                httpCode: probe.httpCode == 0 ? nil : probe.httpCode,
                anisetteCode: nil,
                reason: probe.error.isEmpty ? "返回数据缺少有效 Mac 平台字段" : probe.error
            )
        } else {
            anisette = .unavailable(
                origin: probe.origin,
                substage: probe.substage,
                httpCode: probe.httpCode == 0 ? nil : probe.httpCode,
                anisetteCode: nil,
                reason: probe.error.isEmpty ? "无法连接或超时" : probe.error
            )
        }
    }

    mutating func applyAuthFailure(
        stageIndex: Int,
        stageName: String,
        code: Int,
        restored: Bool,
        origin: String,
        diag: AuthDiagnostic?
    ) {
        onlineAuthCount += 1
        // Stage 1 = Mac 辅助服务 (Anisette)
        if stageIndex == 1 {
            let sub = diag?.substage ?? ""
            let http = diag?.httpCode ?? (code >= 400 && code < 600 ? code : nil)
            let ani = diag?.anisetteCode ?? (code == -45061 ? -45061 : nil)
            let reason: String
            if ani == -45061 {
                reason = "辅助服务要求重新注册（-45061）"
            } else if http == 503 || code == 503 {
                reason = "服务暂不可用（503）"
            } else if http == 429 || code == 429 {
                reason = "请求频率受限（429）"
            } else if let http, http >= 500 {
                reason = "服务端异常（HTTP \(http)）"
            } else if let http, http == 403 {
                reason = "访问被拒绝（HTTP 403）"
            } else {
                reason = "网络、代理、TLS 或辅助服务响应异常"
            }
            anisette = .unavailable(origin: origin, substage: sub, httpCode: http, anisetteCode: ani, reason: reason)
            // CRITICAL INVARIANT: Anisette failure MUST NOT mark an existing Keychain session as signed-out!
            if keychain.hasSavedSession {
                appleAuth = .temporarilyBlockedByAnisette(substage: sub, httpCode: http, anisetteCode: ani, reason: reason)
            } else {
                appleAuth = .failed(stage: stageName, code: code, detail: reason)
            }
            return
        }

        // Apple token / session rejected (401 / -80046)
        if code == 401 || code == -80046 {
            appleAuth = .sessionExpired(code: code, stage: stageName)
            developerPortal = .authRequired(code: code)
            return
        }

        // Other Apple auth / 2FA / team query failure (preserve Keychain!)
        let hint = code == 503 ? "Apple 服务暂不可用" : code == 429 ? "Apple 请求受限" : "未通过"
        appleAuth = .failed(stage: stageName, code: code, detail: restored ? "\(hint)（原会话未删除）" : hint)
    }

    mutating func applyAuthTimeout(origin: String, restored: Bool) {
        onlineAuthCount += 1
        if keychain.hasSavedSession {
            anisette = .degraded(origin: origin, substage: "timeout", httpCode: nil, anisetteCode: nil, reason: "请求超时")
            appleAuth = .temporarilyBlockedByAnisette(substage: "timeout", httpCode: nil, anisetteCode: nil, reason: "请求超时，原会话已保留")
        } else {
            appleAuth = .failed(stage: "网络请求", code: 0, detail: restored ? "超时（原会话未删除）" : "请求超时，请稍后重试")
        }
    }

    mutating func applyAuthSuccess(
        origin: String,
        teamsSummary: String,
        checks: [Int],
        diag: AuthDiagnostic?,
        savedToKeychain: Bool
    ) {
        onlineAuthCount += 1
        anisette = .healthy(origin: origin, latencyMs: 0, reprovisioned: diag?.reprovisioned ?? false)
        if savedToKeychain {
            keychain = .present(origin: origin, hasRecord: true, hasToken: true)
        }
        appleAuth = .verifiedOnline(teamsSummary: teamsSummary)
        let c0 = checks.indices.contains(0) ? checks[0] : 0
        let c1 = checks.indices.contains(1) ? checks[1] : 0
        let c2 = checks.indices.contains(2) ? checks[2] : 0
        if c0 == 1 && c1 == 1 && c2 == 1 {
            developerPortal = .readable(certs: true, appIDs: true, profiles: true)
        } else if checks.isEmpty {
            developerPortal = .notChecked
        } else {
            developerPortal = .partialFailure(detail: "证书=\(c0 == 1 ? "可" : "\(c0)") · AppIDs=\(c1 == 1 ? "可" : "\(c1)") · 描述文件=\(c2 == 1 ? "可" : "\(c2)")")
        }
    }

    mutating func applySessionCleared() {
        keychain = .absent
        appleAuth = .signedOut
        developerPortal = .notChecked
        // Anisette service health is independent of whether user is signed in!
    }

    mutating func applyNetworkOrProxyChanged() {
        // Network switch invalidates only the cached Anisette reachability state, NEVER Keychain or Apple session!
        let origin = keychain.savedOrigin ?? defaultOrigin
        anisette = .unchecked(origin: origin)
        if case .temporarilyBlockedByAnisette = appleAuth, keychain.hasSavedSession {
            appleAuth = .savedLocallyUnverified(origin: origin)
        }
    }

    func formattedSummary(extraNote: String? = nil) -> String {
        var lines = [
            "钥匙串会话：\(keychain.label)",
            "Apple 认证：\(appleAuth.label)",
            "Mac 辅助服务：\(anisette.label)",
            "开发者服务：\(developerPortal.label)"
        ]
        if let extraNote, !extraNote.isEmpty {
            lines.append(extraNote)
        }
        return lines.joined(separator: "\n")
    }
}
