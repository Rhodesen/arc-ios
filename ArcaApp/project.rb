require 'xcodeproj'

project = Xcodeproj::Project.new('ArcaApp.xcodeproj')
target = project.new_target(:application, 'Arca', :ios, '16.0')

sources_group = project.main_group.new_group('Sources', 'Sources')
Dir.glob('Sources/**/*.swift').sort.each do |rel_path|
  parts = rel_path.split('/')
  group = sources_group
  parts[1...-1].each do |dir_name|
    group = group.groups.find { |g| g.display_name == dir_name } || group.new_group(dir_name, dir_name)
  end
  file_ref = group.new_file(parts.last)
  target.add_file_references([file_ref])
end

project.main_group.new_file('Info.plist')

preview_flag = ENV.fetch('ARCA_PREVIEW_MODE', '1') == '1' ? 'ARCA_PREVIEW_MODE' : ''

target.build_configurations.each do |config|
  settings = {
    'PRODUCT_NAME' => 'Arca',
    'PRODUCT_BUNDLE_IDENTIFIER' => ENV.fetch('ARCA_BUNDLE_ID', 'org.example.arca.app'),
    'INFOPLIST_FILE' => 'Info.plist',
    'IPHONEOS_DEPLOYMENT_TARGET' => '16.0',
    'SWIFT_VERSION' => '5.0',
    'TARGETED_DEVICE_FAMILY' => '1'
  }
  unless preview_flag.empty?
    settings['SWIFT_ACTIVE_COMPILATION_CONDITIONS'] = "$(inherited) #{preview_flag}"
  end
  config.build_settings.merge!(settings)
end

project.save

scheme = Xcodeproj::XCScheme.new
scheme.add_build_target(target)
scheme.set_launch_target(target)
scheme.save_as(project.path, 'Arca', true)
