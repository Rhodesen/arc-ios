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

    /// Runs active connection check on app launch without fabricating connection success.
    func checkConnectionOnLaunch()
    /// Refreshes status for all installed apps (top Refresh button).
    func refreshAllApps()
    /// Renews a single app (card Renew button / context menu).
    func renewApp(id: String)
    /// Clears transient status capsule after auto-dismiss completes.
    func clearTransientCapsule(matchingID id: String)
    /// Diagnostic helper compiled only in preview mode to test error -> recovery transitions.
    func toggleSimulatedConnectionFault()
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

        switch deviceState {
        case .connected:
            statusCapsule = ArcaStatusCapsuleModel(
                id: UUID().uuidString,
                message: "设备已连接",
                tone: .success,
                isLoading: false,
                autoDismissAfter: 1.8
            )
        case .pairedNotConnected:
            // Persistent until real D13 loopback recovery occurs.
            statusCapsule = ArcaStatusCapsuleModel(
                id: UUID().uuidString,
                message: "设备连接异常",
                tone: .error,
                isLoading: false,
                autoDismissAfter: nil
            )
        case .unpaired, .unknown:
            // Honest transient notice on unpaired fresh state so '+' and refresh remain accessible.
            statusCapsule = ArcaStatusCapsuleModel(
                id: UUID().uuidString,
                message: "尚未配对设备",
                tone: .active,
                isLoading: false,
                autoDismissAfter: 1.8
            )
        }
        onChange?()
    }

    func refreshAllApps() {
        // Honest no-op until P05/P06 signing & installation pipeline is wired.
    }

    func renewApp(id: String) {
        // Honest no-op until P05/P06 signing & installation pipeline is wired.
    }

    func clearTransientCapsule(matchingID id: String) {
        guard statusCapsule?.id == id, statusCapsule?.autoDismissAfter != nil else { return }
        statusCapsule = nil
        onChange?()
    }

    func toggleSimulatedConnectionFault() {
        // Never available in production live mode.
    }
}
