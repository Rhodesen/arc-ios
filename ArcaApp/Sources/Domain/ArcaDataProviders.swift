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
    func retryActiveTask()
    func clearTransientCapsule(matchingID id: String)
    func dismissCapsuleByUser()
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
