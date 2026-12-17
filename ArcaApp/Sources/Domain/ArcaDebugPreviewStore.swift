import Foundation

#if ARCA_PREVIEW_MODE
/// Strictly isolated UI prototype preview store.
/// Compiled ONLY when ARCA_PREVIEW_MODE is explicitly enabled for D01 visual review builds.
/// Never used in production live mode; renewal actions simulate UI progress clearly labeled as preview.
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

    private(set) var appIDQuota = AppIDQuotaSnapshot(
        used: 7,
        limit: 10,
        records: [
            AppIDRecord(id: "1", name: "Arca", identifier: "org.example.arca", daysUntilExpiry: 6),
            AppIDRecord(id: "2", name: "Arca Widget", identifier: "org.example.arca.widget", daysUntilExpiry: 6),
            AppIDRecord(id: "3", name: "YouTube", identifier: "org.example.yt", daysUntilExpiry: 4),
            AppIDRecord(id: "4", name: "YouTube Share", identifier: "org.example.yt.share", daysUntilExpiry: 4),
            AppIDRecord(id: "5", name: "Delta", identifier: "org.example.delta", daysUntilExpiry: 1),
            AppIDRecord(id: "6", name: "Delta Core", identifier: "org.example.delta.core", daysUntilExpiry: 1),
            AppIDRecord(id: "7", name: "Sample Tool", identifier: "org.example.sample", daysUntilExpiry: 5),
        ]
    )

    private(set) var certificates: [CertificateSummary] = [
        CertificateSummary(name: "Apple Development (预览)", expiresInDays: 312, hasLocalPrivateKey: true)
    ]

    private(set) var installedApps: [InstalledAppItem] = [
        InstalledAppItem(
            id: "arca",
            name: "Arca",
            bundleIdentifier: "org.example.arca",
            version: "0.1.0",
            remainingDays: 6,
            totalValidityDays: 7,
            teamName: "Personal Team",
            icon: .previewSymbol(name: "square.stack.3d.up.fill", tintHex: 0xFFFFFF, backdropHex: 0x6F8463),
            renewalState: .idle
        ),
        InstalledAppItem(
            id: "youtube",
            name: "YouTube",
            bundleIdentifier: "org.example.youtube",
            version: "19.45.2",
            remainingDays: 4,
            totalValidityDays: 7,
            teamName: "Personal Team",
            icon: .previewSymbol(name: "play.fill", tintHex: 0xFFFFFF, backdropHex: 0xC94A4A),
            renewalState: .idle
        ),
        InstalledAppItem(
            id: "delta",
            name: "Delta",
            bundleIdentifier: "org.example.delta",
            version: "1.6.1",
            remainingDays: 1,
            totalValidityDays: 7,
            teamName: "Personal Team",
            icon: .previewSymbol(name: "gamecontroller.fill", tintHex: 0xFFFFFF, backdropHex: 0x6D5BD0),
            renewalState: .idle
        ),
    ]

    var canRenew: Bool { true }
    var onChange: (() -> Void)?

    private var activeTasks: [String: Task<Void, Never>] = [:]

    func renewApp(id: String) {
        guard let idx = installedApps.firstIndex(where: { $0.id == id }) else { return }
        if case .renewing = installedApps[idx].renewalState { return }

        activeTasks[id]?.cancel()
        installedApps[idx].renewalState = .renewing(progress: 0.25, stage: "演示进度 25%")
        onChange?()

        activeTasks[id] = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 450_000_000)
            guard let self, !Task.isCancelled else { return }
            self.updateRenewal(id: id, state: .renewing(progress: 0.65, stage: "演示进度 65%"))

            try? await Task.sleep(nanoseconds: 450_000_000)
            guard !Task.isCancelled else { return }
            self.updateRenewal(id: id, state: .completed(note: "仅界面演示，未真实签名"))

            try? await Task.sleep(nanoseconds: 1_800_000_000)
            guard !Task.isCancelled else { return }
            self.updateRenewal(id: id, state: .idle)
        }
    }

    func renewAllApps() {
        for app in installedApps {
            renewApp(id: app.id)
        }
    }

    private func updateRenewal(id: String, state: AppRenewalState) {
        guard let idx = installedApps.firstIndex(where: { $0.id == id }) else { return }
        installedApps[idx].renewalState = state
        onChange?()
    }
}
#endif
