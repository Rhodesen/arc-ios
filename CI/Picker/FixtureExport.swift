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
            guard let name = ProcessInfo.processInfo.environment["SAMPLE_NAME"], ["Example.txt","Sample.plist"].contains(name) else { status.text = "Unknown sample"; return }
            let names: [String] = [name]
            let urls = try names.map { name -> URL in
                let url = FileManager.default.temporaryDirectory.appendingPathComponent(name)
                try Data((name == "Example.txt" ? "ControlSampleABC" : "ArcaSampleBytes!").utf8).write(to:url)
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
