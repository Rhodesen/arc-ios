import UIKit
import AnisetteKit

// Offline constructor test only. No account input, provisioning, library execution or fallback.
private enum LocalCheck {
    static func run() throws -> Bool {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory:true)
        try fm.createDirectory(at:root, withIntermediateDirectories:false)
        let names = AnisetteConstants.Libraries.requiredNames
        guard names.count == 2 else { return false }
        let first = root.appendingPathComponent(names[0])
        let second = root.appendingPathComponent(names[1])
        func rejectsIncompleteSet() throws -> Bool {
            do {
                _ = try AnisetteClient(provisioningDir:root, libraryDirectoryResolver:{ root })
                return false
            } catch AnisetteError.librariesNotFound { return true }
        }
        guard try rejectsIncompleteSet() else { return false }
        try Data().write(to:first)
        guard try rejectsIncompleteSet() else { return false }
        try fm.removeItem(at:first)
        try Data().write(to:second)
        guard try rejectsIncompleteSet() else { return false }
        try Data().write(to:first)
        // File existence is not permission to load the files. Never invoke the native provider.
        let superficial = AnisetteClient.validateLibrariesExist(at:root)
        try fm.removeItem(at:root)
        return superficial
    }
}

@main
final class Lab: UIResponder, UIApplicationDelegate {
    var window: UIWindow?
    func application(_ application:UIApplication,
                     didFinishLaunchingWithOptions options:[UIApplication.LaunchOptionsKey:Any]?) -> Bool {
        let screen = UIViewController()
        screen.view.backgroundColor = .systemBackground
        let label = UILabel()
        label.numberOfLines = 0
        label.font = .preferredFont(forTextStyle:.body)
        label.translatesAutoresizingMaskIntoConstraints = false
        screen.view.addSubview(label)
        let guide = screen.view.layoutMarginsGuide
        NSLayoutConstraint.activate([label.leadingAnchor.constraint(equalTo:guide.leadingAnchor),
            label.trailingAnchor.constraint(equalTo:guide.trailingAnchor),
            label.centerYAnchor.constraint(equalTo:guide.centerYAnchor)])
        let window = UIWindow(frame:UIScreen.main.bounds)
        self.window = window
        window.rootViewController = screen
        window.makeKeyAndVisible()
        do {
            let expected = try LocalCheck.run()
            label.text = expected
                ? "Arca · P04-A\n本地初始化受阻。缺少已核验的运行库。\n未发起登录或网络请求。"
                : "Arca · P04-A\n依赖检查结果异常，已停止。"
            #if targetEnvironment(simulator)
            if expected, let phase = CommandLine.arguments.first(where:{ ["initial","restart"].contains($0) }) {
                let target = FileManager.default.temporaryDirectory.appendingPathComponent(phase)
                try Data("blocked-as-expected".utf8).write(to:target,options:.atomic)
            }
            #endif
        } catch { label.text = "Arca · P04-A\n离线检查失败，已停止。" }
        return true
    }
}
