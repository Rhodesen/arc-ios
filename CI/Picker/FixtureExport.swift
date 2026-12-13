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
            for (name,value) in [("Example.txt","ControlSampleABC"),("Sample.plist","ArcaSampleBytes!")] {
                try Data(value.utf8).write(to:docs.appendingPathComponent(name))
            }
            status.text = "Fixtures ready"
        } catch { status.text = "Export failed" }
        return true
    }
}
