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
# WHAT THE BUILD PRODUCES. The crate declares crate-type
# ["cdylib", "rlib", "staticlib"], and cargokit's build_pod.sh prefers a
# static library whenever one exists: it lipos the per-arch archives into
# one universal libbarechat_core.a under
# $(PODS_CONFIGURATION_BUILD_DIR)/barechat_core/ and never puts a dylib
# in the app bundle. So the core is linked into the executable, exactly
# as on iOS (see ios/barechat_core.podspec), and the user_target_xcconfig
# below force_loads the archive for the same reason.
#
# WHAT THE LOADER MUST DO. A linked-in core is only found by
# DynamicLibrary.process() (rust_sdk_backend.dart, the Platform.isIOS
# branch). The Platform.isMacOS branch opens libbarechat_core.dylib by
# path, and no such file is in the bundle, so the macOS branch has to
# resolve the core the iOS way.
Pod::Spec.new do |s|
  s.name             = 'barechat_core'
  s.version          = '0.0.1'
  s.summary          = "BareChat's own native core, built from native/barechat_core."
  s.description      = <<-DESC
Builds BareChat's Rust core (native/barechat_core) for macOS through
the vendored cargokit tooling, driven from the script phase below.
cargokit produces a static library, which the app target force_loads;
see the header comment for what the loader has to do.
                        DESC
  s.homepage         = 'https://github.com/bzdOS/BareChat'
  s.license          = { :file => '../LICENSE' }
  s.author           = { 'BareChat' => 'dev@barechat.dev' }
  s.source           = { :path => '.' }
  # No sources are declared, and that is deliberate: the crate is pure
  # Rust (no .h/.m/.mm/.swift under native/barechat_core), so the pod
  # exists only to carry the cargokit build phase.
  s.dependency 'FlutterMacOS'
  s.platform = :osx, '14.0'
  s.pod_target_xcconfig = {
    'DEFINES_MODULE' => 'YES'
  }
  # -force_load rather than -l: nothing references the archive's symbols
  # at link time (Dart looks them up at run time), so a plain -l would
  # leave the whole crate out. user_target_xcconfig because the app
  # target does the linking, not this pod.
  #
  # -lsqlite3: rusqlite links the system libsqlite3 on Apple platforms,
  # and a static archive does not carry that dependency with it (a
  # cdylib would). Without it the app link fails with 48 undefined
  # _sqlite3_* symbols; no macOS plugin supplies it.
  #
  # STRIP_STYLE = non-global: an App Store archive strips the installed binary
  # with the default style "all", which removes the core's global symbols, and
  # the app then fails at run time with "Failed to lookup symbol
  # barechat_job_poll". non-global strips only local symbols.
  s.user_target_xcconfig = {
    'OTHER_LDFLAGS' => '$(inherited) -force_load "$(PODS_CONFIGURATION_BUILD_DIR)/barechat_core/libbarechat_core.a" -lsqlite3',
    'STRIP_STYLE' => 'non-global'
  }
  s.swift_version = '5.0'
  # The build itself: cargokit's own script, run as a pre-build phase
  # so the library exists before the app target links. As in the iOS
  # podspec, the script takes the crate directory RELATIVE TO
  # $PODS_TARGET_SRCROOT; this podspec lives in macos/ while the crate
  # lives in native/, so the path starts with ../.
  s.script_phase = {
    :name => 'Build BareChat core',
    :script => '"$PODS_TARGET_SRCROOT/../native/cargokit/build_pod.sh" ../native/barechat_core',
    :input_files => ['$(BUILT_PRODUCTS_DIR)/cargokit_phony'],
    :output_files => ['$(BUILT_PRODUCTS_DIR)/cargokit_phony_out', '$(PODS_CONFIGURATION_BUILD_DIR)/barechat_core/libbarechat_core.a']
  }
end
