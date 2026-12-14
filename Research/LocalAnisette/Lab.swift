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
        label.text = "Arca · P04-A2\n正在检查本地资源。首次从 Apple 下载约 142 MB。"
        Task {
            let phase = CommandLine.arguments.contains("restart") ? "restart" : "initial"
            let result: String
            do {
                guard try LocalCheck.run() else { throw Resources.Failure.provider }
                try await Resources.check(offline: phase == "restart", testCorruption: phase == "restart")
                result = "verified"
                label.text = "两个 arm64 文件校验及客户端构造通过。未执行运行库或生成认证数据。"
            } catch {
                result = (error as? Resources.Failure)?.rawValue ?? "io"
                label.text = "资源预检失败（" + result + "），已停止。"
            }
            #if targetEnvironment(simulator)
            let target = FileManager.default.temporaryDirectory.appendingPathComponent(phase)
            do { try Data(result.utf8).write(to: target, options: .atomic) }
            catch { label.text = "无法保存测试状态。" }
            #endif
        }
        return true
    }
}
