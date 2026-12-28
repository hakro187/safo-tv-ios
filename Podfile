platform :ios, '16.0'

target 'SAFOTV' do
  use_frameworks!
  # libVLC: live MPEG-TS + MKV/AVI/AC3/DTS etc. that AVPlayer cannot decode.
  pod 'MobileVLCKit', '3.7.5'
end

post_install do |installer|
  installer.pods_project.targets.each do |target|
    target.build_configurations.each do |config|
      config.build_settings['IPHONEOS_DEPLOYMENT_TARGET'] = '16.0'
      config.build_settings['CODE_SIGNING_ALLOWED'] = 'NO'
    end
  end
end
