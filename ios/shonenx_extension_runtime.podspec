Pod::Spec.new do |s|
  s.name             = 'shonenx_extension_runtime'
  s.version          = '0.1.5'
  s.summary          = 'Embedded OpenJDK Zero JVM runtime for shonenx_extension_runtime on iOS.'
  s.description      = <<-DESC
Runs extension runtime JARs in-process on iOS using a lazily loaded, interpreter-only OpenJDK Zero framework.
                       DESC
  s.homepage         = 'https://github.com/roshancodespace/shonenx_extension_runtime'
  s.license          = { :file => '../LICENSE' }
  s.author           = { 'ShonenX' => 'noreply@example.com' }
  s.source           = { :path => '.' }

  s.source_files = [
    'Classes/**/*.{h,m,mm,swift}',
    'shonenx_embedded_jvm/**/*.{h,c,m,mm}',
  ]
  s.public_header_files = 'shonenx_embedded_jvm/include/**/*.h'
  s.dependency 'Flutter'
  s.platform = :ios, '13.0'

  s.prepare_command = 'sh PrepareEmbeddedRuntime.sh'
  s.vendored_frameworks = [
    'Frameworks/OpenJDKRuntime.xcframework',
  ]
  s.resource_bundles = {
    'shonenx_extension_runtime_bundle' => ['shonenx_embedded_jvm/Runtime/**/*'],
    'shonenx_extension_runtime_privacy' => ['Resources/PrivacyInfo.xcprivacy'],
  }
  s.preserve_paths = 'RuntimeSources/**/*', 'PrepareEmbeddedRuntime.sh'

  s.pod_target_xcconfig = {
    'DEFINES_MODULE' => 'YES',
    'CLANG_CXX_LANGUAGE_STANDARD' => 'gnu++20',
    'SWIFT_OBJC_BRIDGING_HEADER' => '$(PODS_TARGET_SRCROOT)/shonenx_embedded_jvm/include/EmbeddedJvm.h',
    'HEADER_SEARCH_PATHS' =>
      '$(inherited) "$(PODS_TARGET_SRCROOT)/shonenx_embedded_jvm/include" "$(PODS_TARGET_SRCROOT)/shonenx_embedded_jvm/jdk"',
    'HEADER_SEARCH_PATHS[sdk=iphoneos*]' =>
      '$(inherited) "$(PODS_TARGET_SRCROOT)/shonenx_embedded_jvm/include" "$(PODS_TARGET_SRCROOT)/shonenx_embedded_jvm/jdk" "$(PODS_TARGET_SRCROOT)/Frameworks/OpenJDKRuntime.xcframework/ios-arm64/OpenJDKRuntime.framework/Headers"',
    'EXCLUDED_ARCHS[sdk=iphonesimulator*]' => 'i386',
  }
  s.swift_version = '5.0'
end
