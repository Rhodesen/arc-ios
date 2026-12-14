require 'xcodeproj'
project = Xcodeproj::Project.new('LocalCheck.xcodeproj')
target = project.new_target(:application, 'LocalCheck', :ios, '16.0')
target.add_file_references([project.main_group.new_file('Lab.swift')])
target.build_configurations.each do |config|
  config.build_settings.merge!('PRODUCT_NAME'=>'LocalCheck',
    'PRODUCT_BUNDLE_IDENTIFIER'=>'org.example.ArcaLocalCheck',
    'GENERATE_INFOPLIST_FILE'=>'YES', 'INFOPLIST_KEY_UILaunchScreen_Generation'=>'YES',
    'SWIFT_VERSION'=>'5.0', 'TARGETED_DEVICE_FAMILY'=>'1')
end
package = project.new(Xcodeproj::Project::Object::XCRemoteSwiftPackageReference)
package.repositoryURL = 'https://github.com/mahee96/AnisetteKit.git'
package.requirement = { 'kind'=>'revision', 'revision'=>'db8b41022697b6c19be8a5f01a1ce834145a2a26' }
project.root_object.package_references << package
product = project.new(Xcodeproj::Project::Object::XCSwiftPackageProductDependency)
product.package = package
product.product_name = 'AnisetteKit'
target.package_product_dependencies << product
link = project.new(Xcodeproj::Project::Object::PBXBuildFile)
link.product_ref = product
target.frameworks_build_phase.files << link
project.save
scheme = Xcodeproj::XCScheme.new
scheme.add_build_target(target)
scheme.set_launch_target(target)
scheme.save_as(project.path,'LocalCheck',true)
