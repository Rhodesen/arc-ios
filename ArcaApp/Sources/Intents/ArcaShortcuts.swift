import AppIntents
import Foundation

/// Natural-language mode selector exposed directly inside iOS Shortcuts (`parameterSummary`).
@available(iOS 16.0, *)
enum ArcaShortcutRefreshMode: String, AppEnum {
    case autoRules
    case forceAll

    static var typeDisplayRepresentation = TypeDisplayRepresentation(name: "Refresh Mode")

    static var caseDisplayRepresentations: [ArcaShortcutRefreshMode: DisplayRepresentation] = [
        .autoRules: DisplayRepresentation(title: "Auto-Refresh Rules"),
        .forceAll: DisplayRepresentation(title: "Force Refresh All"),
    ]
}

/// Structured, localized Shortcuts errors (mirrors SideStore's explicit automation failure reporting).
@available(iOS 16.0, *)
enum ArcaShortcutError: Error, CustomLocalizedStringResourceConvertible, LocalizedError {
    case engineUnavailable
    case notSignedIn
    case notPaired
    case vpnNotConnected
    case sessionExpired
    case noRenewableApps
    case failed(detail: String)
    case partialFailure(succeeded: Int, failed: Int, detail: String)

    var localizedStringResource: LocalizedStringResource {
        switch self {
        case .engineUnavailable:
            return "The signing engine is not available in this build."
        case .notSignedIn:
            return "Sign in to your Apple Account in Arca before refreshing apps."
        case .notPaired:
            return "No device pairing file is configured. Open Arca Settings → Device Pairing first."
        case .vpnNotConnected:
            return "Unable to connect to the local loopback service. Turn on LocalDevVPN or Surge loopback and try again."
        case .sessionExpired:
            return "Your Apple Account session has expired. Open Arca and sign in again."
        case .noRenewableApps:
            return "No Arca-managed apps were found to refresh. Import and install an IPA through Arca first."
        case .failed(let detail):
            return "Failed to refresh apps: \(detail)"
        case .partialFailure(let succeeded, let failed, let detail):
            return "Refreshed \(succeeded) app(s), \(failed) failed (\(detail))."
        }
    }

    var errorDescription: String? {
        String(localized: localizedStringResource)
    }
}

/// Native iOS 16+ in-process Shortcut (`AppIntents`) for Arca.
/// - Zero extra Intents Extension, zero extra Bundle ID, zero extra App ID consumption.
/// - Follows system language automatically (`刷新全部应用` in Chinese / `Refresh All Apps` in English).
/// - Runs silently in background (`openAppWhenRun = false`) and honors Arca's Auto-Refresh policy
///   (remaining-days threshold, per-app whitelist, Wi-Fi/charging guards, and pending-retry queue).
@available(iOS 16.0, *)
struct RefreshAllAppsIntent: AppIntent {
    static var title: LocalizedStringResource = "Refresh All Apps"
    static var description = IntentDescription("Refresh all sideloaded apps managed by Arca on this iPhone.")
    static var openAppWhenRun: Bool = false

    @Parameter(title: "Mode", default: .autoRules)
    var mode: ArcaShortcutRefreshMode

    static var parameterSummary: some ParameterSummary {
        Summary("Refresh apps using \(\.$mode)")
    }

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        let outcome = await ArcaAutoRefreshManager.shared.runAutoRefresh(
            trigger: .shortcut,
            forceAll: mode == .forceAll
        )
        switch outcome {
        case .succeeded(let count, let skipped):
            if skipped > 0 {
                let msg = LocalizedStringResource("Refreshed \(count) app(s), skipped \(skipped) still valid.")
                return .result(dialog: IntentDialog(msg))
            }
            let msg = LocalizedStringResource("Refreshed \(count) app(s) successfully.")
            return .result(dialog: IntentDialog(msg))
        case .skippedFresh(let minDays):
            if let d = minDays {
                let msg = LocalizedStringResource("All apps still have plenty of time (shortest: \(d)d left). Skipped.")
                return .result(dialog: IntentDialog(msg))
            }
            return .result(dialog: IntentDialog("All apps are still within validity. Skipped."))
        case .deferredWaitingWiFi:
            return .result(dialog: IntentDialog("Waiting for Wi-Fi. Will auto-retry once connected or on next trigger."))
        case .deferredWaitingCharger:
            return .result(dialog: IntentDialog("Device is not charging. Will auto-retry when plugged in."))
        case .deferredDeviceLocked:
            return .result(dialog: IntentDialog("Device is locked. Will auto-retry after unlock."))
        case .disabled:
            return .result(dialog: IntentDialog("Auto-Refresh is turned off in Arca Settings."))
        case .engineUnavailable:
            throw ArcaShortcutError.engineUnavailable
        case .notSignedIn:
            throw ArcaShortcutError.notSignedIn
        case .notPaired:
            throw ArcaShortcutError.notPaired
        case .vpnNotConnected:
            throw ArcaShortcutError.vpnNotConnected
        case .sessionExpired:
            throw ArcaShortcutError.sessionExpired
        case .noEligibleApps:
            throw ArcaShortcutError.noRenewableApps
        case .partialFailure(let succeeded, let failed, let detail):
            throw ArcaShortcutError.partialFailure(succeeded: succeeded, failed: failed, detail: detail)
        case .failed(let detail):
            throw ArcaShortcutError.failed(detail: detail)
        }
    }
}

@available(iOS 16.0, *)
struct ArcaAppShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(
            intent: RefreshAllAppsIntent(),
            phrases: [
                "Refresh all apps with \(.applicationName)",
                "使用 \(.applicationName) 刷新全部应用",
                "用 \(.applicationName) 续签全部应用",
            ],
            shortTitle: "Refresh All Apps",
            systemImageName: "arrow.clockwise"
        )
    }
}
