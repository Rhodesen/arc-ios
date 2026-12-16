require 'xcodeproj'

project = Xcodeproj::Project.new('UIKitBenchmark.xcodeproj')

app_target = project.new_target(:application, 'UIKitBenchmark', :ios, '16.0')
app_group = project.main_group.new_group('Sources', 'Sources')
Dir.glob('Sources/*.swift').sort.each do |file|
  app_target.add_file_references([app_group.new_file(File.basename(file))])
end
project.main_group.new_file('Info.plist')

app_target.build_configurations.each do |config|
  config.build_settings.merge!(
    'PRODUCT_NAME' => 'UIKitBenchmark',
    'PRODUCT_BUNDLE_IDENTIFIER' => 'org.example.arca.uikitbenchmark',
    'INFOPLIST_FILE' => 'Info.plist',
    'IPHONEOS_DEPLOYMENT_TARGET' => '16.0',
    'SWIFT_VERSION' => '5.0',
    'TARGETED_DEVICE_FAMILY' => '1,2'
  )
end

ui_test_target = project.new_target(:ui_test_bundle, 'UIKitBenchmarkUITests', :ios, '16.0')
ui_test_target.add_dependency(app_target)
test_group = project.main_group.new_group('UITests', 'UITests')
Dir.glob('UITests/*.swift').sort.each do |file|
  ui_test_target.add_file_references([test_group.new_file(File.basename(file))])
end

ui_test_target.build_configurations.each do |config|
  config.build_settings.merge!(
    'PRODUCT_NAME' => 'UIKitBenchmarkUITests',
    'PRODUCT_BUNDLE_IDENTIFIER' => 'org.example.arca.uikitbenchmark.uitests',
    'GENERATE_INFOPLIST_FILE' => 'YES',
    'IPHONEOS_DEPLOYMENT_TARGET' => '16.0',
    'SWIFT_VERSION' => '5.0',
    'TEST_TARGET_NAME' => 'UIKitBenchmark'
  )
end

project.save

scheme = Xcodeproj::XCScheme.new
scheme.add_build_target(app_target)
scheme.set_launch_target(app_target)
scheme.add_test_target(ui_test_target)
scheme.save_as(project.path, 'UIKitBenchmark', true)
