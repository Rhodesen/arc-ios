import UIKit
import UniformTypeIdentifiers

@main
final class MinimalApp: UIResponder, UIApplicationDelegate {
    var window: UIWindow?
    func application(_ application: UIApplication, didFinishLaunchingWithOptions options: [UIApplication.LaunchOptionsKey:Any]?) -> Bool {
        let window = UIWindow(frame: UIScreen.main.bounds)
        window.rootViewController = MinimalController()
        self.window = window
        window.makeKeyAndVisible()
        return true
    }
}

final class MinimalController: UIViewController, UIDocumentPickerDelegate {
    private let label = UILabel()
    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemBackground
        let button = UIButton(type:.system)
        button.frame = CGRect(x:20,y:120,width:200,height:60)
        button.setTitle("Import",for:.normal)
        button.addTarget(self,action:#selector(choose),for:.touchUpInside)
        label.frame = CGRect(x:20,y:200,width:300,height:140)
        label.numberOfLines = 0
        view.addSubview(button)
        view.addSubview(label)
    }
    @objc private func choose() {
        label.text = "Waiting"
        let picker = UIDocumentPickerViewController(forOpeningContentTypes:[UTType.item],asCopy:true)
        picker.delegate = self
        present(picker,animated:true)
    }
    func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) { label.text = "Cancelled" }
    func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls:[URL]) {
        guard let url = urls.first else { label.text = "No URL"; return }
        do {
            let fm = FileManager.default
            let dir = url.deletingLastPathComponent().resolvingSymlinksInPath().standardizedFileURL.path
            let temp = fm.temporaryDirectory.resolvingSymlinksInPath().standardizedFileURL.path
            guard dir == temp || dir.hasPrefix(temp + "/") else { label.text = "Outside temporary storage"; return }
            defer {
                do { if fm.fileExists(atPath:url.path) { try fm.removeItem(at:url) } }
                catch { label.text = "Copy cleanup failed" }
            }
            let bytes = try Data(contentsOf:url)
            let match = bytes == Samples.data(url.lastPathComponent) ? "match" : "mismatch"
            label.text = "didPickDocumentsAt · \(url.lastPathComponent) · \(bytes.count) bytes · \(match)"
            #if PARSE
            do {
                let decoded = try ImportFile.decode(bytes)
                guard let kind = RecordKind.recognize(decoded.fields) else { label.text = "Unknown record"; return }
                label.text?.append(" · " + kind.rawValue)
                #if STORE
                try LocalRecord.save(bytes)
                label.text?.append(" · verified")
                #endif
            } catch let error as ImportFailure { label.text?.append(" · " + error.rawValue) }
            #endif
        } catch { label.text = "Read failed · " + String((error as NSError).code) }
    }
}
