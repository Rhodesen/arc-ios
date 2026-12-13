import UIKit

// A separate simulator-only file source. Never linked to the picker or the IPA.
@main
final class FixtureSource: UIResponder, UIApplicationDelegate {
    var window: UIWindow?
    func application(_ application: UIApplication, didFinishLaunchingWithOptions options: [UIApplication.LaunchOptionsKey:Any]?) -> Bool {
        let window = UIWindow(frame: UIScreen.main.bounds)
        let screen = UIViewController()
        window.rootViewController = screen
        self.window = window
        window.makeKeyAndVisible()
        let status = UILabel(frame:screen.view.bounds)
        screen.view.addSubview(status)
        do {
            let docs = try FileManager.default.url(for:.documentDirectory,in:.userDomainMask,appropriateFor:nil,create:true)
            for name in ["Example.txt","Sample.plist"] {
                let url = docs.appendingPathComponent(name)
                if ProcessInfo.processInfo.arguments.contains(name) {
                    try Samples.data(name).write(to:url, options:.atomic)
                } else if FileManager.default.fileExists(atPath:url.path) {
                    try FileManager.default.removeItem(at:url)
                }
            }
            status.text = "Fixtures ready"
        } catch { status.text = "Export failed" }
        return true
    }
}
