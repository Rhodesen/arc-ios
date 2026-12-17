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
    var activeTask: ArcaTaskSnapshot? { get }
    var canRenew: Bool { get }

    var onChange: (() -> Void)? { get set }

    func renewApp(id: String)
    func renewAllApps()
    func cancelActiveTask()
    func retryActiveTask()
    func dismissActiveTask()
}

/// Honest live-mode store: never fabricates accounts, devices, installed apps, quotas, tasks, or renewals.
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
    private(set) var activeTask: ArcaTaskSnapshot? = nil

    var canRenew: Bool { false }
    var onChange: (() -> Void)?

    func renewApp(id: String) {
        // Honest no-op until P05/P06 signing & installation pipeline is wired.
    }

    func renewAllApps() {
        // Honest no-op until P05/P06 signing & installation pipeline is wired.
    }

    func cancelActiveTask() {}
    func retryActiveTask() {}
    func dismissActiveTask() {}
}
