# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
#
# SPDX-License-Identifier: AGPL-3.0-or-later
#
# BareChat's own native core (native/barechat_core) as a macOS pod.
#
# WHY THIS EXISTS. Android builds the crate through cargokit's Gradle
# plugin and iOS through ios/barechat_core.podspec; macOS had no
# counterpart at all — no podspec, no pod entry in macos/Podfile, and
# no cargo build phase in macos/Runner.xcodeproj/project.pbxproj. The
# macOS build therefore produced an app whose native core was never
# built into it.
#
# THE LOAD PATH DIFFERS FROM iOS. iOS resolves the core with
# DynamicLibrary.process() (lib/barechat/backend/rust_sdk_backend.dart,
# the Platform.isIOS branch), which only sees symbols already linked
# into the executable — that is why the iOS pod force_loads a static
# library into the app target. macOS loads by path instead (the
# Platform.isMacOS branch opens libbarechat_core.dylib), so the app
# needs the built dylib inside the bundle. cargokit's build_pod.sh
# covers macosx as PLATFORM_NAME (its own header lists macosx,
# iphoneos, iphonesimulator) and the vendored build tool carries the
# two desktop darwin triples (x86_64-apple-darwin, aarch64-apple-darwin),
# so the build half is cargokit's; where the built library lands in
# the bundle is what verification on the Mac confirms.
Pod::Spec.new do |s|
  s.name             = 'barechat_core'
  s.version          = '0.0.1'
  s.summary          = "BareChat's own native core, built from native/barechat_core."
  s.description      = <<-DESC
Builds BareChat's Rust core (native/barechat_core) for macOS through
the vendored cargokit tooling, driven from the script phase below.
The macOS load path in rust_sdk_backend.dart opens the built dylib
by path, so the build half (cargokit) and the placement half (the
app bundle) are both in play; see the header comment.
                        DESC
  s.homepage         = 'https://github.com/bzdOS/BareChat'
  s.license          = { :file => '../LICENSE' }
  s.author           = { 'BareChat' => 'barechat***REMOVED***' }
  s.source           = { :path => '.' }
  # No sources are declared, and that is deliberate: the crate is pure
  # Rust (no .h/.m/.mm/.swift under native/barechat_core), so the pod
  # exists only to carry the cargokit build phase.
  s.dependency 'Flutter'
  s.platform = :osx, '14.0'
  s.pod_target_xcconfig = {
    'DEFINES_MODULE' => 'YES'
  }
  s.swift_version = '5.0'
  # The build itself: cargokit's own script, run as a pre-build phase
  # so the library exists before the app target links. As in the iOS
  # podspec, the script takes the crate directory RELATIVE TO
  # $PODS_TARGET_SRCROOT; this podspec lives in macos/ while the crate
  # lives in native/, so the path starts with ../.
  s.script_phase = {
    :name => 'Build BareChat core',
    :script => '"$SRCROOT/../native/cargokit/build_pod.sh" ../native/barechat_core',
    :input_files => ['$(BUILT_PRODUCTS_DIR)/cargokit_phony'],
    :output_files => ['$(BUILT_PRODUCTS_DIR)/cargokit_phony_out']
  }
end
