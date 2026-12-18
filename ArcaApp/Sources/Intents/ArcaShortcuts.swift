import AppIntents
import Foundation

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
/// - Awaits real loopback connection + real renewal completion so iOS Automations
///   (e.g., Turn on LocalDevVPN → Refresh All Apps → Turn off LocalDevVPN) finish reliably.
@available(iOS 16.0, *)
struct RefreshAllAppsIntent: AppIntent {
    static var title: LocalizedStringResource = "Refresh All Apps"
    static var description = IntentDescription("Refresh all sideloaded apps managed by Arca on this iPhone.")
    static var openAppWhenRun: Bool = true

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        let env = ArcaEnvironment.shared
        guard let engine = env.realEngine else {
            throw ArcaShortcutError.engineUnavailable
        }
        guard env.store.account.isSignedIn else {
            throw ArcaShortcutError.notSignedIn
        }
        guard env.store.deviceState.hasSavedPairing else {
            throw ArcaShortcutError.notPaired
        }

        let outcome = await engine.refreshAllAppsForShortcut()
        switch outcome {
        case .succeeded(let count):
            let msg = LocalizedStringResource("Refreshed \(count) app(s) successfully.")
            return .result(dialog: IntentDialog(msg))
        case .notSignedIn:
            throw ArcaShortcutError.notSignedIn
        case .notPaired:
            throw ArcaShortcutError.notPaired
        case .vpnNotConnected:
            throw ArcaShortcutError.vpnNotConnected
        case .sessionExpired:
            throw ArcaShortcutError.sessionExpired
        case .noRenewableApps:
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
