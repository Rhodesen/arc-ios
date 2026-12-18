import AppIntents
import Foundation

/// Native iOS 16+ in-process Shortcut (`AppIntents`) for Arca.
/// Zero extra Intents Extension, zero extra Bundle ID, zero extra App ID consumption.
/// Enables Apple Shortcuts Personal Automations (e.g., auto-enable VPN → Refresh All Arca Apps).
@available(iOS 16.0, *)
struct RefreshAllAppsIntent: AppIntent {
    static var title: LocalizedStringResource = "刷新全部应用"
    static var description = IntentDescription("使用 Arca 续签本机所有受管理的侧载应用（需已登录 Apple 账户并开启本机回环）。")
    static var openAppWhenRun: Bool = true

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        let env = ArcaEnvironment.shared
        guard env.store.account.isSignedIn else {
            return .result(dialog: "请先在 Arca 中登录 Apple 账户后再刷新应用。")
        }
        guard env.store.deviceState.hasSavedPairing else {
            return .result(dialog: "尚未配置本机设备配对记录，请先前往 Arca 设置完成设备配对。")
        }
        env.store.refreshAllApps()
        return .result(dialog: "已开始在 Arca 中刷新全部应用，可在顶部状态胶囊查看进度。")
    }
}

@available(iOS 16.0, *)
struct ArcaAppShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(
            intent: RefreshAllAppsIntent(),
            phrases: [
                "使用 \(.applicationName) 刷新全部应用",
                "用 \(.applicationName) 续签全部应用",
                "Refresh all apps with \(.applicationName)",
            ],
            shortTitle: "刷新全部应用",
            systemImageName: "arrow.clockwise"
        )
    }
}
