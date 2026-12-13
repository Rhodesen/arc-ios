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

# Isolate the system picker from all app state in control runs.
src = File.read('Lab.swift')
src.sub!('window.rootViewController = LabController()', <<~SWIFT)
  let args = ProcessInfo.processInfo.arguments
  window.rootViewController = args.contains("control") ? PickerControl() : LabController()
SWIFT
src.sub!('asCopy: true', 'asCopy: !ProcessInfo.processInfo.arguments.contains("D6")')
src.sub!('pairing.text = "已收到选择，正在读取"', 'NSLog("PickerLab callback"); pairing.text = "已收到选择，正在读取"')
src.sub!('private let manager', 'private let pickerProxy = PickerControl(); private let manager')
src.sub!('picker.allowsMultipleSelection = false', <<~SWIFT)
  let flags = ProcessInfo.processInfo.arguments
  if flags.contains("plain") {
      picker.delegate = pickerProxy
  } else if !flags.contains("default") {
      picker.allowsMultipleSelection = false
  }
SWIFT
File.write('Lab.swift' , src + <<~SWIFT)

final class PickerControl: UIViewController, UIDocumentPickerDelegate {
    let button = UIButton(type: .system)
    override func viewDidLoad() {
        super.viewDidLoad()
        button.frame = CGRect(x: 10, y: 135, width: 300, height: 68)
        button.setTitle("本地导入配对文件", for: .normal)
        button.addTarget(self, action: #selector(choose), for: .touchUpInside)
        view.addSubview(button)
    }
    @objc func choose() {
        let types: [UTType] = ProcessInfo.processInfo.arguments.contains("broad") ? [.data] : [.propertyList,.xml]
        let picker = UIDocumentPickerViewController(forOpeningContentTypes: types, asCopy: true)
        picker.delegate = self
        present(picker, animated: true)
    }
    func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
        NSLog("PickerLab callback")
        button.setTitle("callback", for: .normal)
    }
}
SWIFT
