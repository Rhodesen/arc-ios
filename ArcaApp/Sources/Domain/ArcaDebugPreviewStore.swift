import Foundation

#if ARCA_PREVIEW_MODE
/// Strictly isolated UI prototype preview store.
/// Compiled ONLY when ARCA_PREVIEW_MODE is explicitly enabled for visual review builds.
/// Never used in production live mode.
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

    private struct TrackedRenewal {
        let id: String
        let name: String
        let bundleID: String
        var statusText: String
        var tone: ArcaCapsuleTone
        var isLoading: Bool
        var progress: Double
        var startedAt: Date
        var endedAt: Date?
    }

    private var activeTasks: [String: Task<Void, Never>] = [:]
    private var trackedRenewals: [String: TrackedRenewal] = [:]
    private var trackedOrder: [String] = []
    private var batchCapsuleID: String = UUID().uuidString
    private var batchStartedAt: Date = Date()
    private var batchLogs: [ArcaTaskLogEntry] = []
    private var launchCheckTask: Task<Void, Never>?
    private var hasCheckedLaunch = false
    private var isSimulatedFaultActive = false
    private var lastRetryAction: (() -> Void)?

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
        let start = Date()
        var logs = [
            ArcaTaskLogEntry(timestamp: start, message: "启动主动检测设备连接状态（预览模式）"),
            ArcaTaskLogEntry(timestamp: start, message: "读取本机配对摘要与账户状态..."),
        ]

        statusCapsule = ArcaStatusCapsuleModel(
            id: UUID().uuidString,
            title: "启动连接检查",
            message: "正在检查连接...",
            stageSummary: "检测中",
            tone: .active,
            isLoading: true,
            progress: 0.45,
            startedAt: start,
            endedAt: nil,
            logs: logs,
            canCancel: false,
            canRetry: false,
            autoDismissAfter: nil
        )
        onChange?()

        launchCheckTask?.cancel()
        launchCheckTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 850_000_000)
            guard let self, !Task.isCancelled, !self.isSimulatedFaultActive else { return }
            let done = Date()
            logs.append(ArcaTaskLogEntry(timestamp: done, message: "本机设备预览状态正常，1.8 秒后自动收起"))
            self.statusCapsule = ArcaStatusCapsuleModel(
                id: UUID().uuidString,
                title: "设备连接就绪",
                message: "连接正常（预览）",
                stageSummary: "已就绪",
                tone: .success,
                isLoading: false,
                progress: 1.0,
                startedAt: start,
                endedAt: done,
                logs: logs,
                canCancel: false,
                canRetry: false,
                autoDismissAfter: 1.8
            )
            self.onChange?()
        }
    }

    func toggleSimulatedConnectionFault() {
        launchCheckTask?.cancel()
        isSimulatedFaultActive.toggle()
        let now = Date()

        if isSimulatedFaultActive {
            deviceState = .pairedNotConnected(deviceName: "本机 iPhone")
            lastRetryAction = { [weak self] in self?.toggleSimulatedConnectionFault() }
            statusCapsule = ArcaStatusCapsuleModel(
                id: UUID().uuidString,
                title: "设备连接异常",
                message: "设备连接异常",
                stageSummary: "已断开 · 常驻提示",
                tone: .error,
                isLoading: false,
                progress: nil,
                startedAt: now,
                endedAt: now,
                logs: [
                    ArcaTaskLogEntry(timestamp: now, message: "检测到本机回环通道断开（预览模拟）"),
                    ArcaTaskLogEntry(timestamp: now, message: "异常状态将持续保留直至恢复，可点击重试验证恢复过渡"),
                ],
                canCancel: false,
                canRetry: true,
                autoDismissAfter: nil
            )
        } else {
            deviceState = .connected(deviceName: "本机 iPhone", transportNote: "预览恢复")
            lastRetryAction = nil
            statusCapsule = ArcaStatusCapsuleModel(
                id: UUID().uuidString,
                title: "设备连接已恢复",
                message: "连接已恢复",
                stageSummary: "已恢复",
                tone: .success,
                isLoading: false,
                progress: 1.0,
                startedAt: now,
                endedAt: now,
                logs: [
                    ArcaTaskLogEntry(timestamp: now, message: "本机回环通道已重新建立"),
                    ArcaTaskLogEntry(timestamp: now, message: "状态胶囊将在约 1.8 秒后自动淡出"),
                ],
                canCancel: false,
                canRetry: false,
                autoDismissAfter: 1.8
            )
        }
        onChange?()
    }

    func renewApp(id: String) {
        guard let idx = installedApps.firstIndex(where: { $0.id == id }) else { return }
        if case .renewing = installedApps[idx].renewalState { return }

        let appName = installedApps[idx].name
        let bundleID = installedApps[idx].bundleIdentifier
        let now = Date()
        lastRetryAction = { [weak self] in self?.renewApp(id: id) }

        // If no renewals are currently running, start a fresh aggregation batch.
        let hasRunning = trackedRenewals.values.contains { $0.isLoading }
        if !hasRunning {
            trackedRenewals.removeAll()
            trackedOrder.removeAll()
            batchLogs.removeAll()
            batchCapsuleID = UUID().uuidString
            batchStartedAt = now
        }

        activeTasks[id]?.cancel()
        installedApps[idx].renewalState = .renewing(progress: 0.25, stage: "正在续签...")
        trackedRenewals[id] = TrackedRenewal(
            id: id,
            name: appName,
            bundleID: bundleID,
            statusText: "准备材料…",
            tone: .active,
            isLoading: true,
            progress: 0.25,
            startedAt: now,
            endedAt: nil
        )
        if !trackedOrder.contains(id) {
            trackedOrder.append(id)
        }
        batchLogs.append(ArcaTaskLogEntry(timestamp: now, source: appName, message: "开始续签演示（\(bundleID)）"))
        batchLogs.append(ArcaTaskLogEntry(timestamp: now, source: appName, message: "检查本地证书与描述文件缓存"))
        rebuildAggregatedCapsule()

        activeTasks[id] = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 1_100_000_000)
            guard let self, !Task.isCancelled else { return }
            let t2 = Date()
            self.updateRenewal(id: id, state: .renewing(progress: 0.72, stage: "校验签名中..."))
            self.trackedRenewals[id]?.statusText = "校验签名中…"
            self.trackedRenewals[id]?.progress = 0.72
            self.batchLogs.append(ArcaTaskLogEntry(timestamp: t2, source: appName, message: "核验签名结构与包体完整性"))
            self.rebuildAggregatedCapsule()

            try? await Task.sleep(nanoseconds: 1_150_000_000)
            guard !Task.isCancelled else { return }
            let end = Date()
            self.updateRenewal(id: id, state: .succeeded(note: "演示完成 · 未真实签名"))
            self.trackedRenewals[id]?.statusText = "已完成"
            self.trackedRenewals[id]?.tone = .success
            self.trackedRenewals[id]?.isLoading = false
            self.trackedRenewals[id]?.progress = 1.0
            self.trackedRenewals[id]?.endedAt = end
            self.activeTasks.removeValue(forKey: id)
            self.batchLogs.append(ArcaTaskLogEntry(timestamp: end, source: appName, message: "续签演示完成"))
            self.rebuildAggregatedCapsule()

            try? await Task.sleep(nanoseconds: 1_800_000_000)
            guard !Task.isCancelled else { return }
            self.updateRenewal(id: id, state: .idle)
        }
    }

    private func rebuildAggregatedCapsule() {
        guard !isSimulatedFaultActive else {
            onChange?()
            return
        }
        let ordered = trackedOrder.compactMap { trackedRenewals[$0] }
        guard !ordered.isEmpty else {
            onChange?()
            return
        }

        let running = ordered.filter { $0.isLoading }
        let succeeded = ordered.filter { !$0.isLoading && $0.tone == .success }
        let failed = ordered.filter { !$0.isLoading && $0.tone == .error }
        let avgProgress = ordered.map(\.progress).reduce(0, +) / Double(ordered.count)

        let subItems: [ArcaCapsuleTaskItem] = ordered.map { item in
            ArcaCapsuleTaskItem(
                id: item.id,
                title: item.name,
                statusText: item.statusText,
                tone: item.tone,
                isLoading: item.isLoading,
                progress: item.progress,
                canCancel: item.isLoading
            )
        }

        if !running.isEmpty {
            let title: String
            let message: String
            let stageSummary: String
            if ordered.count == 1, let only = running.first {
                title = "续签 \(only.name)"
                message = "正在续签 \(only.name)..."
                stageSummary = only.statusText
            } else {
                title = "并行续签（\(ordered.count) 个应用）"
                if succeeded.isEmpty {
                    message = "正在续签 \(running.count) 个应用"
                } else {
                    message = "续签中 · \(succeeded.count)/\(ordered.count) 完成"
                }
                stageSummary = "\(running.count) 个进行中 · \(succeeded.count) 个已完成"
            }

            statusCapsule = ArcaStatusCapsuleModel(
                id: batchCapsuleID,
                title: title,
                message: message,
                stageSummary: stageSummary,
                tone: .active,
                isLoading: true,
                progress: avgProgress,
                startedAt: batchStartedAt,
                endedAt: nil,
                logs: batchLogs,
                subTasks: subItems,
                canCancel: true,
                canRetry: false,
                autoDismissAfter: nil
            )
        } else {
            let end = ordered.compactMap(\.endedAt).max() ?? Date()
            if !failed.isEmpty {
                statusCapsule = ArcaStatusCapsuleModel(
                    id: batchCapsuleID,
                    title: "并行续签结果",
                    message: "\(succeeded.count) 成功 · \(failed.count) 失败",
                    stageSummary: "部分未完成",
                    tone: .error,
                    isLoading: false,
                    progress: nil,
                    startedAt: batchStartedAt,
                    endedAt: end,
                    logs: batchLogs,
                    subTasks: subItems,
                    canCancel: false,
                    canRetry: true,
                    autoDismissAfter: nil
                )
            } else if succeeded.isEmpty {
                statusCapsule = ArcaStatusCapsuleModel(
                    id: batchCapsuleID,
                    title: "并行续签已取消",
                    message: "任务已取消",
                    stageSummary: "已取消",
                    tone: .active,
                    isLoading: false,
                    progress: nil,
                    startedAt: batchStartedAt,
                    endedAt: end,
                    logs: batchLogs,
                    subTasks: subItems,
                    canCancel: false,
                    canRetry: false,
                    autoDismissAfter: 1.6
                )
            } else if ordered.count == 1, let only = ordered.first {
                statusCapsule = ArcaStatusCapsuleModel(
                    id: batchCapsuleID,
                    title: "续签 \(only.name)",
                    message: "\(only.name) 续签演示完成",
                    stageSummary: "已完成",
                    tone: .success,
                    isLoading: false,
                    progress: 1.0,
                    startedAt: batchStartedAt,
                    endedAt: end,
                    logs: batchLogs,
                    subTasks: subItems,
                    canCancel: false,
                    canRetry: false,
                    autoDismissAfter: 1.8
                )
            } else {
                statusCapsule = ArcaStatusCapsuleModel(
                    id: batchCapsuleID,
                    title: "并行续签完成",
                    message: "已完成 \(succeeded.count) 个应用续签",
                    stageSummary: "全部完成 · \(succeeded.count)/\(ordered.count)",
                    tone: .success,
                    isLoading: false,
                    progress: 1.0,
                    startedAt: batchStartedAt,
                    endedAt: end,
                    logs: batchLogs,
                    subTasks: subItems,
                    canCancel: false,
                    canRetry: false,
                    autoDismissAfter: 1.8
                )
            }
        }
        onChange?()
    }

    func refreshAllApps() {
        guard !installedApps.isEmpty else { return }
        let ids = installedApps.map(\.id)
        for task in activeTasks.values { task.cancel() }
        activeTasks.removeAll()

        let taskID = UUID().uuidString
        let start = Date()
        lastRetryAction = { [weak self] in self?.refreshAllApps() }

        for idx in installedApps.indices {
            installedApps[idx].renewalState = .renewing(progress: 0.15, stage: "刷新状态中...")
        }
        var logs = [
            ArcaTaskLogEntry(timestamp: start, message: "开始刷新全部 \(ids.count) 个已安装应用状态（预览）"),
            ArcaTaskLogEntry(timestamp: start, message: "按到期时间顺序核验描述文件有效期..."),
        ]
        statusCapsule = ArcaStatusCapsuleModel(
            id: taskID,
            title: "刷新全部应用",
            message: "正在刷新 (0/\(ids.count))...",
            stageSummary: "进度 0/\(ids.count)",
            tone: .active,
            isLoading: true,
            progress: 0.15,
            startedAt: start,
            endedAt: nil,
            logs: logs,
            canCancel: true,
            canRetry: false,
            autoDismissAfter: nil
        )
        onChange?()

        activeTasks["__refresh__"] = Task { [weak self] in
            guard let self else { return }
            for (step, appID) in ids.enumerated() {
                try? await Task.sleep(nanoseconds: 900_000_000)
                guard !Task.isCancelled else { return }
                let now = Date()
                let appName = self.installedApps.first(where: { $0.id == appID })?.name ?? appID
                self.updateRenewal(id: appID, state: .idle)
                logs.append(ArcaTaskLogEntry(timestamp: now, message: "已刷新 \(appName) 有效期与状态（\(step + 1)/\(ids.count)）"))
                let isLast = (step + 1 == ids.count)
                let frac = Double(step + 1) / Double(ids.count)
                if !isLast && self.statusCapsule?.id == taskID {
                    self.statusCapsule = ArcaStatusCapsuleModel(
                        id: taskID,
                        title: "刷新全部应用",
                        message: "正在刷新 (\(step + 1)/\(ids.count))...",
                        stageSummary: "进度 \(step + 1)/\(ids.count)",
                        tone: .active,
                        isLoading: true,
                        progress: frac,
                        startedAt: start,
                        endedAt: nil,
                        logs: logs,
                        canCancel: true,
                        canRetry: false,
                        autoDismissAfter: nil
                    )
                    self.onChange?()
                }
            }
            if !self.isSimulatedFaultActive && self.statusCapsule?.id == taskID {
                let end = Date()
                logs.append(ArcaTaskLogEntry(timestamp: end, message: "全部 \(ids.count) 个应用状态刷新完成"))
                self.statusCapsule = ArcaStatusCapsuleModel(
                    id: taskID,
                    title: "刷新全部应用",
                    message: "全部应用状态已刷新",
                    stageSummary: "已完成 · \(ids.count)/\(ids.count)",
                    tone: .success,
                    isLoading: false,
                    progress: 1.0,
                    startedAt: start,
                    endedAt: end,
                    logs: logs,
                    canCancel: false,
                    canRetry: false,
                    autoDismissAfter: 1.8
                )
                self.onChange?()
            }
        }
    }

    func cancelSubTask(id: String) {
        activeTasks[id]?.cancel()
        activeTasks.removeValue(forKey: id)
        updateRenewal(id: id, state: .idle)
        if var item = trackedRenewals[id], item.isLoading {
            let now = Date()
            item.isLoading = false
            item.statusText = "已取消"
            item.tone = .active
            item.endedAt = now
            trackedRenewals[id] = item
            batchLogs.append(ArcaTaskLogEntry(timestamp: now, source: item.name, message: "用户已单独取消"))
            rebuildAggregatedCapsule()
        }
    }

    func cancelActiveTask() {
        for task in activeTasks.values { task.cancel() }
        activeTasks.removeAll()
        trackedRenewals.removeAll()
        trackedOrder.removeAll()
        for idx in installedApps.indices {
            if case .renewing = installedApps[idx].renewalState {
                installedApps[idx].renewalState = .idle
            }
        }
        if let current = statusCapsule, current.isLoading {
            let now = Date()
            statusCapsule = ArcaStatusCapsuleModel(
                id: current.id,
                title: current.title,
                message: "已取消",
                stageSummary: "已手动取消",
                tone: .active,
                isLoading: false,
                progress: current.progress,
                startedAt: current.startedAt,
                endedAt: now,
                logs: current.logs + [ArcaTaskLogEntry(timestamp: now, message: "用户已手动取消全部任务")],
                canCancel: false,
                canRetry: true,
                autoDismissAfter: 1.8
            )
            onChange?()
        }
    }

    func retryActiveTask() {
        lastRetryAction?()
    }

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

    private func updateRenewal(id: String, state: AppRenewalState) {
        guard let idx = installedApps.firstIndex(where: { $0.id == id }) else { return }
        installedApps[idx].renewalState = state
        onChange?()
    }
}
#endif
