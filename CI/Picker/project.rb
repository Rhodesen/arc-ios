require 'xcodeproj'
require 'fileutils'
stage = ENV.fetch('STAGE','lab')
if stage == 'lab'
  FileUtils.cp_r('../../Research/TransportPrototype/TransportLab.xcodeproj', 'Picker.xcodeproj')
  FileUtils.cp('../../Research/TransportPrototype/Lab.swift', 'Lab.swift')
  FileUtils.cp('../../Research/TransportPrototype/Documents.plist', 'Documents.plist')
  project = Xcodeproj::Project.open('Picker.xcodeproj')
  app = project.targets.first
else
  project = Xcodeproj::Project.new('Picker.xcodeproj')
  app = project.new_target(:application,'IndependentPicker',:ios,'16.0')
  app.add_file_references(['Minimal.swift'].map { |name| project.main_group.new_file(name) })
  app.build_configurations.each do |config|
    config.build_settings.merge!('PRODUCT_NAME'=>'IndependentPicker','PRODUCT_BUNDLE_IDENTIFIER'=>'org.example.IndependentPicker',
      'GENERATE_INFOPLIST_FILE'=>'YES','INFOPLIST_KEY_UILaunchScreen_Generation'=>'YES','SWIFT_VERSION'=>'5.0')
  end
end
test = project.new_target(:ui_test_bundle, 'PickerTests', :ios, '16.0')
test.add_dependency(app)
test.add_file_references([project.main_group.new_file('PickerTests.swift')])
test.build_configurations.each do |config|
  config.build_settings.merge!('PRODUCT_NAME' => 'PickerTests', 'PRODUCT_BUNDLE_IDENTIFIER' => 'org.example.PickerTests',
    'GENERATE_INFOPLIST_FILE' => 'YES', 'TEST_TARGET_NAME' => app.name, 'SWIFT_VERSION' => '5.0')
end
source = project.new_target(:application,'FixtureSource',:ios,'16.0')
source.add_file_references([project.main_group.new_file('FixtureExport.swift')])
Xcodeproj::Plist.write_to_path({'UIFileSharingEnabled'=>true,'LSSupportsOpeningDocumentsInPlace'=>true}, 'FixtureInfo.plist')
source.build_configurations.each do |config|
  config.build_settings.merge!('PRODUCT_NAME'=>'FixtureSource','PRODUCT_BUNDLE_IDENTIFIER'=>'org.example.FixtureSource',
    'GENERATE_INFOPLIST_FILE'=>'YES','INFOPLIST_KEY_UILaunchScreen_Generation'=>'YES','SWIFT_VERSION'=>'5.0',
    'INFOPLIST_FILE'=>'FixtureInfo.plist')
end
[app, test, source].each do |target|
  next if stage == 'lab' && target == app
  target.add_file_references([project.main_group.new_file('Samples.swift')])
  target.build_configurations.each do |config|
    config.build_settings['SWIFT_ACTIVE_COMPILATION_CONDITIONS'] = 'PARSE' unless stage == 'baseline'
    config.build_settings['SWIFT_ACTIVE_COMPILATION_CONDITIONS'] = 'PARSE LAB' if stage == 'lab'
    config.build_settings['SWIFT_ACTIVE_COMPILATION_CONDITIONS'] = 'PARSE STORE' if stage == 'storage'
  end
end
if ['parse','storage'].include?(stage)
  app.add_file_references([project.main_group.new_file('../../Modules/TransportKit/RecordKind.swift')])
end
if stage == 'storage'
  src = File.read('../../Research/TransportPrototype/Lab.swift')
  storage = src[src.index('private enum LocalRecord {')..].sub('private enum LocalRecord', 'enum LocalRecord')
  File.write('Store.swift', "import Foundation\nimport Security\n" + storage)
  app.add_file_references([project.main_group.new_file('Store.swift')])
end
project.save
scheme = Xcodeproj::XCScheme.new
scheme.add_build_target(app)
scheme.set_launch_target(app)
scheme.add_test_target(test)
scheme.save_as(project.path, 'Picker', true)
fixture = Xcodeproj::XCScheme.new
fixture.add_build_target(source)
fixture.set_launch_target(source)
fixture.save_as(project.path, 'FixtureSource', true)
