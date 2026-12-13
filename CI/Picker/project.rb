# Only run in the temporary CI copy. No fixture or file sharing in the IPA.
require 'xcodeproj'
project = Xcodeproj::Project.open('TransportLab.xcodeproj')
app = project.targets.first
app.build_configurations.each do |config|
  config.build_settings['INFOPLIST_KEY_UIFileSharingEnabled'] = 'YES'
  config.build_settings['INFOPLIST_KEY_LSSupportsOpeningDocumentsInPlace'] = 'YES'
end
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
path = 'Lab.swift'
source = File.read(path)
marker = 'picker.delegate = self'
abort unless source.include?(marker)
File.write(path, source.sub(marker, <<~SWIFT))
  let folder = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
  let fixture = try! PropertyListSerialization.data(fromPropertyList: ["fixture": true], format: .xml, options: 0)
  try! fixture.write(to: folder.appendingPathComponent("ArcaFixture.plist"))
  picker.directoryURL = folder
  picker.delegate = self
SWIFT
