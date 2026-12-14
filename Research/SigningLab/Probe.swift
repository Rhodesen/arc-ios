import UIKit
@main
final class Probe: UIResponder, UIApplicationDelegate {
    var window:UIWindow?
    func application(_ app:UIApplication,didFinishLaunchingWithOptions options:[UIApplication.LaunchOptionsKey:Any]?)->Bool{
        let win=UIWindow(frame:UIScreen.main.bounds)
        let vc=UIViewController()
        let label=UILabel()
        label.text="Arca · Probe"
        label.textAlignment = .center
        label.backgroundColor = .systemBackground
        vc.view=label
        win.rootViewController=vc
        win.makeKeyAndVisible()
        window=win
        return true
    }
}
