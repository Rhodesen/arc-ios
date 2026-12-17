import Foundation

#if ARCA_PREVIEW_MODE
/// Strictly isolated UI prototype preview store.
/// Compiled ONLY when ARCA_PREVIEW_MODE is explicitly enabled for visual review builds.
/// Never used in production live mode; all task events explicitly denote preview-only behavior
/// and never fabricate real signing or installation success.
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
    private(set) var activeTask: ArcaTaskSnapshot? = nil

    var canRenew: Bool { true }
    var onChange: (() -> Void)?

    private var activeTasks: [String: Task<Void, Never>] = [:]
    private var lastRequestedAppIDs: [String] = []

    init(referenceDate: Date = Date()) {
        func daysFromNow(_ days: Int) -> Date {
            Calendar.current.date(byAdding: .day, value: days, to: referenceDate) ?? referenceDate
        }

        self.appIDQuota = AppIDQuotaSnapshot(
            used: 7,
            limit: 10,
            records: [
                AppIDRecord(id: "1", name: "Arca", identifier: "org.example.arca", expirationDate: daysFromNow(6)),
                AppIDRecord(id: "2", name: "Arca Widget", identifier: "org.example.arca.widget", expirationDate: daysFromNow(6)),
                AppIDRecord(id: "3", name: "YouTube", identifier: "org.example.yt", expirationDate: daysFromNow(4)),
                AppIDRecord(id: "4", name: "YouTube Share", identifier: "org.example.yt.share", expirationDate: daysFromNow(4)),
                AppIDRecord(id: "5", name: "Delta", identifier: "org.example.delta", expirationDate: daysFromNow(1)),
                AppIDRecord(id: "6", name: "Delta Core", identifier: "org.example.delta.core", expirationDate: daysFromNow(1)),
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
                id: "arca",
                name: "Arca",
                bundleIdentifier: "org.example.arca",
                version: "0.1.0",
                validitySource: .expirationDate(daysFromNow(6)),
                teamName: "Personal Team",
                signingAccountHint: "a***@example.com",
                icon: .previewGlyph(name: "square.grid.2x2.fill", tintHex: 0xFFFFFF, backdropHex: 0x007AFF),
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
        ]
    }

    func renewApp(id: String) {
        guard let idx = installedApps.firstIndex(where: { $0.id == id }) else { return }
        if case .renewing = installedApps[idx].renewalState { return }

        lastRequestedAppIDs = [id]
        let appName = installedApps[idx].name
        let taskID = UUID().uuidString
        let startedAt = Date()

        activeTasks[id]?.cancel()
        installedApps[idx].renewalState = .renewing(progress: 0.25, stage: "界面演示")
        activeTask = ArcaTaskSnapshot(
            id: taskID,
            title: "续签 \(appName)",
            statusText: "预览 · 准备材料",
            phase: .running,
            progress: 0.25,
            startedAt: startedAt,
            endedAt: nil,
            logs: [
                ArcaTaskLogEntry(timestamp: startedAt, message: "[界面预览] 已触发 \(appName) 交互验证（未执行真实签名）"),
                ArcaTaskLogEntry(timestamp: startedAt, message: "等待接入 P05 本地签名与 P06 安装引擎"),
            ],
            canCancel: true,
            canRetry: false
        )
        onChange?()

        activeTasks[id] = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 900_000_000)
            guard let self, !Task.isCancelled else { return }
            let t2 = Date()
            self.updateRenewal(id: id, state: .renewing(progress: 0.68, stage: "界面演示"))
            if let current = self.activeTask, current.id == taskID {
                self.activeTask = ArcaTaskSnapshot(
                    id: taskID,
                    title: current.title,
                    statusText: "预览 · 校验步骤",
                    phase: .running,
                    progress: 0.68,
                    startedAt: current.startedAt,
                    endedAt: nil,
                    logs: current.logs + [
                        ArcaTaskLogEntry(timestamp: t2, message: "[界面预览] 展示悬浮胶囊展开与实时日志滚动效果"),
                    ],
                    canCancel: true,
                    canRetry: false
                )
            }
            self.onChange?()

            try? await Task.sleep(nanoseconds: 1_000_000_000)
            guard !Task.isCancelled else { return }
            let t3 = Date()
            self.updateRenewal(id: id, state: .succeeded(note: "仅界面演示，未真实签名"))
            if let current = self.activeTask, current.id == taskID {
                self.activeTask = ArcaTaskSnapshot(
                    id: taskID,
                    title: current.title,
                    statusText: "演示结束 · 未签名",
                    phase: .succeeded,
                    progress: 1.0,
                    startedAt: current.startedAt,
                    endedAt: t3,
                    logs: current.logs + [
                        ArcaTaskLogEntry(timestamp: t3, message: "[界面预览] 交互演示结束（正式模式严格关联真实 P05/P06 任务）"),
                    ],
                    canCancel: false,
                    canRetry: false
                )
            }
            self.onChange?()

            try? await Task.sleep(nanoseconds: 1_600_000_000)
            guard !Task.isCancelled else { return }
            self.updateRenewal(id: id, state: .idle)
        }
    }

    func renewAllApps() {
        guard !installedApps.isEmpty else { return }
        let ids = installedApps.map(\.id)
        lastRequestedAppIDs = ids

        for task in activeTasks.values { task.cancel() }
        activeTasks.removeAll()

        let taskID = UUID().uuidString
        let startedAt = Date()
        for idx in installedApps.indices {
            installedApps[idx].renewalState = .renewing(progress: 0.2, stage: "界面演示")
        }
        activeTask = ArcaTaskSnapshot(
            id: taskID,
            title: "全部续签（\(ids.count) 个应用）",
            statusText: "预览 · 队列演示",
            phase: .running,
            progress: 0.2,
            startedAt: startedAt,
            endedAt: nil,
            logs: [
                ArcaTaskLogEntry(timestamp: startedAt, message: "[界面预览] 批量续签交互验证开始（未执行真实签名）"),
            ],
            canCancel: true,
            canRetry: false
        )
        onChange?()

        activeTasks["__batch__"] = Task { [weak self] in
            guard let self else { return }
            for (step, appID) in ids.enumerated() {
                try? await Task.sleep(nanoseconds: 750_000_000)
                guard !Task.isCancelled else { return }
                let appName = self.installedApps.first(where: { $0.id == appID })?.name ?? appID
                let frac = Double(step + 1) / Double(ids.count)
                self.updateRenewal(id: appID, state: .succeeded(note: "仅界面演示，未真实签名"))
                if let current = self.activeTask, current.id == taskID {
                    let now = Date()
                    let isDone = (step + 1 == ids.count)
                    self.activeTask = ArcaTaskSnapshot(
                        id: taskID,
                        title: current.title,
                        statusText: isDone ? "演示结束 · 未签名" : "预览 · \(step + 1)/\(ids.count)",
                        phase: isDone ? .succeeded : .running,
                        progress: frac,
                        startedAt: current.startedAt,
                        endedAt: isDone ? now : nil,
                        logs: current.logs + [
                            ArcaTaskLogEntry(timestamp: now, message: "[界面预览] 已完成 \(appName) 界面状态演示"),
                        ],
                        canCancel: !isDone,
                        canRetry: false
                    )
                    self.onChange?()
                }
            }

            try? await Task.sleep(nanoseconds: 1_500_000_000)
            guard !Task.isCancelled else { return }
            for idx in self.installedApps.indices {
                self.installedApps[idx].renewalState = .idle
            }
            self.onChange?()
        }
    }

    func cancelActiveTask() {
        for task in activeTasks.values { task.cancel() }
        activeTasks.removeAll()
        for idx in installedApps.indices {
            if case .renewing = installedApps[idx].renewalState {
                installedApps[idx].renewalState = .idle
            }
        }
        if let current = activeTask, current.phase == .running {
            let now = Date()
            activeTask = ArcaTaskSnapshot(
                id: current.id,
                title: current.title,
                statusText: "已取消",
                phase: .cancelled,
                progress: current.progress,
                startedAt: current.startedAt,
                endedAt: now,
                logs: current.logs + [
                    ArcaTaskLogEntry(timestamp: now, message: "用户已手动取消当前任务"),
                ],
                canCancel: false,
                canRetry: true
            )
        }
        onChange?()
    }

    func retryActiveTask() {
        if lastRequestedAppIDs.count > 1 {
            renewAllApps()
        } else if let first = lastRequestedAppIDs.first {
            renewApp(id: first)
        }
    }

    func dismissActiveTask() {
        activeTask = nil
        onChange?()
    }

    private func updateRenewal(id: String, state: AppRenewalState) {
        guard let idx = installedApps.firstIndex(where: { $0.id == id }) else { return }
        installedApps[idx].renewalState = state
        onChange?()
    }
}
#endif
