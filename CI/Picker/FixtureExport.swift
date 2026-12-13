import UIKit

// Only linked to the simulator test host. Export through Files to register a real provider item.
final class FixtureExport: UIViewController, UIDocumentPickerDelegate {
    private let status = UILabel()
    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        guard status.superview == nil else { return }
        status.frame = view.bounds
        view.addSubview(status)
        do {
            let names = ["Example.txt","Sample.plist"].filter { $0 == ProcessInfo.processInfo.environment["SAMPLE_NAME"] }
            let urls = try names.map { name -> URL in
                let url = FileManager.default.temporaryDirectory.appendingPathComponent(name)
                try Data("ArcaSampleBytes!".utf8).write(to:url)
                return url
            }
            let picker = UIDocumentPickerViewController(forExporting:urls,asCopy:true)
            picker.delegate = self
            present(picker,animated:true)
        } catch { status.text = "Export failed" }
    }
    func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls:[URL]) {
        status.text = "Export completed"
    }
}
