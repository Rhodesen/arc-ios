import UIKit

// A separate simulator-only file source. Never linked to the picker or the IPA.
@main
final class FixtureSource: UIResponder, UIApplicationDelegate {
    var window: UIWindow?
    private var document: UIDocumentInteractionController?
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
            let names = ["Sample.plist","Example.txt","Mobile.mobiledevicepairing","Broken.xml","Mirror.mobiledevicepair"]
            for name in names {
                let url = docs.appendingPathComponent(name)
                if !FileManager.default.fileExists(atPath:url.path) {
                    try Samples.data(name).write(to:url, options:.atomic)
                }
            }
            for (index, name) in names.enumerated() {
                let button = UIButton(type:.system)
                button.frame = CGRect(x:12,y:80+index*52,width:320,height:48)
                button.setTitle("Open " + name, for:.normal)
                button.addAction(UIAction { [weak self] _ in
                    let doc = UIDocumentInteractionController(url:docs.appendingPathComponent(name))
                    self?.document = doc
                    if !doc.presentOpenInMenu(from:button.bounds, in:button, animated:true) {
                        status.text = "No handlers"
                    }
                },for:.touchUpInside)
                screen.view.addSubview(button)
            }
            status.text = "Fixtures ready"
        } catch { status.text = "Export failed" }
        return true
    }
}
