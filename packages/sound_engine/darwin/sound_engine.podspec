#
# One podspec for both Apple platforms, the way `just_audio_fork/darwin` does
# it. The Swift under `sound_engine/Sources/sound_engine` compiles for iOS and
# macOS alike; only the framework it links against and the deployment target
# differ, which is what the `s.ios.` / `s.osx.` split below is for.
#
Pod::Spec.new do |s|
  s.name             = 'sound_engine'
  s.version          = '1.0.0'
  s.summary          = 'Native audio processing for Swayve.'
  s.description      = <<-DESC
Runs the signal chain designed in Dart — level, ten biquads, crossfeed and a
safety limiter, the same coefficients every other platform runs — reports the
current output route, and asks the hardware to match the recording's sample
rate.
                       DESC
  s.homepage         = 'https://github.com/dazacode/personalmusicsync'
  s.license          = { :type => 'MIT' }
  s.author           = { 'Swayve' => 'noreply@example.com' }
  s.source           = { :path => '.' }
  s.source_files     = 'sound_engine/Sources/sound_engine/**/*.swift'
  s.ios.dependency 'Flutter'
  s.osx.dependency 'FlutterMacOS'
  s.ios.deployment_target = '13.0'
  s.osx.deployment_target = '10.15'
  s.swift_version    = '5.0'

  s.pod_target_xcconfig = {
    'DEFINES_MODULE' => 'YES',
    'EXCLUDED_ARCHS[sdk=iphonesimulator*]' => 'i386'
  }
end
