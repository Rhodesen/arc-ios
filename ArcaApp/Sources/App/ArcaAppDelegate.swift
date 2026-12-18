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
    private var privacyOverlay: UIView?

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

    func sceneWillResignActive(_ scene: UIScene) {
        guard let window, coordinator?.isSensitiveScreenVisible == true, privacyOverlay == nil else { return }
        let cover = UIView(frame: window.bounds)
        cover.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        cover.backgroundColor = ArcaTheme.canvasBackground
        window.addSubview(cover)
        privacyOverlay = cover
    }

    func sceneDidBecomeActive(_ scene: UIScene) {
        privacyOverlay?.removeFromSuperview()
        privacyOverlay = nil
    }
}
