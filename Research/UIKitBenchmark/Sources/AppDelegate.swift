import UIKit

@main
final class BenchmarkAppDelegate: UIResponder, UIApplicationDelegate {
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
        let config = UISceneConfiguration(name: "BenchmarkScene", sessionRole: connectingSceneSession.role)
        config.delegateClass = BenchmarkSceneDelegate.self
        return config
    }
}

final class BenchmarkSceneDelegate: UIResponder, UIWindowSceneDelegate {
    var window: UIWindow?

    func scene(
        _ scene: UIScene,
        willConnectTo session: UISceneSession,
        options connectionOptions: UIScene.ConnectionOptions
    ) {
        guard let windowScene = scene as? UIWindowScene else { return }
        let window = UIWindow(windowScene: windowScene)
        let rootController = BenchmarkTabBarController()

        // Support deterministic tab routing for Simulator screenshot & XCUITest automation
        let args = ProcessInfo.processInfo.arguments
        if let idx = args.firstIndex(of: "-benchmark-tab"), idx + 1 < args.count,
           let tabIndex = Int(args[idx + 1]),
           tabIndex >= 0, tabIndex < (rootController.viewControllers?.count ?? 0) {
            rootController.selectedIndex = tabIndex
        }

        window.rootViewController = rootController
        window.makeKeyAndVisible()
        self.window = window
    }
}

final class BenchmarkTabBarController: UITabBarController {
    override func viewDidLoad() {
        super.viewDidLoad()
        configureTabs()
        configureTabBarBehavior()
    }

    private func configureTabs() {
        let suiteA = makeNav(
            root: SuiteALiquidGlassViewController(),
            title: "Glass",
            symbol: "sparkles.rectangle.stack",
            accessibilityID: "tab.glass"
        )
        let suiteB = makeNav(
            root: SuiteBNativeComponentsViewController(),
            title: "Components",
            symbol: "list.bullet.rectangle.portrait",
            accessibilityID: "tab.components"
        )
        let suiteC = makeNav(
            root: SuiteCMotionViewController(),
            title: "Motion",
            symbol: "wand.and.rays",
            accessibilityID: "tab.motion"
        )
        let suiteD = makeNav(
            root: SuiteDVisualQualityViewController(),
            title: "Visual",
            symbol: "textformat.size",
            accessibilityID: "tab.visual"
        )
        viewControllers = [suiteA, suiteB, suiteC, suiteD]
    }

    private func makeNav(
        root: UIViewController,
        title: String,
        symbol: String,
        accessibilityID: String
    ) -> UINavigationController {
        let nav = UINavigationController(rootViewController: root)
        nav.navigationBar.prefersLargeTitles = true
        // Preserve default system translucent / Liquid Glass bar behavior (never force opaque background)
        let appearance = UINavigationBarAppearance()
        appearance.configureWithDefaultBackground()
        nav.navigationBar.standardAppearance = appearance
        nav.navigationBar.scrollEdgeAppearance = appearance

        let item = UITabBarItem(
            title: title,
            image: UIImage(systemName: symbol),
            selectedImage: UIImage(systemName: symbol)
        )
        item.accessibilityIdentifier = accessibilityID
        nav.tabBarItem = item
        return nav
    }

    private func configureTabBarBehavior() {
        let appearance = UITabBarAppearance()
        appearance.configureWithDefaultBackground()
        tabBar.standardAppearance = appearance
        tabBar.scrollEdgeAppearance = appearance

        #if compiler(>=6.2)
        if #available(iOS 26.0, *) {
            // Native iOS 26 floating tab bar minimization on scroll
            tabBarMinimizeBehavior = .onScrollDown
        }
        #endif
    }
}
