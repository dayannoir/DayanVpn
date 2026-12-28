#!/usr/bin/env ruby
require 'xcodeproj'
require 'fileutils'

root = File.expand_path(__dir__)
project_path = File.join(root, 'Runner.xcodeproj')
project = Xcodeproj::Project.new(project_path)

runner = project.new_target(:application, 'Runner', :ios, '15.0')
packet = project.new_target(:app_extension, 'PacketTunnel', :ios, '15.0')

runner.product_reference.name = 'Runner.app'
packet.product_reference.name = 'PacketTunnel.appex'

project.main_group.new_file('Runner/AppDelegate.swift')
project.main_group.new_file('Runner/Info.plist')
project.main_group.new_file('Runner/Runner.entitlements')
project.main_group.new_file('Runner/Base.lproj/LaunchScreen.storyboard')
project.main_group.new_file('Runner/Assets.xcassets')
project.main_group.new_file('Runner/GeneratedPluginRegistrant.swift')
project.main_group.new_file('PacketTunnel/PacketTunnelProvider.swift')
project.main_group.new_file('PacketTunnel/Info.plist')
project.main_group.new_file('PacketTunnel/PacketTunnel.entitlements')

app_delegate = runner.source_build_phase.add_file_reference(
  project.main_group.find_subpath('Runner/AppDelegate.swift', true)
)
registrant = runner.source_build_phase.add_file_reference(
  project.main_group.find_subpath('Runner/GeneratedPluginRegistrant.swift', true)
)
launch_screen = runner.resources_build_phase.add_file_reference(
  project.main_group.find_subpath('Runner/Base.lproj/LaunchScreen.storyboard', true)
)
assets_catalog = runner.resources_build_phase.add_file_reference(
  project.main_group.find_subpath('Runner/Assets.xcassets', true)
)
packet.source_build_phase.add_file_reference(
  project.main_group.find_subpath('PacketTunnel/PacketTunnelProvider.swift', true)
)

runner.build_configurations.each do |config|
  config.build_settings['PRODUCT_BUNDLE_IDENTIFIER'] = 'com.dayanvpn.client'
  config.build_settings['DEVELOPMENT_TEAM'] = '$(IOS_TEAM_ID)'
  config.build_settings['CODE_SIGN_STYLE'] = 'Manual'
  config.build_settings['SWIFT_VERSION'] = '5.0'
  config.build_settings['INFOPLIST_FILE'] = 'Runner/Info.plist'
  config.build_settings['CODE_SIGN_ENTITLEMENTS'] = 'Runner/Runner.entitlements'
  config.build_settings['TARGETED_DEVICE_FAMILY'] = '1,2'
  config.build_settings['IPHONEOS_DEPLOYMENT_TARGET'] = '15.0'
  config.build_settings['ASSETCATALOG_COMPILER_APPICON_NAME'] = 'AppIcon'
  config.build_settings['PRODUCT_NAME'] = '$(TARGET_NAME)'
end

packet.build_configurations.each do |config|
  config.build_settings['PRODUCT_BUNDLE_IDENTIFIER'] = 'com.dayanvpn.client.PacketTunnel'
  config.build_settings['DEVELOPMENT_TEAM'] = '$(IOS_TEAM_ID)'
  config.build_settings['CODE_SIGN_STYLE'] = 'Manual'
  config.build_settings['SWIFT_VERSION'] = '5.0'
  config.build_settings['INFOPLIST_FILE'] = 'PacketTunnel/Info.plist'
  config.build_settings['CODE_SIGN_ENTITLEMENTS'] = 'PacketTunnel/PacketTunnel.entitlements'
  config.build_settings['TARGETED_DEVICE_FAMILY'] = '1'
  config.build_settings['IPHONEOS_DEPLOYMENT_TARGET'] = '15.0'
  config.build_settings['SKIP_INSTALL'] = 'YES'
end

runner.add_system_framework('NetworkExtension')
runner.add_system_framework('WebKit')
packet.add_system_framework('NetworkExtension')

framework_path = File.join(root, 'Frameworks', 'Mobile.xcframework')
if File.directory?(framework_path)
  frameworks = project.frameworks_group
  framework = frameworks.new_reference(framework_path)
  framework.source_tree = '<group>'
  runner.frameworks_build_phase.add_file_reference(framework)
  packet.frameworks_build_phase.add_file_reference(framework)
end

embed = runner.new_copy_files_build_phase('Embed App Extensions')
embed.dst_subfolder_spec = '13'
embed.add_file_reference(packet.product_reference)

project.save
project.recreate_user_schemes(true)

workspace_dir = File.join(root, 'Runner.xcworkspace')
FileUtils.mkdir_p(workspace_dir)
File.write(File.join(workspace_dir, 'contents.xcworkspacedata'), <<~XML)
  <?xml version="1.0" encoding="UTF-8"?>
  <Workspace version="1.0">
     <FileRef location="group:Runner.xcodeproj"></FileRef>
  </Workspace>
XML
