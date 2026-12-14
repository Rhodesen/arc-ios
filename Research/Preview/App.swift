import UIKit

@main
final class Preview: UIResponder, UIApplicationDelegate {
    var window: UIWindow?
    func application(_ application: UIApplication, didFinishLaunchingWithOptions options: [UIApplication.LaunchOptionsKey: Any]?) -> Bool {
        let window = UIWindow(frame: UIScreen.main.bounds)
        self.window = window
        window.tintColor = .leaf
        let library = Library()
        window.rootViewController = UINavigationController(rootViewController: library)
        window.makeKeyAndVisible()
        #if targetEnvironment(simulator)
        if CommandLine.arguments.contains("smoke") {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1) {
                if library.smoke() {
                    let file = FileManager.default.temporaryDirectory.appendingPathComponent("verified")
                    try! Data("pass".utf8).write(to: file, options: .atomic)
                }
            }
        }
        #endif
        return true
    }
}
