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
    var showPluginsTab: Bool = true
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

// MARK: - Account Models (P04 Integration Seam)

enum AccountTier: String, Sendable {
    case freePersonal = "免费个人开发者"
    case paidDeveloper = "Apple Developer Program"
    case unknown = "未获取团队类型"
}

struct AccountSnapshot: Sendable, Equatable {
    let isSignedIn: Bool
    let displayName: String?
    let maskedIdentifier: String?
    let teamName: String?
    let tier: AccountTier

    var avatarInitial: String? {
        guard isSignedIn, let name = displayName?.trimmingCharacters(in: .whitespacesAndNewlines), let first = name.first else {
            return nil
        }
        return String(first).uppercased()
    }

    static let signedOut = AccountSnapshot(
        isSignedIn: false,
        displayName: nil,
        maskedIdentifier: nil,
        teamName: nil,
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
    let daysUntilExpiry: Int?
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
    let expiresInDays: Int?
    let hasLocalPrivateKey: Bool
}

// MARK: - Installed Apps & Renewal Models (P05/P06 Integration Seam)

enum AppRenewalState: Equatable, Sendable {
    case idle
    case renewing(progress: Double, stage: String)
    case completed(note: String)
    case unavailable(reason: String)
}

enum AppIconDescriptor: Equatable, Sendable {
    case previewSymbol(name: String, tintHex: Int, backdropHex: Int)
    case systemFallback(name: String)
}

struct InstalledAppItem: Identifiable, Equatable, Sendable {
    let id: String
    let name: String
    let bundleIdentifier: String
    let version: String
    let remainingDays: Int
    let totalValidityDays: Int
    let teamName: String
    let icon: AppIconDescriptor
    var renewalState: AppRenewalState

    var validityFraction: Double {
        guard totalValidityDays > 0 else { return 0 }
        return min(max(Double(remainingDays) / Double(totalValidityDays), 0.04), 1.0)
    }

    var isExpiringSoon: Bool {
        remainingDays <= 2
    }

    var expirySummaryText: String {
        if remainingDays <= 0 {
            return "即将过期"
        }
        return "\(remainingDays) 天后过期"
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
