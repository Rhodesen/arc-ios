require 'xcodeproj'
project = Xcodeproj::Project.new('Picker.xcodeproj')
app = project.new_target(:application,'IndependentPicker',:ios,'16.0')
app.add_file_references(['Minimal.swift','FixtureExport.swift'].map { |name| project.main_group.new_file(name) })
app.build_configurations.each do |config|
  config.build_settings.merge!('PRODUCT_NAME'=>'IndependentPicker','PRODUCT_BUNDLE_IDENTIFIER'=>'org.example.IndependentPicker',
    'GENERATE_INFOPLIST_FILE'=>'YES','INFOPLIST_KEY_UILaunchScreen_Generation'=>'YES','SWIFT_VERSION'=>'5.0')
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
