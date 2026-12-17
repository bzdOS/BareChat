# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
#
# SPDX-License-Identifier: AGPL-3.0-or-later
#
# BareChat's own native core (native/barechat_core) as an iOS pod.
#
# WHY THIS EXISTS. The Android side builds the crate through cargokit's Gradle
# plugin: android/rust_builder/build.gradle applies
# ../../native/cargokit/gradle/plugin.gradle and exposes the resulting
# libbarechat_core.so as jniLibs. iOS had no counterpart at all — the audit
# found no podspec anywhere in this repo, no pod entry in ios/Podfile, and no
# cargo/rust build phase in ios/Runner.xcodeproj/project.pbxproj. The
# `build_debug_ios` CI job ran `flutter build ios --no-codesign` without ever
# building the crate, so the app it produced would have reached
# DynamicLibrary.process() with no barechat_core symbols in the image.
#
# That last part is why a dylib copied into a bundle would not do: iOS loads the
# backend with DynamicLibrary.process()
# (lib/barechat/backend/rust_sdk_backend.dart, the Platform.isIOS branch),
# which only resolves symbols already linked into the main executable. Android
# dlopens by path; iOS cannot. So the crate has to be a real static library
# compiled into the pod's user target, which is what build_pod.sh does — the
# same vendored cargokit tooling the Android path already uses, driven from the
# script phase below instead of from Gradle.
#
# CARGOKIT ITSELF IS ALREADY iOS-READY: native/cargokit/build_pod.sh exists
# (2035 bytes) and native/cargokit/build_tool/lib/src/target.dart already
# carries the three Darwin triples (aarch64-apple-ios, aarch64-apple-ios-sim,
# x86_64-apple-ios). Nothing about the toolchain needed writing; what was
# missing was this file and the two lines in the Podfile that pull it in.
Pod::Spec.new do |s|
  s.name             = 'barechat_core'
  s.version          = '0.0.1'
  s.summary          = "BareChat's own native core, built from native/barechat_core."
  s.description      = <<-DESC
Builds BareChat's Rust core (native/barechat_core) for iOS through the
vendored cargokit tooling, and force_loads the resulting static library into
the app target, which is what the DynamicLibrary.process() load path in
rust_sdk_backend.dart requires. The build half is cargokit's; the link half is
the -force_load in user_target_xcconfig below, because cargokit stops at
producing the archive.
                       DESC
  s.homepage         = 'https://github.com/bzdOS/BareChat'
  s.license          = { :file => '../LICENSE' }
  s.author           = { 'BareChat' => 'dev@barechat.dev' }
  s.source           = { :path => '.' }
  # No sources are declared, and that is deliberate rather than an omission. This crate
  # is pure Rust: `find native/barechat_core -name '*.h' -o -name '*.m' -o
  # -name '*.mm' -o -name '*.swift'` returns nothing, so the glob an earlier
  # draft of this file declared pointed at a directory that does not exist and
  # at zero sources. A pod with no sources to compile is exactly the pod that
  # exists only to carry a static library into the link, which is what the
  # user_target_xcconfig below does.
  s.dependency 'Flutter'
  s.platform = :ios, '15.0'
  s.pod_target_xcconfig = {
    'DEFINES_MODULE' => 'YES',
    'EXCLUDED_ARCHS[sdk=iphonesimulator*]' => 'i386'
  }
  # The linking half, and the reason this is user_target_xcconfig and not
  # pod_target_xcconfig. cargokit's build_pod.dart stops at producing the file:
  # it lipos lib$libName.a into $CARGOKIT_OUTPUT_DIR (build_pod.sh exports that
  # as $PODS_CONFIGURATION_BUILD_DIR/$PRODUCT_NAME) and returns. Nothing in the
  # vendored toolchain then tells the linker about it, and a pod with no
  # vendored_libraries and no -l/-force_load contributes no symbols to the final
  # binary — so the app would build, and DynamicLibrary.process() would find
  # nothing to resolve, which is the original defect in a new shape.
  #
  # The path is $PODS_CONFIGURATION_BUILD_DIR/barechat_core/libbarechat_core.a
  # because PRODUCT_NAME inside the Runner build is `barechat_core` (this pod's
  # name), not the crate's own name.
  #
  # -force_load rather than -l: a static Rust archive is pulled in whole, and
  # -l on a .a whose symbols are never referenced leaves the whole crate
  # unreferenced and out. The app target needs the flag, hence
  # user_target_xcconfig — pod_target_xcconfig only configures this pod, and the
  # pod is not what links Runner.
  #
  # -lsqlite3: rusqlite links the system libsqlite3 and a static archive does
  # not carry that dependency with it, so the app link needs it (48 undefined
  # _sqlite3_* symbols without). It is spelled -Wl,-lsqlite3 on purpose: with
  # use_frameworks! CocoaPods parses a bare -lsqlite3 out of
  # user_target_xcconfig and the flag never reached Pods-Runner.*.xcconfig
  # (measured), while the -Wl, form is passed through verbatim.
  #
  # DEAD_CODE_STRIPPING = NO: -force_load only gets the archive's objects INTO
  # the link; a Release app link also passes -dead_strip, and in an executable
  # that drops every function nothing references. Dart looks the core up by
  # name at run time (DynamicLibrary.process() / dlsym), so nothing references
  # it, and the whole crate was stripped back out: the Release Runner carried
  # no barechat_* symbols at all even though the link line had the
  # -force_load. Measured on a device-SDK Release build: `nm Runner | grep -c
  # ' T _barechat_'` is 0 with stripping on and 149 with it off (the app grows
  # from 37 MB to 130 MB of binary, which is the core itself).
  #
  # STRIP_STYLE = non-global: an App Store archive strips the installed binary
  # with the default style "all", which removes the core's global symbols, and
  # the app then fails at run time with "Failed to lookup symbol
  # barechat_job_poll". non-global strips only local symbols.
  s.user_target_xcconfig = {
    'OTHER_LDFLAGS' => '$(inherited) -force_load "$(PODS_CONFIGURATION_BUILD_DIR)/barechat_core/libbarechat_core.a" -Wl,-lsqlite3',
    'DEAD_CODE_STRIPPING' => 'NO',
    'STRIP_STYLE' => 'non-global'
  }
  s.swift_version = '5.0'
  # The build itself: cargokit's own script, run as a pre-build phase so the
  # static library exists before the app target links. Two details come from
  # reading native/cargokit/build_pod.sh rather than from convention: the
  # script takes the crate directory RELATIVE TO $PODS_TARGET_SRCROOT (it
  # exports CARGOKIT_MANIFEST_DIR=$PODS_TARGET_SRCROOT/$1), and this podspec
  # lives in ios/ while the crate lives in native/, so the path starts with
  # ../. CARGOKIT_DARWIN_PLATFORM_NAME is exported by build_pod.sh from
  # $PLATFORM_NAME, so the same script covers device and simulator without a
  # second code path. The crate directory matches the manifestDir that
  # android/rust_builder/build.gradle hands the Gradle plugin.
  s.script_phase = {
    :name => 'Build BareChat core',
    :script => '"$PODS_TARGET_SRCROOT/../native/cargokit/build_pod.sh" ../native/barechat_core',
    # build_pod.sh ends by symlinking build.db and the built executable to these
    # two names inside BUILT_PRODUCTS_DIR, and Xcode's convention is that naming
    # a script phase's inputs and outputs lets it skip the phase when they are
    # unchanged. Left undeclared, the phase re-ran cargo on every build and the
    # script's own symlinks looked to Xcode like outputs it had never produced.
    :input_files => ['$(BUILT_PRODUCTS_DIR)/cargokit_phony'],
    :output_files => ['$(BUILT_PRODUCTS_DIR)/cargokit_phony_out', '$(PODS_CONFIGURATION_BUILD_DIR)/barechat_core/libbarechat_core.a']
  }
end
