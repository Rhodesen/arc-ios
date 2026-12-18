import Foundation

/// Clean protocol seams decoupling Arca UIKit from D13 (transport/pairing), P04 (Apple auth),
/// P05 (signing resources & local IPA signing), and P06 (installation & renewal).
@MainActor
protocol ArcaStoreProviding: AnyObject {
    var mode: ArcaDataMode { get }
    var account: AccountSnapshot { get }
    var deviceState: DeviceConnectionState { get }
    var activeSlots: ActiveSlotQuota { get }
    var appIDQuota: AppIDQuotaSnapshot { get }
    var certificates: [CertificateSummary] { get }
    var installedApps: [InstalledAppItem] { get }
    var statusCapsule: ArcaStatusCapsuleModel? { get }
    var canRenew: Bool { get }

    var onChange: (() -> Void)? { get set }

    func checkConnectionOnLaunch()
    func refreshAllApps()
    func renewApp(id: String)
    func cancelActiveTask()
    func cancelSubTask(id: String)
    func retryActiveTask()
    func clearTransientCapsule(matchingID id: String)
    func dismissCapsuleByUser()
    func toggleSimulatedConnectionFault()
}

// MARK: - Real Engine Seam (D13 Pairing + P04 Auth + P05 Portal & Local Signing)

struct ArcaTwoFactorNumber: Equatable, Sendable {
    let id: Int
    let masked: String
    let lastTwo: String
}

struct ArcaTwoFactorChallengeInfo: Equatable, Sendable {
    let isSMS: Bool
    let numbers: [ArcaTwoFactorNumber]
    let selectedNumberID: Int?
}

struct ArcaAuthDetailSnapshot: Equatable, Sendable {
    let defaultOrigin: String
    let savedOrigin: String?
    let hasSavedSession: Bool
    let isVerifiedOnline: Bool
    let isBusy: Bool
    let isProbingAnisette: Bool
    let awaitingTwoFactor: Bool
    let currentStageText: String?
    let keychainLabel: String
    let appleAuthLabel: String
    let anisetteLabel: String
    let developerPortalLabel: String
    let lastNote: String?
}

struct ArcaPairingDetailSnapshot: Equatable, Sendable {
    let recordSummary: String
    let hasRPPairingRecord: Bool
    let hasAnyRecord: Bool
    let cachedUDIDMasked: String?
    let cachedUDIDSource: String?
    let hostIP: String
    let rpPort: String
    let isBusy: Bool
    let lastStatusText: String?
}

struct ArcaSigningExtensionItem: Equatable, Sendable {
    let folderName: String
    let bundleID: String
    let displayName: String
    let typeLabel: String
    let impactSummary: String
    let isCoreLikely: Bool
    let isExcluded: Bool
}

struct ArcaSigningEntitlementFindingItem: Equatable, Sendable {
    let componentName: String
    let key: String
    let dispositionLabel: String
    let reason: String
    let isBlocker: Bool
    let requiresDegradationConsent: Bool
}

struct ArcaSigningCustomization: Equatable, Sendable {
    var customDisplayName: String? = nil
    var bundleIDSuffix: String? = nil
    var removeSupportedDevices: Bool = true
    var enableFileSharing: Bool = false
    var stripWatchApp: Bool = true

    var hasUserOverrides: Bool {
        let name = customDisplayName?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let suffix = bundleIDSuffix?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return !name.isEmpty || !suffix.isEmpty || enableFileSharing || !removeSupportedDevices || !stripWatchApp
    }
}

struct ArcaSigningPlanViewModel: Equatable, Sendable {
    let planID: UUID
    let appDisplayName: String
    let originalRootBundleID: String
    let mappedRootBundleID: String
    let appVersion: String?
    let appIconPath: String?
    let ipaSHA256Prefix: String
    let teamID: String
    let teamTierLabel: String
    let deviceSummary: String
    let needsDeviceRegistration: Bool
    let registeredDeviceSummary: String
    let certificateSummary: String
    let needsNewCertificate: Bool
    let quotaSummary: String
    let quotaBlocksRegistration: Bool
    let earliestAppIDExpiry: Date?
    let appGroupsSummary: String?
    let profilesSummary: String
    let usedCachedMaterials: Bool
    let extensions: [ArcaSigningExtensionItem]
    let findings: [ArcaSigningEntitlementFindingItem]
    let hasBlockers: Bool
    let requiresDegradationConsent: Bool
    let allowDegradations: Bool
    let canProceed: Bool
    let willPerformAccountWrites: Bool
    let writeImpactBullets: [String]
    let fullSummary: String
    let customization: ArcaSigningCustomization
    let preprocessNotes: [String]
}

struct ArcaSignedResultViewModel: Equatable, Sendable {
    let planID: UUID
    let appDisplayName: String
    let mappedRootBundleID: String
    let teamID: String
    let verifiedMachOCount: Int
    let verifiedComponentCount: Int
    let unpackMs: Int
    let preflightMs: Int
    let signMs: Int
    let verifyMs: Int
    let anisetteCalls: Int
    let appleCalls: Int
    let usedCachedMaterials: Bool
    let earliestExpiry: Date?
    let exportedIPAURL: URL?
}

enum ArcaShortcutRefreshOutcome: Sendable, Equatable {
    case succeeded(count: Int)
    case notSignedIn
    case notPaired
    case vpnNotConnected
    case sessionExpired
    case noRenewableApps
    case partialFailure(succeeded: Int, failed: Int, detail: String)
    case failed(detail: String)
}

/// Optional real-engine control seam implemented by `ArcaRealEngineStore` when built with `-D ARCA_REAL_ENGINE`.
@MainActor
protocol ArcaRealEngineControlling: AnyObject {
    // P04 Auth
    var authDetail: ArcaAuthDetailSnapshot { get }
    var twoFactorInfo: ArcaTwoFactorChallengeInfo? { get }
    var manualAnisetteServerName: String? { get }
    var anisetteDirectory: ArcaAnisetteDirectorySnapshot { get }
    var suggestedFallbackServer: ArcaAnisetteServer? { get }
    func checkOriginBindingConflict(for origin: String) -> Bool
    func probeAnisette(origin: String)
    func probeAnisetteDirectory(includeOthers: Bool, force: Bool)
    func selectAnisetteAuto(clearingSessionIfNeeded: Bool)
    func selectAnisetteManual(origin: String, clearingSessionIfNeeded: Bool)
    func addCustomAnisetteServer(
        name: String?,
        rawURL: String,
        selectImmediately: Bool,
        clearingSessionIfNeeded: Bool
    ) -> Result<ArcaAnisetteServer, Error>
    func removeCustomAnisetteServer(origin: String)
    func clearSuggestedFallbackServer()
    func signIn(origin: String, email: String, password: String)
    func submitTwoFactorCode(_ code: String) -> Bool
    func sendTwoFactorSMS(numberID: Int) -> Bool
    func resendTwoFactorCode() -> Bool
    func verifySavedSession()
    func runFullDiagnostics()
    func syncAccountProfileSilently()
    func cancelAuth()
    func signOut() -> Result<Void, Error>

    // D13 Device Pairing & Loopback
    var pairingDetail: ArcaPairingDetailSnapshot { get }
    func updatePairingEndpoint(host: String, port: String)
    func importPairingFile(url: URL, fromPicker: Bool)
    func runSelfPairing(host: String, port: String)
    func verifyLoopbackConnection(host: String, port: String, forceD13: Bool)
    func exportPairingRecordFile() -> Result<URL, Error>
    func deletePairingRecord()

    // P05 Read-Only Developer Portal Resources
    var isRefreshingResources: Bool { get }
    var lastResourceError: String? { get }
    func refreshDeveloperResources()

    // P05 Local IPA Signing & Verified Export
    func prepareSigningSession(
        ipaURL: URL,
        fromPicker: Bool,
        allowDegradations: Bool,
        forceOnline: Bool,
        completion: @escaping (Result<ArcaSigningPlanViewModel, Error>) -> Void
    )
    func rebuildSigningPlan(
        excludedExtensionFolders: Set<String>,
        allowDegradations: Bool,
        forceOnline: Bool,
        completion: @escaping (Result<ArcaSigningPlanViewModel, Error>) -> Void
    )
    func applySigningCustomization(
        _ customization: ArcaSigningCustomization,
        excludedExtensionFolders: Set<String>,
        allowDegradations: Bool,
        forceOnline: Bool,
        completion: @escaping (Result<ArcaSigningPlanViewModel, Error>) -> Void
    )
    func executeSigningPlan(
        planID: UUID,
        allowDegradations: Bool,
        completion: @escaping (Result<ArcaSignedResultViewModel, Error>) -> Void
    )
    func exportSignedIPA(
        planID: UUID,
        completion: @escaping (Result<URL, Error>) -> Void
    )
    func cancelActiveSigning()
    func cleanupActiveSigningSession()

    // P06 Direct On-Device Installation, Installed Apps Inspection & Renewal
    var isListingApps: Bool { get }
    var selfResignWarningReason: String? { get }
    func resignSelfAppNow()
    func dismissSelfResignWarning()
    func refreshInstalledApps(silent: Bool)
    func refreshInstalledApps(silent: Bool, completion: (@MainActor () -> Void)?)
    func installSignedPlan(
        planID: UUID,
        allowDegradations: Bool,
        completion: @escaping (Result<ArcaSignedResultViewModel, Error>) -> Void
    )
    func uninstallInstalledApp(bundleID: String)
    func forceFullResignApp(id: String)
    func hasArchivedIPA(forBundleID bundleID: String) -> Bool
    func refreshAllAppsForShortcut() async -> ArcaShortcutRefreshOutcome
    func refreshAppsForAutoRefresh(
        thresholdDays: Int?,
        excludedBundleIDs: Set<String>
    ) async -> ArcaAutoRefreshOutcome
    func downloadIPAFromURL(
        _ url: URL,
        onReady: @escaping @MainActor (URL) -> Void
    )
}

/// Honest live-mode store: never fabricates accounts, devices, installed apps, quotas, or renewals.
/// Future stages replace or back this store with real D13 / P04 / P05 / P06 providers.
@MainActor
final class ArcaLiveEmptyStore: ArcaStoreProviding {
    let mode: ArcaDataMode = .live
    private(set) var account: AccountSnapshot = .signedOut
    private(set) var deviceState: DeviceConnectionState = .unpaired
    private(set) var activeSlots: ActiveSlotQuota = .unavailable
    private(set) var appIDQuota: AppIDQuotaSnapshot = .unavailable
    private(set) var certificates: [CertificateSummary] = []
    private(set) var installedApps: [InstalledAppItem] = []
    private(set) var statusCapsule: ArcaStatusCapsuleModel? = nil

    var canRenew: Bool { false }
    var onChange: (() -> Void)?

    private var hasCheckedLaunch = false

    func checkConnectionOnLaunch() {
        guard !hasCheckedLaunch else { return }
        hasCheckedLaunch = true
        let now = Date()

        switch deviceState {
        case .connected(let name, _):
            statusCapsule = ArcaStatusCapsuleModel(
                id: UUID().uuidString,
                title: "设备连接",
                message: "设备已连接",
                stageSummary: "通道在线",
                tone: .success,
                isLoading: false,
                progress: nil,
                startedAt: now,
                endedAt: now,
                logs: [ArcaTaskLogEntry(timestamp: now, message: "\(name) 回环通道已验证在线")],
                canCancel: false,
                canRetry: false,
                autoDismissAfter: 1.8
            )
        case .pairedNotConnected(let name):
            statusCapsule = ArcaStatusCapsuleModel(
                id: UUID().uuidString,
                title: "设备连接异常",
                message: "设备未连接",
                stageSummary: "等待恢复",
                tone: .error,
                isLoading: false,
                progress: nil,
                startedAt: now,
                endedAt: now,
                logs: [
                    ArcaTaskLogEntry(timestamp: now, message: "已保存 \(name) 配对记录，但当前未建立有效连接"),
                    ArcaTaskLogEntry(timestamp: now, message: "请前往「设置 → 设备配对」排查回环连接"),
                ],
                canCancel: false,
                canRetry: false,
                autoDismissAfter: nil
            )
        case .unpaired, .unknown:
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
                    ArcaTaskLogEntry(timestamp: now, message: "尚未导入本机配对记录"),
                    ArcaTaskLogEntry(timestamp: now, message: "可前往「设置 → 设备配对」完成配置"),
                ],
                canCancel: false,
                canRetry: false,
                autoDismissAfter: 1.8
            )
        }
        onChange?()
    }

    func refreshAllApps() {}
    func renewApp(id: String) {}
    func cancelActiveTask() {}
    func cancelSubTask(id: String) {}
    func retryActiveTask() {}

    func clearTransientCapsule(matchingID id: String) {
        guard statusCapsule?.id == id, statusCapsule?.autoDismissAfter != nil else { return }
        statusCapsule = nil
        onChange?()
    }

    func dismissCapsuleByUser() {
        guard statusCapsule != nil else { return }
        statusCapsule = nil
        onChange?()
    }

    func toggleSimulatedConnectionFault() {}
}
