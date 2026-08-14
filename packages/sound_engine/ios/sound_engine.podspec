Pod::Spec.new do |s|
  s.name             = 'sound_engine'
  s.version          = '1.0.0'
  s.summary          = 'Native audio processing for Music Sync.'
  s.description      = <<-DESC
Runs the signal chain designed in Dart — level, ten biquads, crossfeed and a
safety limiter, the same coefficients every other platform runs — reports the
current output route, and asks the audio session to match the recording's
sample rate.
                       DESC
  s.homepage         = 'https://github.com/dazacode/personalmusicsync'
  s.license          = { :type => 'MIT' }
  s.author           = { 'Music Sync' => 'noreply@example.com' }
  s.source           = { :path => '.' }
  s.source_files     = 'Classes/**/*'
  s.dependency 'Flutter'
  s.platform         = :ios, '13.0'
  s.swift_version    = '5.0'

  s.pod_target_xcconfig = {
    'DEFINES_MODULE' => 'YES',
    'EXCLUDED_ARCHS[sdk=iphonesimulator*]' => 'i386'
  }
end
