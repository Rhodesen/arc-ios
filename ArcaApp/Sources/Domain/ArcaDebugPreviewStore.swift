import Foundation

#if ARCA_PREVIEW_MODE
/// Strictly isolated UI prototype preview store.
/// Compiled ONLY when ARCA_PREVIEW_MODE is explicitly enabled for visual review builds.
/// Never used in production live mode; exercises connection check, 1.8s success fade-out,
/// ongoing task state, persistent fault -> recovery transitions, and button fade synchronization.
@MainActor
final class ArcaDebugPreviewStore: ArcaStoreProviding {
    let mode: ArcaDataMode = .debugPreview

    private(set) var account = AccountSnapshot(
        isSignedIn: true,
        displayName: "Alex Rivera",
        maskedIdentifier: "a***@example.com",
        teamName: "Personal Team",
        tier: .freePersonal
    )

    private(set) var deviceState: DeviceConnectionState = .pairedNotConnected(deviceName: "本机 iPhone")
    private(set) var activeSlots = ActiveSlotQuota(activeCount: 3, limitCount: 3)
    private(set) var appIDQuota: AppIDQuotaSnapshot
    private(set) var certificates: [CertificateSummary]
    private(set) var installedApps: [InstalledAppItem]
    private(set) var statusCapsule: ArcaStatusCapsuleModel? = nil

    var canRenew: Bool { true }
    var onChange: (() -> Void)?

    private var activeTasks: [String: Task<Void, Never>] = [:]
    private var launchCheckTask: Task<Void, Never>?
    private var hasCheckedLaunch = false
    private var isSimulatedFaultActive = false

    init(referenceDate: Date = Date()) {
        func daysFromNow(_ days: Int) -> Date {
            Calendar.current.date(byAdding: .day, value: days, to: referenceDate) ?? referenceDate
        }

        self.appIDQuota = AppIDQuotaSnapshot(
            used: 7,
            limit: 10,
            records: [
                AppIDRecord(id: "1", name: "Delta", identifier: "org.example.delta", expirationDate: daysFromNow(1)),
                AppIDRecord(id: "2", name: "Delta Core", identifier: "org.example.delta.core", expirationDate: daysFromNow(1)),
                AppIDRecord(id: "3", name: "YouTube", identifier: "org.example.yt", expirationDate: daysFromNow(4)),
                AppIDRecord(id: "4", name: "YouTube Share", identifier: "org.example.yt.share", expirationDate: daysFromNow(4)),
                AppIDRecord(id: "5", name: "Arca", identifier: "org.example.arca", expirationDate: daysFromNow(6)),
                AppIDRecord(id: "6", name: "Arca Widget", identifier: "org.example.arca.widget", expirationDate: daysFromNow(6)),
                AppIDRecord(id: "7", name: "Sample Tool", identifier: "org.example.sample", expirationDate: daysFromNow(5)),
            ]
        )

        self.certificates = [
            CertificateSummary(
                name: "Apple Development (预览)",
                expirationDate: daysFromNow(312),
                hasLocalPrivateKey: true
            )
        ]

        self.installedApps = [
            InstalledAppItem(
                id: "delta",
                name: "Delta",
                bundleIdentifier: "org.example.delta",
                version: "1.6.1",
                validitySource: .expirationDate(daysFromNow(1)),
                teamName: "Personal Team",
                signingAccountHint: "a***@example.com",
                icon: .previewGlyph(name: "gamecontroller.fill", tintHex: 0xFFFFFF, backdropHex: 0x5E5CE6),
                renewalState: .idle
            ),
            InstalledAppItem(
                id: "youtube",
                name: "YouTube",
                bundleIdentifier: "org.example.youtube",
                version: "19.45.2",
                validitySource: .expirationDate(daysFromNow(4)),
                teamName: "Personal Team",
                signingAccountHint: "a***@example.com",
                icon: .previewGlyph(name: "play.fill", tintHex: 0xFFFFFF, backdropHex: 0xE53935),
                renewalState: .idle
            ),
            InstalledAppItem(
                id: "arca",
                name: "Arca",
                bundleIdentifier: "org.example.arca",
                version: "0.1.0",
                validitySource: .expirationDate(daysFromNow(6)),
                teamName: "Personal Team",
                signingAccountHint: "a***@example.com",
                icon: .previewGlyph(name: "square.grid.2x2.fill", tintHex: 0xFFFFFF, backdropHex: 0x0A84FF),
                renewalState: .idle
            ),
        ]
    }

    func checkConnectionOnLaunch() {
        guard !hasCheckedLaunch else { return }
        hasCheckedLaunch = true

        statusCapsule = ArcaStatusCapsuleModel(
            id: UUID().uuidString,
            message: "正在检查连接...",
            tone: .active,
            isLoading: true,
            autoDismissAfter: nil
        )
        onChange?()

        launchCheckTask?.cancel()
        launchCheckTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 750_000_000)
            guard let self, !Task.isCancelled, !self.isSimulatedFaultActive else { return }
            self.statusCapsule = ArcaStatusCapsuleModel(
                id: UUID().uuidString,
                message: "连接正常（预览）",
                tone: .success,
                isLoading: false,
                autoDismissAfter: 1.8
            )
            self.onChange?()
        }
    }

    func toggleSimulatedConnectionFault() {
        launchCheckTask?.cancel()
        isSimulatedFaultActive.toggle()

        if isSimulatedFaultActive {
            deviceState = .pairedNotConnected(deviceName: "本机 iPhone")
            statusCapsule = ArcaStatusCapsuleModel(
                id: UUID().uuidString,
                message: "设备连接异常",
                tone: .error,
                isLoading: false,
                autoDismissAfter: nil
            )
        } else {
            deviceState = .connected(deviceName: "本机 iPhone", transportNote: "预览恢复")
            statusCapsule = ArcaStatusCapsuleModel(
                id: UUID().uuidString,
                message: "连接已恢复",
                tone: .success,
                isLoading: false,
                autoDismissAfter: 1.8
            )
        }
        onChange?()
    }

    func renewApp(id: String) {
        guard let idx = installedApps.firstIndex(where: { $0.id == id }) else { return }
        if case .renewing = installedApps[idx].renewalState { return }

        let appName = installedApps[idx].name
        activeTasks[id]?.cancel()
        installedApps[idx].renewalState = .renewing(progress: nil, stage: "正在续签...")
        statusCapsule = ArcaStatusCapsuleModel(
            id: UUID().uuidString,
            message: "正在续签 \(appName)...",
            tone: .active,
            isLoading: true,
            autoDismissAfter: nil
        )
        onChange?()

        activeTasks[id] = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 1_100_000_000)
            guard let self, !Task.isCancelled else { return }
            self.updateRenewal(id: id, state: .succeeded(note: "演示完成 · 未真实签名"))
            if !self.isSimulatedFaultActive {
                self.statusCapsule = ArcaStatusCapsuleModel(
                    id: UUID().uuidString,
                    message: "\(appName) 续签演示完成",
                    tone: .success,
                    isLoading: false,
                    autoDismissAfter: 1.8
                )
            }
            self.onChange?()

            try? await Task.sleep(nanoseconds: 1_800_000_000)
            guard !Task.isCancelled else { return }
            self.updateRenewal(id: id, state: .idle)
        }
    }

    func refreshAllApps() {
        guard !installedApps.isEmpty else { return }
        let ids = installedApps.map(\.id)
        for task in activeTasks.values { task.cancel() }
        activeTasks.removeAll()

        for idx in installedApps.indices {
            installedApps[idx].renewalState = .renewing(progress: nil, stage: "刷新状态中...")
        }
        statusCapsule = ArcaStatusCapsuleModel(
            id: UUID().uuidString,
            message: "正在刷新全部应用...",
            tone: .active,
            isLoading: true,
            autoDismissAfter: nil
        )
        onChange?()

        activeTasks["__refresh__"] = Task { [weak self] in
            guard let self else { return }
            for (step, appID) in ids.enumerated() {
                try? await Task.sleep(nanoseconds: 550_000_000)
                guard !Task.isCancelled else { return }
                self.updateRenewal(id: appID, state: .idle)
                let isLast = (step + 1 == ids.count)
                if !isLast {
                    self.statusCapsule = ArcaStatusCapsuleModel(
                        id: UUID().uuidString,
                        message: "正在刷新 (\(step + 1)/\(ids.count))...",
                        tone: .active,
                        isLoading: true,
                        autoDismissAfter: nil
                    )
                    self.onChange?()
                }
            }
            if !self.isSimulatedFaultActive {
                self.statusCapsule = ArcaStatusCapsuleModel(
                    id: UUID().uuidString,
                    message: "全部应用状态已刷新",
                    tone: .success,
                    isLoading: false,
                    autoDismissAfter: 1.8
                )
                self.onChange?()
            }
        }
    }

    func clearTransientCapsule(matchingID id: String) {
        guard statusCapsule?.id == id, statusCapsule?.autoDismissAfter != nil else { return }
        statusCapsule = nil
        onChange?()
    }

    private func updateRenewal(id: String, state: AppRenewalState) {
        guard let idx = installedApps.firstIndex(where: { $0.id == id }) else { return }
        installedApps[idx].renewalState = state
        onChange?()
    }
}
#endif
