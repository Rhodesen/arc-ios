import UIKit

@main
final class ArcaAppDelegate: UIResponder, UIApplicationDelegate {
    func application(
        _ application: UIApplication,
        didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil
    ) -> Bool {
        true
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
        let environment = ArcaEnvironment()
        let coordinator = ArcaCoordinator(environment: environment)
        self.coordinator = coordinator

        let window = UIWindow(windowScene: windowScene)
        window.tintColor = ArcaTheme.accent
        window.overrideUserInterfaceStyle = environment.appearancePreference.userInterfaceStyle
        window.rootViewController = coordinator.makeRootViewController()
        window.makeKeyAndVisible()
        self.window = window
    }
}
