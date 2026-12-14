require 'xcodeproj'
project = Xcodeproj::Project.new('ArcaPreview.xcodeproj')
target = project.new_target(:application, 'ArcaPreview', :ios, '16.0')
target.add_file_references(%w[App.swift Account.swift Connection.swift RecordKind.swift Library.swift DesignSystem.swift Review.swift].map { |file| project.main_group.new_file(file) })
target.build_configurations.each do |config|
  config.build_settings.merge!('SWIFT_ACTIVE_COMPILATION_CONDITIONS'=>'REVIEW_FIXTURES', 'PRODUCT_NAME'=>'ArcaPreview',
    'PRODUCT_BUNDLE_IDENTIFIER'=>'org.example.ArcaPreview',
    'GENERATE_INFOPLIST_FILE'=>'YES', 'INFOPLIST_KEY_UILaunchScreen_Generation'=>'YES',
    'SWIFT_VERSION'=>'5.0', 'TARGETED_DEVICE_FAMILY'=>'1')
end
project.save
scheme = Xcodeproj::XCScheme.new
scheme.add_build_target(target)
scheme.set_launch_target(target)
scheme.save_as(project.path,'ArcaPreview',true)
