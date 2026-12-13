# Only run in the temporary CI copy. No fixture or file sharing in the IPA.
require 'xcodeproj'
project = Xcodeproj::Project.open('TransportLab.xcodeproj')
app = project.targets.first
test = project.new_target(:ui_test_bundle, 'PickerTests', :ios, '16.0')
test.add_dependency(app)
test.add_file_references([project.main_group.new_file('PickerTests.swift')])
test.build_configurations.each do |config|
  config.build_settings.merge!('PRODUCT_NAME' => 'PickerTests', 'PRODUCT_BUNDLE_IDENTIFIER' => 'org.example.PickerTests',
    'GENERATE_INFOPLIST_FILE' => 'YES', 'TEST_TARGET_NAME' => app.name, 'SWIFT_VERSION' => '5.0')
end
project.save
scheme = Xcodeproj::XCScheme.new
scheme.add_build_target(app)
scheme.set_launch_target(app)
scheme.add_test_target(test)
scheme.save_as(project.path, 'Picker', true)

# Use Apple's Save to Files UI to register the fixture, never edit a provider database.
path = 'Lab.swift'
source = File.read(path)
source.sub!('window.rootViewController = LabController()', <<~SWIFT)
  window.rootViewController = ProcessInfo.processInfo.arguments.contains("seed") ? FixtureExport() : LabController()
SWIFT
File.write(path, source + <<~SWIFT)

final class FixtureExport: UIViewController, UIDocumentPickerDelegate {
    private let status = UILabel()
    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        guard status.superview == nil else { return }
        status.frame = view.bounds
        view.addSubview(status)
        let samples: [[String:Any]] = [["fixture": true], ["identifier":"synthetic","private_key":Data(count:32),"public_key":Data(count:32)]]
        var urls: [URL] = []
        for (name, sample) in zip(["ArcaFixture","BetaFixture"], samples) {
            let url = FileManager.default.temporaryDirectory.appendingPathComponent(name + ".plist")
            try! PropertyListSerialization.data(fromPropertyList:sample,format:.xml,options:0).write(to:url)
            urls.append(url)
        }
        let picker = UIDocumentPickerViewController(forExporting:urls,asCopy:true)
        picker.delegate = self
        present(picker,animated:true)
    }
    func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls:[URL]) {
        status.text = "Export completed"
    }
}
SWIFT

# Independent post-selection test: same callback, app-local URL. No system pick assertion.
src = File.read(path)
marker = 'present(picker, animated:true) {'
abort 'Missing picker presentation' unless src.include?(marker)
src.sub!(marker, <<~SWIFT)
    if let sample = ProcessInfo.processInfo.environment["LOCAL_FIXTURE"] {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(sample + ".plist")
        do {
            switch sample {
            case "missing": break
            case "malformed": try Data("broken".utf8).write(to:url)
            default:
                let record: [String:Any] = sample == "unknown" ? ["fixture":true] : ["identifier":"synthetic","private_key":Data(count:32),"public_key":Data(count:32)]
                try PropertyListSerialization.data(fromPropertyList:record,format:.binary,options:0).write(to:url)
            }
            documentPicker(picker, didPickDocumentsAt:[url])
        } catch { step("fixture creation failed") }
        return
    }
    present(picker, animated:true) {
SWIFT
File.write(path,src)
