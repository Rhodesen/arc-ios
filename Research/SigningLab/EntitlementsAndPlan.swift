import Foundation

// MARK: - Team Tier & 4-State App ID Quota Model

enum TeamTier: String, Codable, Equatable {
    case free
    case paid
    case unknown

    var label: String {
        switch self {
        case .free: return "免费个人账户"
        case .paid: return "付费开发者账户"
        case .unknown: return "账户类型未知"
        }
    }

    static func detect(from team: Dict) -> TeamTier {
        if let memberships = team["memberships"] as? [Dict], !memberships.isEmpty {
            let names = memberships.compactMap { $0["name"] as? String }
            if names.count == 1 && names[0].lowercased().contains("free") {
                return .free
            }
            if names == ["Apple Developer Program"] || names == ["Apple Developer Enterprise Program"] {
                return .paid
            }
        }
        if let typeStr = (team["type"] as? String)?.lowercased() {
            if typeStr.contains("free") { return .free }
            if typeStr.contains("company") || typeStr.contains("organization") || typeStr.contains("enterprise") {
                return .paid
            }
        }
        return .unknown
    }
}

enum AppIDQuotaState: Equatable {
    case noNewRegistrationNeeded(reused: Int)
    case sufficient(needed: Int, available: Int)
    case exhausted(needed: Int, available: Int)
    case unknown(needed: Int, activeCount: Int, tier: TeamTier)

    var blocksRegistration: Bool {
        if case .exhausted = self { return true }
        return false
    }

    var summary: String {
        switch self {
        case .noNewRegistrationNeeded(let reused):
            return "无需新建 App ID（全部复用 \(reused) 个）"
        case .sufficient(let needed, let available):
            return "需新建 \(needed) 个 App ID，Apple 返回剩余额度 \(available)"
        case .exhausted(let needed, let available):
            return "App ID 额度不足：需新建 \(needed) 个，剩余 \(available)。已阻止写入。"
        case .unknown(let needed, let activeCount, let tier):
            if tier == .paid {
                return "付费团队未返回固定剩余额度（当前活跃 \(activeCount) 个），本次需新建 \(needed) 个"
            }
            return "Apple 未返回精确剩余额度（当前活跃 \(activeCount) 个，不代表剩余为 0），本次需新建 \(needed) 个；若超限 Apple 将拒绝（错误码 37）"
        }
    }
}

// MARK: - Structured Portal Errors & Telemetry Metrics

enum PortalStage: String, Equatable {
    case policy
    case providerInfo = "provider_info"
    case grandslam
    case anisette
    case apple
    case parse
    case timeout
    case cancelled
    case unknown

    var label: String {
        switch self {
        case .policy: return "参数或权限策略检查"
        case .providerInfo: return "Mac 辅助服务信息查询"
        case .grandslam: return "Apple GrandSlam 初始化"
        case .anisette: return "Mac 辅助服务获取认证头"
        case .apple: return "Apple 开发者服务请求"
        case .parse: return "响应解析"
        case .timeout: return "网络请求超时"
        case .cancelled: return "已取消"
        case .unknown: return "未知阶段"
        }
    }
}

struct PortalError: Error, Equatable {
    let op: String
    let stage: PortalStage
    let code: Int
    let readonly: Bool
    let httpCode: Int?
    let resultString: String?
    let userString: String?
    let validationMessages: [String]

    init(
        op: String,
        stage: PortalStage,
        code: Int,
        readonly: Bool,
        httpCode: Int? = nil,
        resultString: String? = nil,
        userString: String? = nil,
        validationMessages: [String] = []
    ) {
        self.op = op
        self.stage = stage
        self.code = code
        self.readonly = readonly
        self.httpCode = httpCode
        self.resultString = resultString
        self.userString = userString
        self.validationMessages = validationMessages
    }

    var isAuthExpired: Bool {
        code == 401 || code == -80046
    }

    var isCertificateQuota: Bool {
        op == "issue" && (code == 35 || code == 7460)
    }

    var isAppIDQuotaExhausted: Bool {
        op == "register" && code == 37
    }

    var isDeviceLimitReached: Bool {
        op == "enroll" && code == 5405
    }

    var isDeviceAlreadyRegistered: Bool {
        op == "enroll" && code == 35
    }

    var isUnknownWriteOutcome: Bool {
        !readonly && (stage == .timeout || (stage == .apple && code == 0))
    }

    var appleDetailSuffix: String {
        var parts = [String]()
        if let httpCode, httpCode != 0 {
            parts.append("HTTP \(httpCode)")
        }
        if let u = userString, !u.isEmpty {
            parts.append(u)
        } else if let r = resultString, !r.isEmpty {
            parts.append(r)
        }
        if !validationMessages.isEmpty {
            parts.append(validationMessages.joined(separator: "; "))
        }
        return parts.isEmpty ? "" : "\nApple 返回（已脱敏）：" + parts.joined(separator: " · ")
    }

    var userMessage: String {
        if stage == .cancelled {
            return "操作已取消。"
        }
        if isDeviceLimitReached {
            return "Apple 拒绝注册本机（错误码 5405：当前开发团队已达到可注册 iPhone/iPad 设备数量上限）。已停止后续写入，未注册 App ID，未撤销任何证书。请核对预检显示的团队设备数量，或更换未达设备上限的 Apple ID / 付费开发者团队。" + appleDetailSuffix
        }
        if isCertificateQuota {
            return "Apple 拒绝签发证书（证书额度已满，错误码 \(code)）。未撤销任何已有证书，请检查其他工具占用情况。" + appleDetailSuffix
        }
        if isAppIDQuotaExhausted {
            return "Apple 拒绝注册 App ID（7 天 10 个免费额度已用尽，错误码 37）。已停止写入，请移除部分扩展或等待旧 App ID 到期后重试。" + appleDetailSuffix
        }
        if isAuthExpired {
            return "\(stage.label)授权失效（\(code)），请返回首页重新验证 Apple 会话。" + appleDetailSuffix
        }
        if stage == .timeout {
            if readonly {
                return "只读查询 \(op) 超时（未修改账户），请检查网络后重试。"
            }
            return "写入操作 \(op) 超时，服务端状态未知。请重新预检以核对远端实际状态，不会自动重试。"
        }
        if stage == .providerInfo || stage == .anisette {
            let codeText = code == 0 ? "" : "（\(code)）"
            return "\(stage.label)失败\(codeText)。\(readonly ? "仅执行了只读操作，未修改账户。" : "已停止写入，请重新预检。")"
        }
        let codeText = code == 0 ? "" : "（\(code)）"
        if readonly {
            return "只读查询 \(op) 在「\(stage.label)」阶段未完成\(codeText)，未修改账户。请检查网络或重新验证会话后重试。" + appleDetailSuffix
        }
        return "写入操作 \(op) 在「\(stage.label)」阶段未确认\(codeText)。已停止后续写入，请重新预检核对服务端状态，不会自动重试。" + appleDetailSuffix
    }
}

struct PortalMetrics: Equatable {
    var anisetteCalls: Int = 0
    var anisetteCacheHits: Int = 0
    var appleCalls: Int = 0
}

struct SigningRunMetrics: Equatable {
    var portalDelta: PortalMetrics = PortalMetrics()
    var unpackMs: Int = 0
    var preflightMs: Int = 0
    var signMs: Int = 0
    var verifyMs: Int = 0
    var packMs: Int = 0
    var usedCachedMaterials: Bool = false
    var usedLocalCertProvider: Bool = false
}

// MARK: - Entitlements Semantic Analysis & App Groups Mapping

enum EntitlementCategory: String, Equatable {
    case basicIdentity
    case distributionMetadata
    case configurableFreeAndPaid
    case configurablePaidOnly
    case coreRequiredPaid
    case privateRestricted
    case unknown
}

enum EntitlementDisposition: String, Equatable {
    case preserved
    case rewritten
    case strippedSafeMetadata
    case provisionedViaPortal
    case degradedWithConsent
    case blocked
}

struct EntitlementFinding: Equatable {
    let componentBundleID: String
    let componentName: String
    let key: String
    let category: EntitlementCategory
    let disposition: EntitlementDisposition
    let reason: String
    let detailValue: String?
}

struct AppGroupMapping: Equatable {
    let original: String
    let mapped: String
    let usedByComponents: [String]
}

struct CapabilityLifecycleStatus: Equatable {
    let componentBundleID: String
    let key: String
    let requestedByIPA: Bool
    let portalRequested: Bool
    let grantedInProfile: Bool
    let signedIntoMachO: Bool
    let runtimeVerification: String // Always "UNVERIFIED (P06 真机安装后验证)" in P05
}

struct ComponentEntitlementPlan {
    let componentBundleID: String
    let componentName: String
    let isMainApp: Bool
    let originalRaw: Dict
    let requestedAppGroups: [String]
    let mappedAppGroups: [String]
    let portalFeatureKeys: [String]
    let findings: [EntitlementFinding]
}

struct EntitlementReport {
    let componentPlans: [ComponentEntitlementPlan]
    let appGroupMappings: [AppGroupMapping]
    let findings: [EntitlementFinding]

    var blockers: [EntitlementFinding] {
        findings.filter { $0.disposition == .blocked }
    }

    var degradations: [EntitlementFinding] {
        findings.filter { $0.disposition == .degradedWithConsent }
    }

    var hasBlockers: Bool { !blockers.isEmpty }
    var requiresDegradationConsent: Bool { !degradations.isEmpty }

    var summaryLines: [String] {
        var lines = [String]()
        if !appGroupMappings.isEmpty {
            lines.append("App Groups：保留 \(appGroupMappings.count) 个独立共享组（按原组映射，不合并）：")
            for m in appGroupMappings {
                lines.append("  • \(m.original) → \(m.mapped)")
            }
        }
        let stripped = findings.filter { $0.disposition == .strippedSafeMetadata }
        if !stripped.isEmpty {
            let keys = Array(Set(stripped.map { $0.key })).sorted().joined(separator: ", ")
            lines.append("分发元数据自动清理：\(keys)（开发自签不需要）")
        }
        if !degradations.isEmpty {
            lines.append("以下可选权限需降级（当前账户可能无法签发，需确认）：")
            for d in degradations {
                lines.append("  • [\(d.componentBundleID)] \(d.key)：\(d.reason)")
            }
        }
        if !blockers.isEmpty {
            lines.append("以下权限触发安全拦截（无法自动降级或受限）：")
            for b in blockers {
                lines.append("  • [\(b.componentBundleID)] \(b.key)：\(b.reason)")
            }
        }
        if lines.isEmpty {
            lines.append("权限检查通过：仅包含标准基础身份权限。")
        }
        return lines
    }
}

enum EntitlementEngine {
    static let basicIdentityKeys: Set<String> = [
        "application-identifier",
        "com.apple.developer.team-identifier",
        "get-task-allow",
        "keychain-access-groups"
    ]

    static let safeDistributionMetadataKeys: Set<String> = [
        "beta-reports-active",
        "com.apple.developer.playable-content"
    ]

    // Capabilities that can be requested on free/paid teams (note SideStore #1616:
    // increased-memory-limit / extended-virtual-addressing are not guaranteed to be granted
    // by Apple on free accounts and must be verified against the downloaded profile).
    static let freeAndPaidCapabilities: [String: String] = [
        "com.apple.security.application-groups": "APG3427HIY",
        "com.apple.developer.kernel.increased-memory-limit": "",
        "com.apple.developer.kernel.extended-virtual-addressing": ""
    ]

    // Optional paid capabilities: on paid accounts we request/preserve if profile grants;
    // on free/unknown accounts we surface an explicit consent-gated degradation warning.
    static let optionalPaidCapabilities: [String: (feature: String, impact: String)] = [
        "aps-environment": ("push", "远程推送通知（APNs）将不可用"),
        "com.apple.developer.associated-domains": ("associatedDomains", "Universal Links / 关联域名将不可用"),
        "com.apple.developer.icloud-container-identifiers": ("IAD53UNK2F", "iCloud 容器同步将不可用"),
        "com.apple.developer.icloud-services": ("IAD53UNK2F", "iCloud 服务将不可用"),
        "com.apple.developer.icloud-container-environment": ("IAD53UNK2F", "iCloud 环境配置将移除"),
        "com.apple.developer.ubiquity-kvstore-identifier": ("IAD53UNK2F", "iCloud Key-Value 同步将不可用"),
        "com.apple.developer.ubiquity-container-identifiers": ("IAD53UNK2F", "iCloud 文档同步将不可用"),
        "com.apple.developer.siri": ("siri", "Siri 集成将不可用"),
        "com.apple.developer.in-app-payments": ("applePay", "Apple Pay 将不可用"),
        "com.apple.developer.networking.wifi-info": ("accessWiFiInformation", "读取当前 Wi-Fi SSID/BSSID 将不可用"),
        "com.apple.developer.nfc.readersession.formats": ("nfc", "NFC 标签读写将不可用"),
        "com.apple.developer.authentication-services.autofill-credential-provider": ("autoFillCredentialProvider", "系统密码自动填充将不可用"),
        "com.apple.developer.default-data-protection": ("dataProtection", "自定义数据保护等级将回退系统默认"),
        "com.apple.developer.game-center": ("gameCenter", "Game Center 将不可用"),
        "com.apple.developer.ClassKit-environment": ("classKit", "ClassKit 将不可用"),
        "com.apple.developer.networking.multipath": ("multipath", "Multipath TCP 将不可用"),
        "com.apple.developer.networking.HotspotConfiguration": ("hotspot", "Wi-Fi 热点配置将不可用"),
        "com.apple.external-accessory.wireless-configuration": ("wirelessAccessoryConfiguration", "无线外设配置将不可用"),
        "com.apple.developer.applesignin": ("", "Sign in with Apple 可能不可用"),
        "com.apple.developer.healthkit": ("", "HealthKit 健康数据访问将不可用"),
        "com.apple.developer.healthkit.access": ("", "HealthKit 健康数据访问将不可用"),
        "com.apple.developer.homekit": ("", "HomeKit 智能家居访问将不可用"),
        "com.apple.developer.user-fonts": ("", "自定义系统字体将不可用"),
        "com.apple.developer.group-session": ("", "SharePlay 群组会话将不可用"),
        "com.apple.developer.sustained-execution": ("", "持续后台计算权限将不可用"),
        "com.apple.developer.push-to-talk": ("", "Push to Talk 通道将不可用"),
        "inter-app-audio": ("", "Inter-App Audio 将不可用"),
        "com.apple.developer.coremedia.hls.low-latency": ("", "低延迟 HLS 权限将移除"),
        "com.apple.developer.journal.allow": ("", "Journal Suggestions 权限将移除"),
        "com.apple.developer.nfc.hce": ("", "NFC HCE 权限将移除"),
        "com.apple.developer.nfc.hce.iso7816.select-identifier-prefixes": ("", "NFC HCE 权限将移除"),
        "com.apple.developer.nfc.hce.default-contactless-app": ("", "NFC HCE 权限将移除"),
        "com.apple.developer.payment-pass-provisioning": ("", "Wallet 卡片下发将不可用"),
        "com.apple.developer.associated-domains.mdm-managed": ("", "MDM 关联域名将移除"),
        "com.apple.developer.communication-notifications": ("", "通信通知样式将降级"),
        "com.apple.developer.usernotifications.time-sensitive": ("", "时效性通知将降级为普通通知"),
        "com.apple.developer.usernotifications.filtering": ("", "通知过滤扩展能力将降级"),
        "com.apple.developer.device-information.user-assigned-device-name": ("", "读取自定义设备名将降级")
    ]

    // Core functional capabilities that require paid enrollment (or specialized entitlement approval).
    // On free accounts these CANNOT be silently stripped without breaking core functionality.
    static let corePaidCapabilities: [String: String] = [
        "com.apple.developer.networking.vpn.api": "VPN 核心能力，免费 Apple ID 无法签发；若为 VPN/代理类应用，移除该权限将导致核心功能失效",
        "com.apple.developer.networking.networkextension": "NetworkExtension 核心能力，免费 Apple ID 无法签发",
        "com.apple.developer.family-controls": "Family Controls（屏幕使用时间）核心权限，需付费开发者审核",
        "com.apple.developer.driverkit": "DriverKit 系统驱动权限，需专项审批",
        "com.apple.developer.endpoint-security.client": "Endpoint Security 权限，需专项审批",
        "com.apple.developer.carplay-audio": "CarPlay 专项权限，需付费账户审核",
        "com.apple.developer.carplay-maps": "CarPlay 导航权限，需付费账户审核"
    ]

    static func isPrivateOrRestricted(_ key: String) -> Bool {
        key.hasPrefix("com.apple.private.")
            || key.hasPrefix("com.apple.springboard.")
            || key.hasPrefix("com.apple.security.exception.")
            || key.hasPrefix("com.apple.rootless.")
            || [
                "platform-application",
                "task_for_pid-allow",
                "dynamic-codesigning",
                "seatbelt-profiles",
                "com.apple.system-task-ports",
                "com.apple.developer.kernel.increased-debugging-memory-limit"
            ].contains(key)
    }

    static func mapAppGroup(team: String, rootBundleID: String, originalGroup: String) -> String {
        let appPart = shortHash(team + "|" + rootBundleID)
        let grpPart = shortHash(originalGroup)
        return "group.org.arca.a\(appPart).\(grpPart)"
    }

    static func analyze(
        components: [(bundleID: String, name: String, isMain: Bool, entitlements: Dict)],
        team: String,
        tier: TeamTier,
        rootBundleID: String
    ) -> EntitlementReport {
        var groupUsers = [String: [String]]()
        var groupOrder = [String]()
        var compPlans = [ComponentEntitlementPlan]()
        var allFindings = [EntitlementFinding]()

        for comp in components {
            var compFindings = [EntitlementFinding]()
            var rawGroups = [String]()
            var mappedGroups = [String]()
            var features = Set<String>()

            for key in comp.entitlements.keys.sorted() {
                let value = comp.entitlements[key]
                if basicIdentityKeys.contains(key) {
                    if key == "keychain-access-groups", let list = value as? [String], list.count > 1 {
                        compFindings.append(EntitlementFinding(
                            componentBundleID: comp.bundleID,
                            componentName: comp.name,
                            key: key,
                            category: .basicIdentity,
                            disposition: .rewritten,
                            reason: "多组钥匙串访问组将按当前签名团队前缀重映射，并受描述文件授权约束",
                            detailValue: list.joined(separator: ", ")
                        ))
                    }
                    continue
                }

                if safeDistributionMetadataKeys.contains(key) {
                    compFindings.append(EntitlementFinding(
                        componentBundleID: comp.bundleID,
                        componentName: comp.name,
                        key: key,
                        category: .distributionMetadata,
                        disposition: .strippedSafeMetadata,
                        reason: "TestFlight/App Store 分发元数据，开发自签不需要",
                        detailValue: nil
                    ))
                    continue
                }

                if key == "com.apple.security.application-groups" {
                    let list = (value as? [String] ?? []).filter { !$0.isEmpty }
                    if list.isEmpty {
                        continue
                    }
                    var seen = Set<String>()
                    for orig in list where seen.insert(orig).inserted {
                        rawGroups.append(orig)
                        let mapped = mapAppGroup(team: team, rootBundleID: rootBundleID, originalGroup: orig)
                        mappedGroups.append(mapped)
                        if groupUsers[orig] == nil {
                            groupOrder.append(orig)
                            groupUsers[orig] = []
                        }
                        groupUsers[orig]?.append(comp.bundleID)
                    }
                    features.insert("APG3427HIY")
                    compFindings.append(EntitlementFinding(
                        componentBundleID: comp.bundleID,
                        componentName: comp.name,
                        key: key,
                        category: .configurableFreeAndPaid,
                        disposition: .provisionedViaPortal,
                        reason: "将在用户确认后为 App ID 启用 App Groups 并按原共享组一一映射（不合并）",
                        detailValue: rawGroups.joined(separator: ", ")
                    ))
                    continue
                }

                if key == "com.apple.developer.kernel.increased-memory-limit"
                    || key == "com.apple.developer.kernel.extended-virtual-addressing" {
                    let isFreeOrUnknown = (tier != .paid)
                    compFindings.append(EntitlementFinding(
                        componentBundleID: comp.bundleID,
                        componentName: comp.name,
                        key: key,
                        category: .configurableFreeAndPaid,
                        disposition: isFreeOrUnknown ? .degradedWithConsent : .preserved,
                        reason: isFreeOrUnknown
                            ? "高内存/扩展虚拟地址权限：仅在 Apple 下发的描述文件实际授权时才会签入；免费账户通常不授予该权限，若未获授权将自动省略（参见 SideStore #1616；真机运行时生效需在 P06 验证）"
                            : "高内存/扩展虚拟地址权限：将校验 Apple 描述文件实际授权后再签入（真机运行时生效需在 P06 验证）",
                        detailValue: nil
                    ))
                    continue
                }

                if isPrivateOrRestricted(key) {
                    compFindings.append(EntitlementFinding(
                        componentBundleID: comp.bundleID,
                        componentName: comp.name,
                        key: key,
                        category: .privateRestricted,
                        disposition: .blocked,
                        reason: "Apple 私有或系统受限权限，普通开发者证书无法签发，已安全拦截",
                        detailValue: nil
                    ))
                    continue
                }

                if let coreReason = corePaidCapabilities[key] {
                    if tier == .paid {
                        compFindings.append(EntitlementFinding(
                            componentBundleID: comp.bundleID,
                            componentName: comp.name,
                            key: key,
                            category: .coreRequiredPaid,
                            disposition: .preserved,
                            reason: "核心高级能力：将校验 Apple 付费描述文件是否实际授权该权限",
                            detailValue: nil
                        ))
                    } else {
                        compFindings.append(EntitlementFinding(
                            componentBundleID: comp.bundleID,
                            componentName: comp.name,
                            key: key,
                            category: .coreRequiredPaid,
                            disposition: .blocked,
                            reason: coreReason,
                            detailValue: nil
                        ))
                    }
                    continue
                }

                if let opt = optionalPaidCapabilities[key] {
                    if tier == .paid {
                        if !opt.feature.isEmpty { features.insert(opt.feature) }
                        compFindings.append(EntitlementFinding(
                            componentBundleID: comp.bundleID,
                            componentName: comp.name,
                            key: key,
                            category: .configurablePaidOnly,
                            disposition: .preserved,
                            reason: "付费能力：若描述文件已授权则保留；若未授权将拒绝强行签入",
                            detailValue: nil
                        ))
                    } else {
                        compFindings.append(EntitlementFinding(
                            componentBundleID: comp.bundleID,
                            componentName: comp.name,
                            key: key,
                            category: .configurablePaidOnly,
                            disposition: .degradedWithConsent,
                            reason: "免费/未知团队通常不支持该能力；确认降级后将移除该权限（影响：\(opt.impact)）",
                            detailValue: nil
                        ))
                    }
                    continue
                }

                // Conservative default for unknown entitlements: block with exact diagnostics
                compFindings.append(EntitlementFinding(
                    componentBundleID: comp.bundleID,
                    componentName: comp.name,
                    key: key,
                    category: .unknown,
                    disposition: .blocked,
                    reason: "未识别的权限键（保守拦截，避免静默破坏核心功能或强行签入未授权权限）",
                    detailValue: nil
                ))
            }

            allFindings.append(contentsOf: compFindings)
            compPlans.append(ComponentEntitlementPlan(
                componentBundleID: comp.bundleID,
                componentName: comp.name,
                isMainApp: comp.isMain,
                originalRaw: comp.entitlements,
                requestedAppGroups: rawGroups,
                mappedAppGroups: mappedGroups,
                portalFeatureKeys: Array(features).sorted(),
                findings: compFindings
            ))
        }

        let mappings = groupOrder.map { orig in
            AppGroupMapping(
                original: orig,
                mapped: mapAppGroup(team: team, rootBundleID: rootBundleID, originalGroup: orig),
                usedByComponents: groupUsers[orig] ?? []
            )
        }

        return EntitlementReport(
            componentPlans: compPlans,
            appGroupMappings: mappings,
            findings: allFindings
        )
    }

    // MARK: - Semantic Profile Authorization (No Naive Dictionary Intersection)

    static func stringMatchesWildcard(value: String, pattern: String) -> Bool {
        if pattern == "*" || pattern == value { return true }
        if pattern.hasSuffix(".*") {
            let prefix = String(pattern.dropLast(1)) // keeps trailing "."
            return value.hasPrefix(prefix)
        }
        if pattern.hasSuffix("*") {
            let prefix = String(pattern.dropLast(1))
            return value.hasPrefix(prefix)
        }
        if pattern.hasPrefix("*.") {
            let suffix = String(pattern.dropFirst(1))
            return value.hasSuffix(suffix)
        }
        return false
    }

    static func valueAuthorized(requested: Any, granted: Any) -> Bool {
        if let reqBool = requested as? Bool, let grBool = granted as? Bool {
            return reqBool == grBool || (!reqBool && grBool)
        }
        if let reqStr = requested as? String, let grStr = granted as? String {
            return stringMatchesWildcard(value: reqStr, pattern: grStr)
        }
        if let reqStr = requested as? String, let grArr = granted as? [String] {
            return grArr.contains { stringMatchesWildcard(value: reqStr, pattern: $0) }
        }
        if let reqArr = requested as? [String], let grArr = granted as? [String] {
            return reqArr.allSatisfy { item in
                grArr.contains { pattern in stringMatchesWildcard(value: item, pattern: pattern) }
            }
        }
        if let reqArr = requested as? [String], let grStr = granted as? String {
            return reqArr.allSatisfy { stringMatchesWildcard(value: $0, pattern: grStr) }
        }
        if let reqDict = requested as? Dict, let grDict = granted as? Dict {
            return reqDict.allSatisfy { k, v in
                guard let gv = grDict[k] else { return false }
                return valueAuthorized(requested: v, granted: gv)
            }
        }
        return false
    }

    /// Rewrites keychain-access-groups to the new Team/AppIdentifierPrefix while preserving relative suffixes.
    static func rewriteKeychainGroups(
        original: [String]?,
        originalAppID: String?,
        newAppID: String,
        newPrefix: String,
        profileGrantedGroups: [String]
    ) throws -> [String] {
        guard let original, !original.isEmpty else {
            return [newAppID]
        }
        let oldPrefix: String?
        if let origApp = originalAppID, let dot = origApp.firstIndex(of: ".") {
            oldPrefix = String(origApp[..<dot])
        } else {
            oldPrefix = nil
        }
        var mapped = [String]()
        var seen = Set<String>()
        for entry in original {
            let rewritten: String
            if let origApp = originalAppID, entry == origApp {
                rewritten = newAppID
            } else if let oldP = oldPrefix, entry.hasPrefix(oldP + ".") {
                let suffix = String(entry.dropFirst(oldP.count + 1))
                rewritten = newPrefix + "." + suffix
            } else if entry.hasPrefix("$(AppIdentifierPrefix)") {
                let suffix = String(entry.dropFirst("$(AppIdentifierPrefix)".count))
                rewritten = newPrefix + "." + suffix
            } else {
                rewritten = newAppID
            }
            if seen.insert(rewritten).inserted {
                mapped.append(rewritten)
            }
        }
        if !mapped.contains(newAppID) {
            mapped.insert(newAppID, at: 0)
        }
        guard valueAuthorized(requested: mapped, granted: profileGrantedGroups) else {
            throw Issue("钥匙串访问组未获得描述文件授权：\(mapped.joined(separator: ", "))")
        }
        return mapped
    }

    /// Validates a signed provisioning profile and builds the exact Mach-O entitlements dictionary.
    /// Guarantees NOTHING unauthorized by Apple's signed provisioning profile is ever signed into Mach-O.
    static func buildSignedEntitlements(
        profileDict: Dict,
        team: String,
        device: String?,
        mappedBundleID: String,
        cert: Data,
        componentPlan: ComponentEntitlementPlan?,
        allowDegradations: Bool,
        now: Date = Date()
    ) throws -> (entitlements: Dict, lifecycle: [CapabilityLifecycleStatus]) {
        guard let expiry = profileDict["ExpirationDate"] as? Date, expiry > now,
              let created = profileDict["CreationDate"] as? Date, created <= now,
              (profileDict["TeamIdentifier"] as? [String])?.contains(team) == true,
              (profileDict["DeveloperCertificates"] as? [Data])?.contains(cert) == true,
              let profEnt = profileDict["Entitlements"] as? Dict,
              let appID = profEnt["application-identifier"] as? String,
              let prefix = (profileDict["ApplicationIdentifierPrefix"] as? [String])?.first,
              appID == prefix + "." + mappedBundleID,
              profEnt["com.apple.developer.team-identifier"] as? String == team else {
            throw Issue("描述文件的证书、团队、Bundle ID 或有效期与签名计划不匹配")
        }

        // Check device authorization rules:
        // - Development / Ad-Hoc profiles list ProvisionedDevices -> must include target device (when device provided).
        // - Enterprise/ProvisionAllDevices profiles set ProvisionsAllDevices == true -> valid without device list.
        let provisionsAll = (profileDict["ProvisionsAllDevices"] as? Bool) == true
        if !provisionsAll {
            guard let devices = profileDict["ProvisionedDevices"] as? [String], !devices.isEmpty else {
                throw Issue("描述文件未包含授权设备列表")
            }
            if let device, !device.isEmpty {
                guard devices.contains(where: { $0.caseInsensitiveCompare(device) == .orderedSame }) else {
                    throw Issue("描述文件未包含本机 UDID")
                }
            }
        }

        let isDevelopment = (profEnt["get-task-allow"] as? Bool) == true
        guard let grantedKeychain = profEnt["keychain-access-groups"] as? [String],
              valueAuthorized(requested: appID, granted: grantedKeychain) else {
            throw Issue("描述文件未授权基础钥匙串访问组")
        }

        let originalAppID = componentPlan?.originalRaw["application-identifier"] as? String
        let originalKC = componentPlan?.originalRaw["keychain-access-groups"] as? [String]
        let keychainGroups = try rewriteKeychainGroups(
            original: originalKC,
            originalAppID: originalAppID,
            newAppID: appID,
            newPrefix: prefix,
            profileGrantedGroups: grantedKeychain
        )

        var output: Dict = [
            "application-identifier": appID,
            "com.apple.developer.team-identifier": team,
            "keychain-access-groups": keychainGroups,
            "get-task-allow": isDevelopment
        ]

        var lifecycle = [CapabilityLifecycleStatus]()

        guard let plan = componentPlan else {
            return (output, lifecycle)
        }

        // 1. App Groups: must be authorized by the signed provisioning profile
        if !plan.mappedAppGroups.isEmpty {
            guard let grantedGroups = profEnt["com.apple.security.application-groups"],
                  valueAuthorized(requested: plan.mappedAppGroups, granted: grantedGroups) else {
                throw Issue("描述文件未授权所需的 App Groups：\(plan.mappedAppGroups.joined(separator: ", "))")
            }
            output["com.apple.security.application-groups"] = plan.mappedAppGroups
        }

        // 2. Evaluate all other requested capabilities against Apple's signed profile
        for finding in plan.findings {
            let key = finding.key
            switch finding.disposition {
            case .blocked:
                throw Issue("权限 [\(key)]（位于 \(finding.componentBundleID)）被安全拦截：\(finding.reason)")

            case .strippedSafeMetadata, .rewritten, .provisionedViaPortal:
                continue

            case .degradedWithConsent:
                // Special 5-stage tracking for increased-memory-limit / extended-virtual-addressing
                if key == "com.apple.developer.kernel.increased-memory-limit"
                    || key == "com.apple.developer.kernel.extended-virtual-addressing" {
                    let reqVal = plan.originalRaw[key] ?? true
                    let granted = profEnt[key].map { valueAuthorized(requested: reqVal, granted: $0) } ?? false
                    if granted {
                        output[key] = reqVal
                    } else if !allowDegradations {
                        throw Issue("描述文件未授权 \(key)（位于 \(finding.componentBundleID)），需要用户明确确认降级。")
                    }
                    lifecycle.append(CapabilityLifecycleStatus(
                        componentBundleID: finding.componentBundleID,
                        key: key,
                        requestedByIPA: true,
                        portalRequested: false,
                        grantedInProfile: granted,
                        signedIntoMachO: granted,
                        runtimeVerification: "UNVERIFIED (P06 真机安装后验证)"
                    ))
                    continue
                }
                guard allowDegradations else {
                    throw Issue("权限 [\(key)]（位于 \(finding.componentBundleID)）需要用户确认降级后才能移除。")
                }
                // Explicitly omitted because user consented to degradation and profile does not grant it.

            case .preserved:
                guard let reqVal = plan.originalRaw[key] else { continue }
                let granted = profEnt[key].map { valueAuthorized(requested: reqVal, granted: $0) } ?? false
                if key == "com.apple.developer.kernel.increased-memory-limit"
                    || key == "com.apple.developer.kernel.extended-virtual-addressing" {
                    if granted {
                        output[key] = reqVal
                    } else if !allowDegradations {
                        throw Issue("描述文件未实际授权 \(key)（位于 \(finding.componentBundleID)），已拒绝强行签入。")
                    }
                    lifecycle.append(CapabilityLifecycleStatus(
                        componentBundleID: finding.componentBundleID,
                        key: key,
                        requestedByIPA: true,
                        portalRequested: false,
                        grantedInProfile: granted,
                        signedIntoMachO: granted,
                        runtimeVerification: "UNVERIFIED (P06 真机安装后验证)"
                    ))
                } else {
                    guard granted else {
                        throw Issue("描述文件未实际授权权限 [\(key)]（位于 \(finding.componentBundleID)），严禁强行签入未授权权限。")
                    }
                    output[key] = reqVal
                }
            }
        }

        return (output, lifecycle)
    }
}

// MARK: - Immutable Signing Plan & Double-Submit Guard

enum MaterialProviderKind: String, Equatable {
    case appleAccount
    case localCertificate
    case cachedMaterial
}

struct SigningPlan {
    let id: UUID
    let createdAt: Date
    let expiresAt: Date
    let providerKind: MaterialProviderKind
    let accountFingerprint: String
    let team: String
    let teamTier: TeamTier
    let device: String
    let deviceSource: DeviceResolutionSource
    let ipaSHA256: String
    let rootBundleID: String
    let appDisplayName: String
    let plans: [TargetID]
    let keptExtensions: [ExtensionDescriptor]
    let removedExtensions: [ExtensionDescriptor]
    let entitlementReport: EntitlementReport
    let allowDegradations: Bool
    let identity: Identity?
    let needsDevice: Bool
    let registeredDeviceCount: Int
    let registeredDeviceSummary: String
    let quotaState: AppIDQuotaState
    let cachedProfiles: [String: Data]
    let existingGroupsByIdentifier: [String: String] // mappedGroupID -> Apple applicationGroupId
    let certCount: Int
    let registeredIDCount: Int
    let availableQuantity: Int?
    let earliestExpiry: Date?

    var isExpired: Bool { Date() > expiresAt }

    var missingAppIDCount: Int { plans.filter { $0.existing == nil }.count }
    var missingGroupCount: Int {
        entitlementReport.appGroupMappings.filter { existingGroupsByIdentifier[$0.mapped] == nil }.count
    }

    var canProceed: Bool {
        !entitlementReport.hasBlockers
            && !quotaState.blocksRegistration
            && (!entitlementReport.requiresDegradationConsent || allowDegradations)
            && !isExpired
    }

    var fingerprint: String {
        var parts = [
            providerKind.rawValue,
            accountFingerprint,
            team,
            teamTier.rawValue,
            device.lowercased(),
            ipaSHA256,
            rootBundleID,
            allowDegradations ? "deg1" : "deg0",
            needsDevice ? "dev1" : "dev0"
        ]
        parts.append(contentsOf: plans.map { "\($0.original)->\($0.mapped):\($0.existing ?? "new")" })
        parts.append(contentsOf: removedExtensions.map { "rm:\($0.folderName)" })
        parts.append(contentsOf: entitlementReport.appGroupMappings.map { "grp:\($0.original)->\($0.mapped)" })
        if let cert = identity?.cert {
            parts.append("cert:" + shortHash(cert.base64EncodedString()))
        }
        return shortHash(parts.joined(separator: "|"))
    }

    var summary: String {
        var lines = [String]()
        lines.append("应用：\(appDisplayName)（\(rootBundleID)）")
        lines.append("团队：\(team) · \(teamTier.label)")
        lines.append("本机：\(deviceSource.label)")
        lines.append("证书：已有 \(certCount) 张，\(identity == nil ? "需申请 1 张（不撤销已有证书）" : "复用匹配私钥的本地证书")")
        lines.append("App IDs：已注册 \(registeredIDCount)，\(quotaState.summary)")
        if !entitlementReport.appGroupMappings.isEmpty {
            let newG = missingGroupCount
            lines.append("App Groups：共 \(entitlementReport.appGroupMappings.count) 组（新建 \(newG)，复用 \(entitlementReport.appGroupMappings.count - newG)）")
        }
        if needsDevice {
            let warn = (teamTier == .free && registeredDeviceCount > 0)
                ? "（若已达免费设备上限 Apple 将返回 5405 拒绝，且会先于申请证书拦截以防浪费额度）"
                : ""
            lines.append("设备：本机未在团队列表（\(registeredDeviceSummary)），本次需注册本机\(warn)")
        } else {
            lines.append("设备：本机已注册（\(registeredDeviceSummary)），直接复用")
        }
        let profileFetchCount = plans.count - cachedProfiles.count
        lines.append("描述文件：复用 \(cachedProfiles.count) 份，需获取 \(profileFetchCount) 份")
        if !removedExtensions.isEmpty {
            lines.append("将移除扩展（\(removedExtensions.count) 个）：" + removedExtensions.map { "\($0.displayName)[\($0.typeLabel)]" }.joined(separator: "、"))
        }
        lines.append(contentsOf: entitlementReport.summaryLines)
        return lines.joined(separator: "\n")
    }
}

final class SubmissionGuard {
    private let lock = NSLock()
    private var activePlanID: UUID?
    private var completedPlanIDs = Set<UUID>()

    func acquire(_ planID: UUID) throws {
        lock.lock()
        defer { lock.unlock() }
        if activePlanID == planID {
            throw Issue("该签名计划正在执行中，已防止重复提交。")
        }
        if completedPlanIDs.contains(planID) {
            throw Issue("该签名计划已执行完成，请勿重复提交。")
        }
        activePlanID = planID
    }

    func release(_ planID: UUID, completed: Bool) {
        lock.lock()
        defer { lock.unlock() }
        if activePlanID == planID {
            activePlanID = nil
        }
        if completed {
            completedPlanIDs.insert(planID)
        }
    }
}

// MARK: - SignedAppBundle Output (Ready for On-Demand Export & Future P06 Install)

struct SignedComponentSummary: Equatable {
    let originalBundleID: String
    let mappedBundleID: String
    let isMainApp: Bool
    let signedEntitlementKeys: [String]
}

struct IntegritySummary: Equatable {
    let verifiedMachOCount: Int
    let verifiedComponentCount: Int
    let usedNativePageHash: Bool
    let verifiedAt: Date
}

final class SignedAppBundle {
    let planID: UUID
    let planFingerprint: String
    let workDir: URL
    let payloadRoot: URL
    let signedAppURL: URL
    let teamID: String
    let mappedRootBundleID: String
    let components: [SignedComponentSummary]
    let capabilityStatuses: [CapabilityLifecycleStatus]
    let profileEarliestExpiry: Date?
    let integrity: IntegritySummary
    let metrics: SigningRunMetrics
    let createdAt: Date
    private(set) var exportedIPAURL: URL?

    init(
        planID: UUID,
        planFingerprint: String,
        workDir: URL,
        payloadRoot: URL,
        signedAppURL: URL,
        teamID: String,
        mappedRootBundleID: String,
        components: [SignedComponentSummary],
        capabilityStatuses: [CapabilityLifecycleStatus],
        profileEarliestExpiry: Date?,
        integrity: IntegritySummary,
        metrics: SigningRunMetrics,
        createdAt: Date = Date()
    ) {
        self.planID = planID
        self.planFingerprint = planFingerprint
        self.workDir = workDir
        self.payloadRoot = payloadRoot
        self.signedAppURL = signedAppURL
        self.teamID = teamID
        self.mappedRootBundleID = mappedRootBundleID
        self.components = components
        self.capabilityStatuses = capabilityStatuses
        self.profileEarliestExpiry = profileEarliestExpiry
        self.integrity = integrity
        self.metrics = metrics
        self.createdAt = createdAt
    }

    func exportIPA(compressionLevel: Int32 = 1) throws -> URL {
        if let existing = exportedIPAURL, fm.fileExists(atPath: existing.path) {
            return existing
        }
        let ipaURL = try packVerifiedIPA(payloadRoot: payloadRoot, workDir: workDir, level: compressionLevel)
        exportedIPAURL = ipaURL
        return ipaURL
    }

    func cleanup() {
        _ = try? fm.removeItem(at: workDir)
    }
}

// MARK: - SigningMaterialProvider Boundary (Decoupled from UIKit / Apple ID / VPN / Anisette)

struct ResolvedSigningMaterials {
    let identity: Identity
    let profiles: [Data]
    let usedCache: Bool
}

protocol SigningMaterialProvider {
    var kind: MaterialProviderKind { get }
    func preparePlan(
        package: Package,
        device: ResolvedDevice,
        allowDegradations: Bool
    ) throws -> SigningPlan
    func fulfill(plan: SigningPlan) throws -> ResolvedSigningMaterials
}

/// Offline local certificate + provisioning profile provider.
/// Requires ZERO Apple ID, ZERO VPN, ZERO Anisette, ZERO network access.
struct LocalCertificateProvider: SigningMaterialProvider {
    let kind: MaterialProviderKind = .localCertificate
    let team: String
    let teamTier: TeamTier
    let identity: Identity
    let profilesByOriginalBundleID: [String: Data]
    let mappedBundleIDs: [String: String]? // Optional explicit mapping; defaults to original bundle ID
    let profileParser: (Data) throws -> Dict

    init(
        team: String,
        teamTier: TeamTier = .paid,
        identity: Identity,
        profilesByOriginalBundleID: [String: Data],
        mappedBundleIDs: [String: String]? = nil,
        profileParser: @escaping (Data) throws -> Dict = profile
    ) {
        self.team = team
        self.teamTier = teamTier
        self.identity = identity
        self.profilesByOriginalBundleID = profilesByOriginalBundleID
        self.mappedBundleIDs = mappedBundleIDs
        self.profileParser = profileParser
    }

    func preparePlan(
        package: Package,
        device: ResolvedDevice,
        allowDegradations: Bool
    ) throws -> SigningPlan {
        try check(validLeaf(identity.key, identity.cert), "本地证书与私钥不匹配或已过期")
        let rootID = package.parts[0].id
        var targets = [TargetID]()
        var cachedProfiles = [String: Data]()
        var earliest: Date?

        for part in package.parts {
            let mapped = mappedBundleIDs?[part.id] ?? part.id
            guard let profData = profilesByOriginalBundleID[part.id] else {
                throw Issue("本地签名缺少 \(part.id) 对应的描述文件")
            }
            let profDict = try profileParser(profData)
            if let exp = profDict["ExpirationDate"] as? Date {
                earliest = earliest.map { min($0, exp) } ?? exp
            }
            targets.append(TargetID(original: part.id, mapped: mapped, existing: "local"))
            cachedProfiles[mapped] = profData
        }

        let report = try package.analyzeEntitlements(team: team, tier: teamTier)
        return SigningPlan(
            id: UUID(),
            createdAt: Date(),
            expiresAt: Date().addingTimeInterval(600),
            providerKind: .localCertificate,
            accountFingerprint: "local-cert",
            team: team,
            teamTier: teamTier,
            device: device.udid,
            deviceSource: device.source,
            ipaSHA256: package.ipaSHA256,
            rootBundleID: rootID,
            appDisplayName: package.displayName,
            plans: targets,
            keptExtensions: package.keptExtensions,
            removedExtensions: package.removedExtensions,
            entitlementReport: report,
            allowDegradations: allowDegradations,
            identity: identity,
            needsDevice: false,
            registeredDeviceCount: 0,
            registeredDeviceSummary: "本地离线描述文件授权",
            quotaState: .noNewRegistrationNeeded(reused: targets.count),
            cachedProfiles: cachedProfiles,
            existingGroupsByIdentifier: [:],
            certCount: 1,
            registeredIDCount: targets.count,
            availableQuantity: nil,
            earliestExpiry: earliest
        )
    }

    func fulfill(plan: SigningPlan) throws -> ResolvedSigningMaterials {
        try check(plan.canProceed, "本地签名计划未满足可执行条件（可能存在拦截权限或未确认降级）")
        var profiles = [Data]()
        for target in plan.plans {
            guard let data = plan.cachedProfiles[target.mapped] else {
                throw Issue("本地签名缺少 \(target.mapped) 的描述文件")
            }
            profiles.append(data)
        }
        return ResolvedSigningMaterials(identity: identity, profiles: profiles, usedCache: true)
    }
}
