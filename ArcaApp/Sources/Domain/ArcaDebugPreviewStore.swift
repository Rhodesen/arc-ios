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

    private var activeTasks: [String: Task<Void, Never>] = [:]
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
        let taskID = UUID().uuidString
        let start = Date()
        lastRetryAction = { [weak self] in self?.renewApp(id: id) }

        activeTasks[id]?.cancel()
        installedApps[idx].renewalState = .renewing(progress: 0.25, stage: "正在续签...")
        var logs = [
            ArcaTaskLogEntry(timestamp: start, message: "开始 \(appName)（\(bundleID)）续签演示"),
            ArcaTaskLogEntry(timestamp: start, message: "检查本地证书与描述文件缓存（未真实写入）"),
        ]
        statusCapsule = ArcaStatusCapsuleModel(
            id: taskID,
            title: "续签 \(appName)",
            message: "正在续签 \(appName)...",
            stageSummary: "阶段 1/3 · 准备材料",
            tone: .active,
            isLoading: true,
            progress: 0.28,
            startedAt: start,
            endedAt: nil,
            logs: logs,
            canCancel: true,
            canRetry: false,
            autoDismissAfter: nil
        )
        onChange?()

        activeTasks[id] = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 950_000_000)
            guard let self, !Task.isCancelled else { return }
            let t2 = Date()
            logs.append(ArcaTaskLogEntry(timestamp: t2, message: "正在核验签名结构与包体完整性（预览演示）"))
            self.updateRenewal(id: id, state: .renewing(progress: 0.72, stage: "校验签名中..."))
            if self.statusCapsule?.id == taskID {
                self.statusCapsule = ArcaStatusCapsuleModel(
                    id: taskID,
                    title: "续签 \(appName)",
                    message: "正在校验 \(appName)...",
                    stageSummary: "阶段 2/3 · 完整性校验",
                    tone: .active,
                    isLoading: true,
                    progress: 0.72,
                    startedAt: start,
                    endedAt: nil,
                    logs: logs,
                    canCancel: true,
                    canRetry: false,
                    autoDismissAfter: nil
                )
            }
            self.onChange?()

            try? await Task.sleep(nanoseconds: 1_000_000_000)
            guard !Task.isCancelled else { return }
            let end = Date()
            logs.append(ArcaTaskLogEntry(timestamp: end, message: "界面交互演示完成（正式模式接入真实 P05/P06 后生效）"))
            self.updateRenewal(id: id, state: .succeeded(note: "演示完成 · 未真实签名"))
            if !self.isSimulatedFaultActive && self.statusCapsule?.id == taskID {
                self.statusCapsule = ArcaStatusCapsuleModel(
                    id: taskID,
                    title: "续签 \(appName)",
                    message: "\(appName) 续签演示完成",
                    stageSummary: "阶段 3/3 · 已完成",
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

    func cancelActiveTask() {
        for task in activeTasks.values { task.cancel() }
        activeTasks.removeAll()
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
                logs: current.logs + [ArcaTaskLogEntry(timestamp: now, message: "用户已手动取消当前任务")],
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
