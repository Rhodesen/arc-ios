import Foundation
import UIKit

/// Strict separation between Live (honest empty/real service) mode and isolated Debug Preview mode.
enum ArcaDataMode: String, Sendable {
    case live
    case debugPreview

    var displayLabel: String {
        switch self {
        case .live: return "正式模式"
        case .debugPreview: return "界面预览模式"
        }
    }
}

/// Feature flags controlling staged rollout of future product areas.
struct ArcaFeatureFlags: Sendable {
    var showSpacesTab: Bool = true
    var enableDebugPreviewToggle: Bool = true
}

enum ArcaAppearancePreference: Int, CaseIterable, Sendable {
    case system = 0
    case light = 1
    case dark = 2

    var title: String {
        switch self {
        case .system: return "跟随系统"
        case .light: return "浅色"
        case .dark: return "深色"
        }
    }

    var userInterfaceStyle: UIUserInterfaceStyle {
        switch self {
        case .system: return .unspecified
        case .light: return .light
        case .dark: return .dark
        }
    }
}

// MARK: - Custom In-App Status Capsule Models (Non-ActivityKit, Graphite Glass)

enum ArcaCapsuleTone: Equatable, Sendable {
    case active     // Glacier Blue (#8BBCEB) — checking / pairing / refreshing / renewing
    case success    // Restrained Green — connected / recovered / done (fades out after ~1.8s)
    case error      // System Red — persistent failure until genuinely recovered
}

struct ArcaTaskLogEntry: Equatable, Sendable {
    let timestamp: Date
    let source: String?
    let message: String

    init(timestamp: Date, source: String? = nil, message: String) {
        self.timestamp = timestamp
        self.source = source
        self.message = message
    }
}

/// Represents a single concurrent sub-task inside Arca's aggregated Graphite Glass status capsule.
struct ArcaCapsuleTaskItem: Equatable, Sendable {
    let id: String
    let title: String
    let statusText: String
    let tone: ArcaCapsuleTone
    let isLoading: Bool
    let progress: Double?
    let canCancel: Bool
}

/// Concise, expandable status model for Arca's top Graphite Glass capsule beneath the Dynamic Island.
/// Supports both single-task execution and concurrent multi-task aggregation (never overwrites running tasks).
struct ArcaStatusCapsuleModel: Equatable, Sendable {
    let id: String
    let title: String
    let message: String
    let stageSummary: String
    let tone: ArcaCapsuleTone
    let isLoading: Bool
    let progress: Double?
    let startedAt: Date
    let endedAt: Date?
    let logs: [ArcaTaskLogEntry]
    let subTasks: [ArcaCapsuleTaskItem]
    let canCancel: Bool
    let canRetry: Bool
    /// When non-nil, fades out automatically after this interval (e.g., 1.8s on success).
    /// Nil for ongoing tasks and persistent errors until real recovery.
    let autoDismissAfter: TimeInterval?

    init(
        id: String,
        title: String,
        message: String,
        stageSummary: String,
        tone: ArcaCapsuleTone,
        isLoading: Bool,
        progress: Double?,
        startedAt: Date,
        endedAt: Date?,
        logs: [ArcaTaskLogEntry],
        subTasks: [ArcaCapsuleTaskItem] = [],
        canCancel: Bool,
        canRetry: Bool,
        autoDismissAfter: TimeInterval?
    ) {
        self.id = id
        self.title = title
        self.message = message
        self.stageSummary = stageSummary
        self.tone = tone
        self.isLoading = isLoading
        self.progress = progress
        self.startedAt = startedAt
        self.endedAt = endedAt
        self.logs = logs
        self.subTasks = subTasks
        self.canCancel = canCancel
        self.canRetry = canRetry
        self.autoDismissAfter = autoDismissAfter
    }
}

// MARK: - Account Models (P04 Integration Seam)

enum AccountTier: String, Sendable {
    case freePersonal = "免费个人开发者"
    case paidDeveloper = "Apple Developer Program"
    case unknown = "未获取团队类型"

    var shortLabel: String {
        switch self {
        case .freePersonal: return "免费"
        case .paidDeveloper: return "付费"
        case .unknown: return "获取中…"
        }
    }
}

struct AccountSnapshot: Sendable, Equatable {
    let isSignedIn: Bool
    let displayName: String?
    let maskedIdentifier: String?
    let teamName: String?
    let teamID: String?
    let email: String?
    let tier: AccountTier

    init(
        isSignedIn: Bool,
        displayName: String?,
        maskedIdentifier: String?,
        teamName: String?,
        teamID: String? = nil,
        email: String? = nil,
        tier: AccountTier
    ) {
        self.isSignedIn = isSignedIn
        self.displayName = displayName
        self.maskedIdentifier = maskedIdentifier
        self.teamName = teamName
        self.teamID = teamID
        self.email = email
        self.tier = tier
    }

    var avatarInitial: String? {
        guard isSignedIn, let name = displayName?.trimmingCharacters(in: .whitespacesAndNewlines), let first = name.first else {
            return nil
        }
        return String(first).uppercased()
    }

    var avatarMonogram: String? {
        guard isSignedIn else { return nil }
        let raw = (teamName ?? displayName ?? email ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !raw.isEmpty else { return nil }
        let parts = raw.split(whereSeparator: { $0.isWhitespace })
        if parts.count >= 2, let a = parts.first?.first, let b = parts.last?.first, a.isASCII, b.isASCII {
            return "\(a)\(b)".uppercased()
        }
        return String(raw.prefix(1)).uppercased()
    }

    static let signedOut = AccountSnapshot(
        isSignedIn: false,
        displayName: nil,
        maskedIdentifier: nil,
        teamName: nil,
        teamID: nil,
        email: nil,
        tier: .unknown
    )
}

// MARK: - Device Pairing Models (D13 Integration Seam)

/// Strictly distinguishes saved pairing records from verified active connection.
enum DeviceConnectionState: Sendable, Equatable {
    case connected(deviceName: String, transportNote: String)
    case pairedNotConnected(deviceName: String)
    case unpaired
    case unknown

    var compactStatusText: String {
        switch self {
        case .connected(let name, _):
            return "\(name) · 已连接"
        case .pairedNotConnected(let name):
            return "\(name) · 已配对未连接"
        case .unpaired:
            return "设备未配对"
        case .unknown:
            return "设备状态未知"
        }
    }

    var detailDescription: String {
        switch self {
        case .connected(let name, let note):
            return "\(name) 当前已通过回环通道验证在线（\(note)）。"
        case .pairedNotConnected(let name):
            return "已保存 \(name) 的本机配对记录，但当前未建立有效回环连接。已保存配对记录不代表连接成功。"
        case .unpaired:
            return "尚未导入或创建本机配对记录。接入 D13 设备服务后，可通过本机配对或导入配对文件建立可信会话。"
        case .unknown:
            return "尚未检测设备与回环通道状态。"
        }
    }

    var isConnected: Bool {
        if case .connected = self { return true }
        return false
    }

    var hasSavedPairing: Bool {
        switch self {
        case .connected, .pairedNotConnected: return true
        case .unpaired, .unknown: return false
        }
    }
}

// MARK: - App IDs & Quota Models (P05 Integration Seam)

struct AppIDRecord: Identifiable, Hashable, Sendable {
    let id: String
    let name: String
    let identifier: String
    let expirationDate: Date?

    func remainingDays(referenceDate: Date = Date()) -> Int? {
        guard let expirationDate else { return nil }
        let seconds = expirationDate.timeIntervalSince(referenceDate)
        if seconds <= 0 { return 0 }
        return max(1, Int(ceil(seconds / 86_400.0)))
    }
}

struct AppIDQuotaSnapshot: Sendable, Equatable {
    let used: Int?
    let limit: Int?
    let records: [AppIDRecord]

    var compactDisplayText: String {
        if let used, let limit {
            return "App IDs \(used)/\(limit)"
        }
        return "App IDs 未获取"
    }

    static let unavailable = AppIDQuotaSnapshot(used: nil, limit: nil, records: [])
}

struct CertificateSummary: Sendable, Equatable {
    let name: String
    let expirationDate: Date?
    let hasLocalPrivateKey: Bool

    func remainingDays(referenceDate: Date = Date()) -> Int? {
        guard let expirationDate else { return nil }
        let seconds = expirationDate.timeIntervalSince(referenceDate)
        if seconds <= 0 { return 0 }
        return max(1, Int(ceil(seconds / 86_400.0)))
    }
}

// MARK: - Installed Apps & Real Validity Models (P05/P06 Integration Seam)

/// Source of signing validity derived strictly from Provisioning Profile / Certificate expiration.
/// Never inferred from install time and never hardcoded to a 7-day countdown.
enum SigningValiditySource: Equatable, Sendable {
    case expirationDate(Date)
    case unknown
}

enum SigningValidityStatus: Equatable, Sendable {
    case valid(days: Int)
    case expiringSoon(days: Int)
    case expired
    case unknown

    var pillText: String {
        switch self {
        case .valid(let days):
            return days == 1 ? "1 DAY" : "\(days) DAYS"
        case .expiringSoon(let days):
            return days <= 1 ? "1 DAY" : "\(days) DAYS"
        case .expired:
            return "EXPIRED"
        case .unknown:
            return "UNKNOWN"
        }
    }

    var detailText: String {
        switch self {
        case .valid(let days), .expiringSoon(let days):
            return "剩余 \(days) 天"
        case .expired:
            return "已过期"
        case .unknown:
            return "未知（未获取到有效描述文件到期时间）"
        }
    }
}

enum AppRenewalState: Equatable, Sendable {
    case idle
    case renewing(progress: Double?, stage: String)
    case succeeded(note: String)
    case failed(reason: String)
    case unavailable(reason: String)
}

/// Real app icon seam: preserves original extracted bundle icons unmodified;
/// preview symbols are strictly isolated to preview mode when no real app bundle exists.
enum AppIconDescriptor: Equatable, Sendable {
    case iconFile(path: String)
    case previewGlyph(name: String, tintHex: Int, backdropHex: Int)
}

struct InstalledAppItem: Identifiable, Equatable, Sendable {
    let id: String
    let name: String
    let bundleIdentifier: String
    let version: String
    let validitySource: SigningValiditySource
    let teamName: String
    let signingAccountHint: String?
    let icon: AppIconDescriptor
    var renewalState: AppRenewalState

    /// Computes exact validity status from Provisioning Profile / Certificate expiration date.
    /// Returns `.unknown` whenever a real expiration timestamp is unavailable.
    func validityStatus(referenceDate: Date = Date()) -> SigningValidityStatus {
        switch validitySource {
        case .unknown:
            return .unknown
        case .expirationDate(let date):
            let remainingSeconds = date.timeIntervalSince(referenceDate)
            if remainingSeconds <= 0 {
                return .expired
            }
            let days = max(1, Int(ceil(remainingSeconds / 86_400.0)))
            if days <= 2 {
                return .expiringSoon(days: days)
            }
            return .valid(days: days)
        }
    }

    var subtitleText: String {
        if let hint = signingAccountHint, !hint.isEmpty {
            return "\(teamName) · \(hint)"
        }
        return teamName
    }
}

struct ActiveSlotQuota: Sendable, Equatable {
    let activeCount: Int?
    let limitCount: Int?

    var inlineCountText: String? {
        if let activeCount, let limitCount {
            return "\(activeCount)/\(limitCount)"
        }
        return nil
    }

    static let unavailable = ActiveSlotQuota(activeCount: nil, limitCount: nil)
}

struct ImportedIPASummary: Sendable, Equatable {
    let fileName: String
    let fileSizeBytes: Int64
    let temporaryURL: URL?

    var formattedSize: String {
        ByteCountFormatter.string(fromByteCount: fileSizeBytes, countStyle: .file)
    }
}
