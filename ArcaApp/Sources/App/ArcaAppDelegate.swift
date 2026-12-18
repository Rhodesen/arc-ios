import UIKit

@main
final class ArcaAppDelegate: UIResponder, UIApplicationDelegate {
    func application(
        _ application: UIApplication,
        didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil
    ) -> Bool {
        ArcaAutoRefreshManager.shared.registerBackgroundTask()
        ArcaAutoRefreshManager.shared.startMonitoring()
        return true
    }

    func application(
        _ application: UIApplication,
        configurationForConnecting connectingSceneSession: UISceneSession,
        options: UIScene.ConnectionOptions
    ) -> UISceneConfiguration {
        let config = UISceneConfiguration(name: "ArcaMainScene", sessionRole: connectingSceneSession.role)
        config.delegateClass = ArcaSceneDelegate.self
        return config
    }
}

final class ArcaSceneDelegate: UIResponder, UIWindowSceneDelegate {
    var window: UIWindow?
    private var coordinator: ArcaCoordinator?

    func scene(
        _ scene: UIScene,
        willConnectTo session: UISceneSession,
        options connectionOptions: UIScene.ConnectionOptions
    ) {
        guard let windowScene = scene as? UIWindowScene else { return }
        let environment = ArcaEnvironment.shared
        let coordinator = ArcaCoordinator(environment: environment)
        self.coordinator = coordinator

        let window = UIWindow(windowScene: windowScene)
        window.tintColor = ArcaTheme.accent
        window.overrideUserInterfaceStyle = environment.appearancePreference.userInterfaceStyle
        window.rootViewController = coordinator.makeRootViewController()
        window.makeKeyAndVisible()
        self.window = window

        // Synchronously capture security-scoped external URLs BEFORE returning to UIKit!
        if !connectionOptions.urlContexts.isEmpty {
            coordinator.enqueueExternalURLs(connectionOptions.urlContexts)
        }
    }

    func scene(_ scene: UIScene, openURLContexts URLContexts: Set<UIOpenURLContext>) {
        guard !URLContexts.isEmpty else { return }
        coordinator?.enqueueExternalURLs(URLContexts)
    }

    func sceneDidEnterBackground(_ scene: UIScene) {
        ArcaAutoRefreshManager.shared.scheduleBackgroundRefreshIfNeeded()
    }
}
