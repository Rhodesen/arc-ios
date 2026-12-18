import BackgroundTasks
import Foundation
import Network
import UIKit
import UserNotifications

// MARK: - Auto-Refresh Models (Persisted in UserDefaults, Zero Extra App IDs)

enum ArcaAutoRefreshFrequency: String, Codable, CaseIterable, Sendable {
    case always
    case daily
    case everyThreeDays
    case custom

    var localizedTitle: String {
        switch self {
        case .always: return L("Every Time")
        case .daily: return L("Once a Day")
        case .everyThreeDays: return L("Every 3 Days")
        case .custom: return L("Custom Days")
        }
    }

    func thresholdDays(customDays: Int) -> Int? {
        switch self {
        case .always: return nil
        case .daily: return 6
        case .everyThreeDays: return 4
        case .custom: return min(max(customDays, 1), 6)
        }
    }
}

enum ArcaAutoRefreshNotificationPolicy: String, Codable, CaseIterable, Sendable {
    case failuresAndExpiring
    case always
    case off

    var localizedTitle: String {
        switch self {
        case .failuresAndExpiring: return L("Failures & Expiring Only")
        case .always: return L("Every Run")
        case .off: return L("Off")
        }
    }
}

enum ArcaAutoRefreshRunStatus: String, Codable, Sendable {
    case succeeded
    case skippedFresh
    case deferredWaitingWiFi
    case deferredWaitingCharger
    case deferredDeviceLocked
    case failed
}

enum ArcaAutoRefreshTrigger: String, Sendable {
    case shortcut
    case backgroundTask
    case wifiRecovery
    case unlockRecovery
    case manualTest
}

struct ArcaAutoRefreshSettings: Codable, Equatable, Sendable {
    var isEnabled: Bool = true
    var frequency: ArcaAutoRefreshFrequency = .custom
    var customThresholdDays: Int = 3
    var wifiOnly: Bool = false
    var chargingOnly: Bool = false
    var autoRetryOnFailure: Bool = true
    var notificationPolicy: ArcaAutoRefreshNotificationPolicy = .failuresAndExpiring
    var excludedBundleIDs: [String] = []
    var expiryReminderEnabled: Bool = true
    var expiryReminderLeadHours: Int = 24

    enum CodingKeys: String, CodingKey {
        case isEnabled, frequency, customThresholdDays, wifiOnly, chargingOnly
        case autoRetryOnFailure, notificationPolicy, excludedBundleIDs
        case expiryReminderEnabled, expiryReminderLeadHours
    }

    init() {}

    // Keep the original defaults for fields absent from legacy saved preferences.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        isEnabled = try c.decodeIfPresent(Bool.self, forKey: .isEnabled) ?? true
        frequency = try c.decodeIfPresent(ArcaAutoRefreshFrequency.self, forKey: .frequency) ?? .daily
        customThresholdDays = try c.decodeIfPresent(Int.self, forKey: .customThresholdDays) ?? 5
        wifiOnly = try c.decodeIfPresent(Bool.self, forKey: .wifiOnly) ?? true
        chargingOnly = try c.decodeIfPresent(Bool.self, forKey: .chargingOnly) ?? false
        autoRetryOnFailure = try c.decodeIfPresent(Bool.self, forKey: .autoRetryOnFailure) ?? true
        notificationPolicy = try c.decodeIfPresent(ArcaAutoRefreshNotificationPolicy.self, forKey: .notificationPolicy) ?? .failuresAndExpiring
        excludedBundleIDs = try c.decodeIfPresent([String].self, forKey: .excludedBundleIDs) ?? []
        expiryReminderEnabled = try c.decodeIfPresent(Bool.self, forKey: .expiryReminderEnabled) ?? false
        expiryReminderLeadHours = try c.decodeIfPresent(Int.self, forKey: .expiryReminderLeadHours) ?? 24
    }

    var effectiveThresholdDays: Int? {
        frequency.thresholdDays(customDays: customThresholdDays)
    }

    var excludedSet: Set<String> {
        Set(excludedBundleIDs)
    }

    var timingLabel: String {
        effectiveThresholdDays.map { L("≤ %lldd", $0) } ?? L("Every Time")
    }

    var compactSettingsLabel: String {
        guard isEnabled else { return L("Off") }
        return timingLabel
    }
}

struct ArcaAutoRefreshRunRecord: Codable, Equatable, Sendable {
    let timestamp: Date
    let status: ArcaAutoRefreshRunStatus
    let refreshedCount: Int
    let skippedCount: Int
    let failedCount: Int
    let summary: String
}

enum ArcaAutoRefreshOutcome: Sendable, Equatable {
    case disabled
    case engineUnavailable
    case notSignedIn
    case notPaired
    case deferredDeviceLocked
    case deferredWaitingWiFi
    case deferredWaitingCharger
    case skippedFresh(minDays: Int?)
    case noEligibleApps
    case succeeded(count: Int, skipped: Int)
    case vpnNotConnected
    case sessionExpired
    case partialFailure(succeeded: Int, failed: Int, detail: String)
    case failed(detail: String)
}

// Retain counts only. Error details and app names do not belong in the history.
struct ArcaRunSummary: Codable, Sendable {
    let timestamp: Date
    let status: ArcaAutoRefreshRunStatus
    let refreshed: Int
    let skipped: Int
    let failed: Int

    init(_ record: ArcaAutoRefreshRunRecord) {
        timestamp = record.timestamp
        status = record.status
        refreshed = record.refreshedCount
        skipped = record.skippedCount
        failed = record.failedCount
    }
}

// MARK: - Central Auto-Refresh Manager (Wi-Fi Monitor + Pending Retry + BGAppRefresh + Notifications)

@MainActor
final class ArcaAutoRefreshManager {
    static let shared = ArcaAutoRefreshManager()

    static var backgroundTaskIdentifier: String {
        "\(Bundle.main.bundleIdentifier ?? "com.arca.app").autorefresh"
    }

    private static let settingsKey = "arca.autorefresh.settings.v1"
    private static let historyKey = "arca.autorefresh.history.v1"
    private(set) var runHistory: [ArcaRunSummary] = []
    private static let lastRunKey = "arca.autorefresh.lastRun.v1"
    private static let pendingRetryKey = "arca.autorefresh.pendingRetry.v1"
    private static let pendingReasonKey = "arca.autorefresh.pendingReason.v1"

    private(set) var settings: ArcaAutoRefreshSettings
    private(set) var lastRun: ArcaAutoRefreshRunRecord?
    private(set) var pendingRetry: Bool
    private(set) var pendingRetryReason: String?
    private(set) var isRunning: Bool = false
    private(set) var isOnWiFi: Bool = false
    private(set) var notificationAuthStatus: UNAuthorizationStatus = .notDetermined

    private var observers: [UUID: () -> Void] = [:]
    private var pathMonitor: NWPathMonitor?
    private let pathQueue = DispatchQueue(label: "com.arca.autorefresh.netpath", qos: .utility)
    private var hasRegisteredBGTask = false
    private var hasStartedMonitoring = false
    private var lastAutoRetryAttemptAt: Date = .distantPast
    private var lastKnownWiFiState: Bool? = nil

    private init() {
        let ud = UserDefaults.standard
        if let data = ud.data(forKey: Self.settingsKey),
           let decoded = try? JSONDecoder().decode(ArcaAutoRefreshSettings.self, from: data) {
            self.settings = decoded
        } else {
            self.settings = ArcaAutoRefreshSettings()
        }
        if let data = ud.data(forKey: Self.lastRunKey),
           let decoded = try? JSONDecoder().decode(ArcaAutoRefreshRunRecord.self, from: data) {
            self.lastRun = decoded
        } else {
            self.lastRun = nil
        }
        self.pendingRetry = ud.bool(forKey: Self.pendingRetryKey)
        self.pendingRetryReason = ud.string(forKey: Self.pendingReasonKey)
        if let data = ud.data(forKey: Self.historyKey),
           let entries = try? JSONDecoder().decode([ArcaRunSummary].self, from: data) {
            runHistory = Array(entries.prefix(30))
        }
        if let lastRun, runHistory.first?.timestamp != lastRun.timestamp {
            runHistory = Array(([ArcaRunSummary(lastRun)] + runHistory).prefix(30))
        }
    }

    // MARK: - Observation

    @discardableResult
    func addObserver(_ handler: @escaping () -> Void) -> UUID {
        let id = UUID()
        observers[id] = handler
        return id
    }

    func removeObserver(_ id: UUID) {
        observers.removeValue(forKey: id)
    }

    private func notifyChange() {
        for handler in observers.values {
            handler()
        }
    }

    // MARK: - Settings Mutation

    func updateSettings(_ mutate: (inout ArcaAutoRefreshSettings) -> Void) {
        var next = settings
        mutate(&next)
        next.customThresholdDays = min(max(next.customThresholdDays, 1), 6)
        guard next != settings else { return }
        settings = next
        if let data = try? JSONEncoder().encode(next) {
            UserDefaults.standard.set(data, forKey: Self.settingsKey)
        }
        if !next.isEnabled || !next.autoRetryOnFailure {
            clearPendingRetry()
        }
        scheduleBackgroundRefreshIfNeeded()
        notifyChange()
    }

    func toggleAppIncluded(bundleID: String) {
        updateSettings { s in
            var set = Set(s.excludedBundleIDs)
            if set.contains(bundleID) {
                set.remove(bundleID)
            } else {
                set.insert(bundleID)
            }
            s.excludedBundleIDs = Array(set).sorted()
        }
    }

    func includeAllApps() {
        updateSettings { $0.excludedBundleIDs = [] }
    }

    var settingsBadgeText: String {
        if pendingRetry && settings.isEnabled {
            return L("Retry Pending")
        }
        return settings.compactSettingsLabel
    }

    var notificationsBadgeText: String {
        if notificationAuthStatus == .denied && (settings.expiryReminderEnabled || settings.notificationPolicy != .off) {
            return L("System Disabled")
        }
        if settings.expiryReminderEnabled || settings.notificationPolicy != .off {
            return L("On")
        }
        return L("Off")
    }

    private(set) var scheduledExpiryReminderCount: Int = 0

    func rescheduleExpiryReminders(for apps: [InstalledAppItem]) {
        let center = UNUserNotificationCenter.current()
        center.getPendingNotificationRequests { [weak self] requests in
            let oldIDs = requests.map(\.identifier).filter { $0.hasPrefix("arca.expiry.") }
            if !oldIDs.isEmpty {
                center.removePendingNotificationRequests(withIdentifiers: oldIDs)
            }
            Task { @MainActor [weak self] in
                guard let self else { return }
                guard self.settings.expiryReminderEnabled else {
                    self.scheduledExpiryReminderCount = 0
                    self.notifyChange()
                    return
                }
                let leadHours = self.settings.expiryReminderLeadHours
                let leadSeconds = TimeInterval(leadHours * 3600)
                let leadLabel: String
                switch leadHours {
                case 48: leadLabel = L("2 days")
                case 24: leadLabel = L("1 day")
                default: leadLabel = L("%lld hours", leadHours)
                }

                let now = Date()
                var count = 0
                for app in apps {
                    guard case .expirationDate(let expDate) = app.validitySource else { continue }
                    let fireDate = expDate.addingTimeInterval(-leadSeconds)
                    guard fireDate > now.addingTimeInterval(60) else { continue }

                    let content = UNMutableNotificationContent()
                    content.title = L("App Expiring Soon")
                    content.body = L("%@ will expire in %@. Open Arca to refresh it.", app.name, leadLabel)
                    content.sound = .default

                    let comps = Calendar.current.dateComponents([.year, .month, .day, .hour, .minute], from: fireDate)
                    let trigger = UNCalendarNotificationTrigger(dateMatching: comps, repeats: false)
                    let req = UNNotificationRequest(
                        identifier: "arca.expiry.\(app.id)",
                        content: content,
                        trigger: trigger
                    )
                    center.add(req, withCompletionHandler: nil)
                    count += 1
                }
                self.scheduledExpiryReminderCount = count
                self.notifyChange()
            }
        }
    }

    // MARK: - Lifecycle, Network & Background Task Hooks

    func registerBackgroundTask() {
        guard !hasRegisteredBGTask else { return }
        hasRegisteredBGTask = true
        BGTaskScheduler.shared.register(forTaskWithIdentifier: Self.backgroundTaskIdentifier, using: nil) { task in
            guard let refreshTask = task as? BGAppRefreshTask else {
                task.setTaskCompleted(success: false)
                return
            }
            Task { @MainActor in
                await ArcaAutoRefreshManager.shared.handleBackgroundTask(refreshTask)
            }
        }
    }

    func startMonitoring() {
        guard !hasStartedMonitoring else { return }
        hasStartedMonitoring = true

        refreshNotificationAuthorizationStatus()

        let monitor = NWPathMonitor()
        monitor.pathUpdateHandler = { [weak self] path in
            let wifi = path.status == .satisfied && path.usesInterfaceType(.wifi)
            Task { @MainActor [weak self] in
                guard let self else { return }
                let previous = self.lastKnownWiFiState
                self.lastKnownWiFiState = wifi
                self.isOnWiFi = wifi
                if wifi && (previous == false || previous == nil) {
                    self.attemptPendingRetryIfEligible(trigger: .wifiRecovery)
                }
            }
        }
        monitor.start(queue: pathQueue)
        self.pathMonitor = monitor

        NotificationCenter.default.addObserver(
            forName: UIApplication.protectedDataDidBecomeAvailableNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                self?.attemptPendingRetryIfEligible(trigger: .unlockRecovery)
            }
        }

        NotificationCenter.default.addObserver(
            forName: UIApplication.didBecomeActiveNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                self?.refreshNotificationAuthorizationStatus()
                self?.attemptPendingRetryIfEligible(trigger: .wifiRecovery)
            }
        }
    }

    func scheduleBackgroundRefreshIfNeeded() {
        guard settings.isEnabled else {
            BGTaskScheduler.shared.cancel(taskRequestWithIdentifier: Self.backgroundTaskIdentifier)
            return
        }
        let req = BGAppRefreshTaskRequest(identifier: Self.backgroundTaskIdentifier)
        // Pending retry asks iOS to wake sooner (30 min); routine background check every 6 hours.
        req.earliestBeginDate = Date(timeIntervalSinceNow: pendingRetry ? 1800 : 21_600)
        try? BGTaskScheduler.shared.submit(req)
    }

    private func handleBackgroundTask(_ task: BGAppRefreshTask) async {
        scheduleBackgroundRefreshIfNeeded()
        let completionLock = NSLock()
        var completed = false

        func finishOnce(success: Bool) {
            completionLock.lock()
            let shouldFinish = !completed
            completed = true
            completionLock.unlock()
            if shouldFinish {
                task.setTaskCompleted(success: success)
            }
        }

        task.expirationHandler = {
            Task { @MainActor in
                ArcaEnvironment.shared.store.cancelActiveTask()
            }
            finishOnce(success: false)
        }

        let outcome = await runAutoRefresh(trigger: .backgroundTask, forceAll: false)
        switch outcome {
        case .succeeded, .skippedFresh, .noEligibleApps, .disabled:
            finishOnce(success: true)
        default:
            finishOnce(success: false)
        }
    }

    func clearAccountScopedState() {
        clearPendingRetry()
        updateSettings { s in
            s.excludedBundleIDs = []
        }
        let center = UNUserNotificationCenter.current()
        center.getPendingNotificationRequests { requests in
            let ids = requests.map(\.identifier).filter { $0.hasPrefix("arca.expiry.") }
            if !ids.isEmpty {
                center.removePendingNotificationRequests(withIdentifiers: ids)
            }
        }
        scheduledExpiryReminderCount = 0
        notifyChange()
    }

    func attemptPendingRetryIfEligible(trigger: ArcaAutoRefreshTrigger) {
        guard pendingRetry,
              settings.isEnabled,
              settings.autoRetryOnFailure,
              !isRunning,
              UIApplication.shared.isProtectedDataAvailable,
              Date().timeIntervalSince(lastAutoRetryAttemptAt) >= 60 else { return }
        if settings.wifiOnly && !isOnWiFi { return }
        if settings.chargingOnly && !isDeviceChargingNow() { return }

        let env = ArcaEnvironment.shared
        guard env.realEngine != nil,
              env.store.account.isSignedIn,
              env.store.deviceState.hasSavedPairing else { return }

        lastAutoRetryAttemptAt = Date()
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 1_500_000_000)
            guard self.pendingRetry, !self.isRunning else { return }
            _ = await self.runAutoRefresh(trigger: trigger, forceAll: false)
        }
    }

    // MARK: - Notifications (On-Demand Permission)

    func refreshNotificationAuthorizationStatus() {
        UNUserNotificationCenter.current().getNotificationSettings { settings in
            let status = settings.authorizationStatus
            Task { @MainActor [weak self] in
                self?.notificationAuthStatus = status
                self?.notifyChange()
            }
        }
    }

    func requestNotificationPermissionIfNeeded(completion: (@MainActor (Bool) -> Void)? = nil) {
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { granted, _ in
            Task { @MainActor [weak self] in
                self?.refreshNotificationAuthorizationStatus()
                completion?(granted)
            }
        }
    }

    private func postLocalNotificationIfNeeded(
        record: ArcaAutoRefreshRunRecord,
        minRemainingDays: Int?
    ) {
        guard settings.notificationPolicy != .off else { return }
        let isUrgentExpiry = (minRemainingDays ?? 99) <= 2

        let shouldSend: Bool
        let title: String
        switch record.status {
        case .succeeded:
            shouldSend = (settings.notificationPolicy == .always)
            title = L("Apps Refreshed")
        case .skippedFresh:
            shouldSend = false
            title = ""
        case .deferredWaitingWiFi, .deferredWaitingCharger, .deferredDeviceLocked:
            // Stay silent while plenty of validity remains; alert immediately if <= 2 days left!
            shouldSend = isUrgentExpiry
            title = L("Auto-Refresh Deferred")
        case .failed:
            shouldSend = true
            title = L("Auto-Refresh Failed")
        }
        guard shouldSend else { return }

        let content = UNMutableNotificationContent()
        content.title = title
        // Never leak raw installd / device details onto the lock screen.
        if record.status == .failed {
            content.body = L("Some apps could not be refreshed automatically. Open Arca to review.")
        } else {
            content.body = ArcaDiagnosticRedactor.redact(record.summary)
        }
        content.sound = (record.status == .failed || isUrgentExpiry) ? .default : nil

        let req = UNNotificationRequest(
            identifier: "arca.autorefresh.\(UUID().uuidString.prefix(8))",
            content: content,
            trigger: nil
        )
        UNUserNotificationCenter.current().add(req, withCompletionHandler: nil)
    }

    // MARK: - Live Pre-Check Helpers

    private func probeWiFiNow() async -> Bool {
        if hasStartedMonitoring && lastKnownWiFiState != nil {
            return isOnWiFi
        }
        return await withCheckedContinuation { continuation in
            let monitor = NWPathMonitor()
            let queue = DispatchQueue(label: "com.arca.autorefresh.probe", qos: .userInitiated)
            let lock = NSLock()
            var resumed = false

            func finish(_ value: Bool) {
                lock.lock()
                if resumed {
                    lock.unlock()
                    return
                }
                resumed = true
                lock.unlock()
                monitor.cancel()
                continuation.resume(returning: value)
            }

            monitor.pathUpdateHandler = { path in
                let wifi = path.status == .satisfied && path.usesInterfaceType(.wifi)
                finish(wifi)
            }
            monitor.start(queue: queue)
            queue.asyncAfter(deadline: .now() + 0.45) {
                finish(false)
            }
        }
    }

    private func isDeviceChargingNow() -> Bool {
        let device = UIDevice.current
        let prev = device.isBatteryMonitoringEnabled
        device.isBatteryMonitoringEnabled = true
        let state = device.batteryState
        if !prev {
            device.isBatteryMonitoringEnabled = false
        }
        return state == .charging || state == .full
    }

    // MARK: - Forecast Helper for UI

    func shortestRemainingApp(in apps: [InstalledAppItem]) -> (name: String, days: Int)? {
        let excluded = settings.excludedSet
        let active = apps.filter { !excluded.contains($0.id) }
        var best: (String, Int)? = nil
        for app in active {
            switch app.validityStatus() {
            case .expired:
                return (app.name, 0)
            case .expiringSoon(let d), .valid(let d):
                if best == nil || d < best!.1 {
                    best = (app.name, d)
                }
            case .unknown:
                break
            }
        }
        return best
    }

    func dueAppCount(in apps: [InstalledAppItem]) -> Int {
        let excluded = settings.excludedSet
        let threshold = settings.effectiveThresholdDays
        return apps.filter { app in
            guard !excluded.contains(app.id) else { return false }
            guard let threshold else { return true }
            switch app.validityStatus() {
            case .expired, .unknown:
                return true
            case .expiringSoon(let d), .valid(let d):
                return d <= threshold
            }
        }.count
    }

    // MARK: - Core Auto-Refresh Execution

    func runAutoRefresh(
        trigger: ArcaAutoRefreshTrigger,
        forceAll: Bool
    ) async -> ArcaAutoRefreshOutcome {
        if isRunning {
            return .failed(detail: L("Another refresh is already in progress."))
        }
        // Shortcuts ("Refresh All Apps") should ALWAYS execute when triggered, matching SideStore,
        // even if the in-app periodic Auto-Refresh master switch is off.
        if !forceAll && !settings.isEnabled && trigger != .manualTest && trigger != .shortcut {
            return .disabled
        }

        var bgTaskID: UIBackgroundTaskIdentifier = .invalid
        bgTaskID = UIApplication.shared.beginBackgroundTask(withName: "ArcaAutoRefresh") {
            if bgTaskID != .invalid {
                UIApplication.shared.endBackgroundTask(bgTaskID)
                bgTaskID = .invalid
            }
        }

        isRunning = true
        notifyChange()
        defer {
            isRunning = false
            scheduleBackgroundRefreshIfNeeded()
            notifyChange()
            if bgTaskID != .invalid {
                UIApplication.shared.endBackgroundTask(bgTaskID)
                bgTaskID = .invalid
            }
        }

        let env = ArcaEnvironment.shared
        guard let engine = env.realEngine else {
            return .engineUnavailable
        }

        let cachedMinDays = shortestRemainingApp(in: env.store.installedApps)?.days

        // 1. Keychain protection check (device locked -> defer honestly instead of reporting false sign-out)
        if !UIApplication.shared.isProtectedDataAvailable {
            let reason = L("Device is locked. Will auto-retry after unlock.")
            markPendingRetryIfEnabled(reason: reason)
            let rec = saveRunRecord(
                status: .deferredDeviceLocked,
                refreshed: 0,
                skipped: 0,
                failed: 0,
                summary: reason
            )
            postLocalNotificationIfNeeded(record: rec, minRemainingDays: cachedMinDays)
            return .deferredDeviceLocked
        }

        // 2. Wi-Fi condition check (before any network calls)
        if !forceAll && settings.wifiOnly {
            let onWiFi = await probeWiFiNow()
            if !onWiFi {
                let reason = L("Waiting for Wi-Fi. Will auto-retry once connected or on next trigger.")
                markPendingRetryIfEnabled(reason: reason)
                let rec = saveRunRecord(
                    status: .deferredWaitingWiFi,
                    refreshed: 0,
                    skipped: 0,
                    failed: 0,
                    summary: reason
                )
                postLocalNotificationIfNeeded(record: rec, minRemainingDays: cachedMinDays)
                return .deferredWaitingWiFi
            }
        }

        // 3. Charging condition check
        if !forceAll && settings.chargingOnly && !isDeviceChargingNow() {
            let reason = L("Device is not charging. Will auto-retry when plugged in.")
            markPendingRetryIfEnabled(reason: reason)
            let rec = saveRunRecord(
                status: .deferredWaitingCharger,
                refreshed: 0,
                skipped: 0,
                failed: 0,
                summary: reason
            )
            postLocalNotificationIfNeeded(record: rec, minRemainingDays: cachedMinDays)
            return .deferredWaitingCharger
        }

        // 4. Account & pairing preconditions
        guard env.store.account.isSignedIn else {
            let reason = L("Sign in to your Apple Account in Arca before refreshing apps.")
            let rec = saveRunRecord(status: .failed, refreshed: 0, skipped: 0, failed: 0, summary: reason)
            postLocalNotificationIfNeeded(record: rec, minRemainingDays: cachedMinDays)
            return .notSignedIn
        }
        guard env.store.deviceState.hasSavedPairing else {
            let reason = L("No device pairing file is configured. Open Arca Settings → Device Pairing first.")
            let rec = saveRunRecord(status: .failed, refreshed: 0, skipped: 0, failed: 0, summary: reason)
            postLocalNotificationIfNeeded(record: rec, minRemainingDays: cachedMinDays)
            return .notPaired
        }

        // 5. Execute real engine refresh with frequency threshold + per-app whitelist
        // Always respect user-excluded apps even during manual/Shortcut "Refresh All" runs.
        let thresholdDays = forceAll ? nil : settings.effectiveThresholdDays
        let excludedIDs = settings.excludedSet

        let outcome = await engine.refreshAppsForAutoRefresh(
            thresholdDays: thresholdDays,
            excludedBundleIDs: excludedIDs
        )

        let freshMinDays = shortestRemainingApp(in: env.store.installedApps)?.days ?? cachedMinDays

        switch outcome {
        case .succeeded(let count, let skipped):
            clearPendingRetry()
            let summary = skipped > 0
                ? L("Refreshed %lld app(s), skipped %lld still valid.", count, skipped)
                : L("Refreshed %lld app(s) successfully.", count)
            let rec = saveRunRecord(
                status: .succeeded,
                refreshed: count,
                skipped: skipped,
                failed: 0,
                summary: summary
            )
            postLocalNotificationIfNeeded(record: rec, minRemainingDays: freshMinDays)
            return outcome

        case .skippedFresh(let minDays):
            clearPendingRetry()
            let summary: String
            if let d = minDays {
                summary = L("All apps still have plenty of time (shortest: %lldd left). Skipped.", d)
            } else {
                summary = L("All apps are still within validity. Skipped.")
            }
            _ = saveRunRecord(
                status: .skippedFresh,
                refreshed: 0,
                skipped: env.store.installedApps.count,
                failed: 0,
                summary: summary
            )
            return outcome

        case .noEligibleApps:
            clearPendingRetry()
            let summary = L("No eligible apps to refresh.")
            _ = saveRunRecord(status: .skippedFresh, refreshed: 0, skipped: 0, failed: 0, summary: summary)
            return outcome

        case .vpnNotConnected:
            let summary = L("Unable to connect to the local loopback service. Turn on LocalDevVPN or Surge loopback and try again.")
            markPendingRetryIfEnabled(reason: summary)
            let rec = saveRunRecord(status: .failed, refreshed: 0, skipped: 0, failed: 1, summary: summary)
            postLocalNotificationIfNeeded(record: rec, minRemainingDays: freshMinDays)
            return outcome

        case .sessionExpired:
            let summary = L("Your Apple Account session has expired. Open Arca and sign in again.")
            let rec = saveRunRecord(status: .failed, refreshed: 0, skipped: 0, failed: 1, summary: summary)
            postLocalNotificationIfNeeded(record: rec, minRemainingDays: freshMinDays)
            return outcome

        case .partialFailure(let succeeded, let failed, let detail):
            let summary = L("Refreshed %lld app(s), %lld failed (%@).", succeeded, failed, detail)
            markPendingRetryIfEnabled(reason: summary)
            let rec = saveRunRecord(status: .failed, refreshed: succeeded, skipped: 0, failed: failed, summary: summary)
            postLocalNotificationIfNeeded(record: rec, minRemainingDays: freshMinDays)
            return outcome

        case .failed(let detail):
            let summary = L("Failed to refresh apps: %@", detail)
            markPendingRetryIfEnabled(reason: summary)
            let rec = saveRunRecord(status: .failed, refreshed: 0, skipped: 0, failed: 1, summary: summary)
            postLocalNotificationIfNeeded(record: rec, minRemainingDays: freshMinDays)
            return outcome

        default:
            return outcome
        }
    }

    // MARK: - Persistence Helpers

    private func markPendingRetryIfEnabled(reason: String) {
        guard settings.isEnabled, settings.autoRetryOnFailure else { return }
        pendingRetry = true
        pendingRetryReason = reason
        UserDefaults.standard.set(true, forKey: Self.pendingRetryKey)
        UserDefaults.standard.set(reason, forKey: Self.pendingReasonKey)
    }

    private func clearPendingRetry() {
        pendingRetry = false
        pendingRetryReason = nil
        UserDefaults.standard.set(false, forKey: Self.pendingRetryKey)
        UserDefaults.standard.removeObject(forKey: Self.pendingReasonKey)
    }

    @discardableResult
    private func saveRunRecord(
        status: ArcaAutoRefreshRunStatus,
        refreshed: Int,
        skipped: Int,
        failed: Int,
        summary: String
    ) -> ArcaAutoRefreshRunRecord {
        let record = ArcaAutoRefreshRunRecord(
            timestamp: Date(),
            status: status,
            refreshedCount: refreshed,
            skippedCount: skipped,
            failedCount: failed,
            summary: summary
        )
        lastRun = record
        runHistory = Array(([ArcaRunSummary(record)] + runHistory).prefix(30))
        if let history = try? JSONEncoder().encode(runHistory) {
            UserDefaults.standard.set(history, forKey: Self.historyKey)
        }
        if let data = try? JSONEncoder().encode(record) {
            UserDefaults.standard.set(data, forKey: Self.lastRunKey)
        }
        return record
    }
}
