import UIKit

@main
final class Arca: UIResponder, UIApplicationDelegate {
    var window: UIWindow?
    func application(_ application: UIApplication, didFinishLaunchingWithOptions options: [UIApplication.LaunchOptionsKey: Any]?) -> Bool {
        let window = UIWindow(frame: UIScreen.main.bounds)
        self.window = window
        window.overrideUserInterfaceStyle = UIUserInterfaceStyle(rawValue: UserDefaults.standard.integer(forKey: "appearance")) ?? .unspecified
        window.tintColor = DS.forest
        window.backgroundColor = DS.paper
        let library = Library()
        #if REVIEW_FIXTURES && targetEnvironment(simulator)
        Review.prepare(library)
        #endif
        window.rootViewController = UINavigationController(rootViewController: library)
        window.makeKeyAndVisible()
        #if REVIEW_FIXTURES && targetEnvironment(simulator)
        Review.verify(library)
        #endif
        return true
    }
}
