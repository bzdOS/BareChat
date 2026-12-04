import java.util.Properties
import java.io.FileInputStream

plugins {
    id("com.android.application")
    id("kotlin-android")
    // The Flutter Gradle Plugin must be applied after the Android and Kotlin Gradle plugins.
    id("dev.flutter.flutter-gradle-plugin")
}

if (file("google-services.json").exists()) {
    apply(plugin = "com.google.gms.google-services")
}

// `--split-per-abi` makes the Flutter Gradle plugin configure an ABI *split*
// instead of `ndk.abiFilters`, and AGP rejects the two side by side
// (":app: Conflicting configuration : 'armeabi-v7a,arm64-v8a,x86_64' in ndk
// abiFilters cannot be present when splits abi filters are set : arm64-v8a",
// raised while configuring :app — which fails the build in 12s, before any
// Dart or C code is compiled). They express the same knob twice, so when a
// split is requested the split wins and the pinned list below stands only for
// the ordinary, non-split build. Read from the Gradle properties the Flutter
// plugin passes (`-Psplit-per-abi=...`), never from the SDK.
val splitPerAbiRequested: Boolean = listOf("split-per-abi", "splitPerAbi")
    .firstNotNullOfOrNull { providers.gradleProperty(it).orNull }
    ?.toBoolean() ?: false

// UX-audit switch: lets a debug/profile build drop Android's
// FLAG_SECURE so the audit can screenshot the app, on
// `flutter build apk --debug -Pbarechat.screenCapture=true`.
//
// It is read here, at build-configuration time, and lands in the app as a
// compile-time constant `BuildConfig.SCREEN_CAPTURE_ALLOWED`. That constant is
// what MainActivity.kt consults before it will ever CLEAR the flag, so the
// switch has no runtime surface: there is no settings entry, no Dart call and
// no channel message that turns it on. Absent the property it is false, which
// is the normal state for a developer build.
//
// The `release` block below pins the same constant to false regardless of this
// value, so no property, however spelled, can enable screen capture in a
// release build — see flag_secure_release_guard_test.dart, which fails if that
// override is ever removed.
val screenCaptureAllowed: Boolean =
    providers.gradleProperty("barechat.screenCapture").orNull?.toBoolean() ?: false

// UX-audit switch: the accessibility FABs and the DEBUG ribbon are a
// developer tool, but the audit captures them in the frame, where they sit on
// top of the composer and the send button. Same shape as the capture switch
// above: a gradle property read at configuration time and handed to the app as
// a compile-time constant, no runtime surface. A debug build that has to be
// photographed passes `-Pbarechat.devOverlay=false`; the profile and release
// build types pin it to a literal false a few blocks below, so no property can
// put the overlay into a build that is not debug -- and not into the profile
// builds the audit photographs on Android.
val devOverlayAllowed: Boolean =
    providers.gradleProperty("barechat.devOverlay").orNull?.toBoolean() ?: true

dependencies {
    coreLibraryDesugaring("com.android.tools:desugar_jdk_libs:2.1.4") // For flutter_local_notifications // Workaround for: https://github.com/MaikuB/flutter_local_notifications/issues/2286
    implementation("androidx.core:core-ktx:1.17.0") // For Android Auto
    // Builds native/barechat_core (this project's own Rust/matrix-sdk core)
    // for every Android ABI via Cargokit and bundles the resulting
    // libbarechat_core.so as a jniLibs dependency. See
    // android/rust_builder/build.gradle.
    implementation(project(":rust_builder"))
    // REQ-PLAT-039: real fold/hinge posture (FoldingFeature state +
    // orientation) for AdaptiveChatShell — see MainActivity.kt's
    // "im.barechat/fold_state" channel and
    // lib/barechat/features/fold_state.dart. `window` is the core
    // WindowInfoTracker/FoldingFeature API; `window-java` is its
    // Consumer/Executor-based callback adapter
    // (WindowInfoTrackerCallbackAdapter), used here instead of the
    // Kotlin-Flow API so this doesn't need a lifecycleScope/coroutines
    // dependency this app doesn't otherwise use anywhere else in
    // MainActivity.kt. 1.5.1 is the latest stable release of both
    // artifacts (as of this writing; 1.6.0 is still alpha).
    implementation("androidx.window:window:1.5.1")
    implementation("androidx.window:window-java:1.5.1")
}


// Workaround for https://pub.dev/packages/unifiedpush#the-build-fails-because-of-duplicate-classes
configurations.all {
    // Use the latest version published: https://central.sonatype.com/artifact/com.google.crypto.tink/tink-android
    val tink = "com.google.crypto.tink:tink-android:1.17.0"
    // You can also use the library declaration catalog
    // val tink = libs.google.tink
    resolutionStrategy {
        force(tink)
        dependencySubstitution {
            substitute(module("com.google.crypto.tink:tink")).using(module(tink))
        }
    }
}


android {
    namespace = "im.barechat"
    // D7 (decided 2026-08-26): SDK levels are PINNED, not inherited from
    // `flutter.*`. Inheriting means a Flutter SDK upgrade silently moves the
    // app's Play-compliance target and, worse, silently changes which OS
    // behaviours apply — this project already has one instance of that in
    // lib/config/themes.dart, where targetSdk 36 makes Android draw
    // edge-to-edge unconditionally and quietly voids half of REQ-THEME-028 on
    // Android 16. A toolchain upgrade must be its own decision, so the numbers
    // live here. `scripts/check_sdk_pinned.py` fails CI if they drift back to
    // `flutter.*`.
    compileSdk = 36
    ndkVersion = flutter.ndkVersion

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_11
        targetCompatibility = JavaVersion.VERSION_11
        isCoreLibraryDesugaringEnabled = true
    }

    kotlinOptions {
        jvmTarget = JavaVersion.VERSION_11.toString()
    }

    // A release build is signed with the DEBUG key unless android/key.properties
    // supplies a real one. This is what current Flutter templates do, and it is
    // the only arrangement that lets a clean checkout produce a release build at
    // all: the template's `signingConfigs.create("release") { storeFile =
    // file("dummy.keystore") }` pointed at a file that is never committed and is
    // excluded by android/.gitignore's `**/*.keystore`, so on any fresh clone
    // `:app:validateSigningRelease` died with "Keystore file .../dummy.keystore
    // not found" and took the whole release build with it.
    //
    // Deliberately no keystore is added to the repository, not even a throwaway
    // one: `key.properties` is gitignored, so a production key can never reach
    // git through this path, and the debug key is generated by the Android Gradle
    // Plugin on demand. Anyone building for release supplies key.properties
    // (keyAlias/keyPassword/storeFile/storePassword) and gets the real key; a
    // developer with no key.properties gets a working, clearly-not-for-store
    // build instead of a broken one.
    val keystoreProperties = Properties()
    val keystorePropertiesFile = rootProject.file("key.properties")
    val hasReleaseKeystore = keystorePropertiesFile.exists()

    signingConfigs {
        if (hasReleaseKeystore) {
            create("release") {
                keystorePropertiesFile.inputStream().use { keystoreProperties.load(it) }
                keyAlias = keystoreProperties["keyAlias"] as String
                keyPassword = keystoreProperties["keyPassword"] as String
                storeFile = keystoreProperties["storeFile"]?.let { file(it) }
                storePassword = keystoreProperties["storePassword"] as String
            }
        }
    }

    defaultConfig {
        applicationId = "im.barechat"
        // minSdk 24 = Android 7.0. Not a preference: eight bundled plugins
        // declare minSdk 24 themselves (video_player_android,
        // url_launcher_android, shared_preferences_android, local_auth_android,
        // image_picker_android, flutter_local_notifications, app_links,
        // flutter_plugin_android_lifecycle), so 24 is the floor the dependency
        // set imposes. Raising it would drop devices for no gain we currently
        // need; lowering it is impossible without dropping plugins.
        minSdk = 24
        targetSdk = 36
        versionCode = flutter.versionCode
        versionName = flutter.versionName
        // Carries the UX-audit switch into the app as a compile-time constant
        // (see `screenCaptureAllowed` above). Every build type inherits this,
        // and `release` overrides it to false two blocks below.
        buildConfigField("boolean", "SCREEN_CAPTURE_ALLOWED", screenCaptureAllowed.toString())
        // See `devOverlayAllowed` above; the release block overrides it to a
        // literal false.
        buildConfigField("boolean", "DEV_OVERLAY_ALLOWED", devOverlayAllowed.toString())
        if (!splitPerAbiRequested) {
            ndk { // Workaround for https://github.com/flutter/flutter/issues/162153#issuecomment-2612443642
                // Only when no ABI split is requested — see `splitPerAbiRequested`
                // above, which is what `--split-per-abi` needs to get past AGP's
                // "abiFilters cannot be present when splits abi filters are set".
                // Deliberately three ABIs, not four: armeabi-v7a (32-bit ARM,
                // still the floor per minSdk 24's plugin constraints below),
                // arm64-v8a (64-bit ARM, the vast majority of real devices), and
                // x86_64 (Chromebooks and 64-bit emulators/desktops — Play
                // delivers per-device from the appbundle, so this ABI costs
                // nothing to users who don't need it). `x86` (32-bit x86) is
                // excluded on purpose: real devices shipping it are essentially
                // extinct, only stale emulator images use it, and this project's
                // own native core (native/barechat_core, built via cargokit) is
                // only ever built for the ABIs passed to `flutter build
                // ... --target-platform` in .github/workflows/main_deploy.yaml
                // and release.yaml — those must list exactly these three, or the
                // AAB/APK ends up with an ABI split whose libbarechat_core.so is
                // simply missing and crashes at load on that device. See
                // ROADMAP.md / commit history for the 2026-08-28 measurement
                // that found the release build shipping fewer ABIs of
                // libbarechat_core.so than the debug build for exactly this
                // reason (the flag and this list had drifted apart).
                abiFilters += listOf("armeabi-v7a", "arm64-v8a", "x86_64")
            }
        }
    }

    buildFeatures {
        // Needed for BuildConfig.SCREEN_CAPTURE_ALLOWED, which the UX-audit
        // switch compiles into the app.
        buildConfig = true
    }

    buildTypes {
        release {
            // The real key when key.properties is present, otherwise the debug
            // key — see the signingConfigs comment above for why there is no
            // dummy.keystore any more.
            signingConfig = if (hasReleaseKeystore) {
                signingConfigs.getByName("release")
            } else {
                signingConfigs.getByName("debug")
            }
            isMinifyEnabled = true
            isShrinkResources = true
            proguardFiles(getDefaultProguardFile("proguard-android.txt"), "proguard-rules.pro")
            // FLAG_SECURE is unconditional in a release build. `defaultConfig`
            // sets this constant from `-Pbarechat.screenCapture`, and this
            // line overrides it with a literal false, so the audit switch is
            // inert here no matter what the property says — a release build
            // cannot be talked out of FLAG_SECURE by a build flag, a settings
            // entry or a channel message. MainActivity.kt only clears the flag
            // when this constant is true, which here it cannot be.
            buildConfigField("boolean", "SCREEN_CAPTURE_ALLOWED", "false")
            // The accessibility overlay never ships: the constant is a literal
            // false here regardless of `-Pbarechat.devOverlay`, so a release
            // build cannot carry the FABs or the DEBUG ribbon no matter how it
            // was invoked. See dev_overlay_release_guard_test.dart, which fails
            // if that override is ever removed.
            buildConfigField("boolean", "DEV_OVERLAY_ALLOWED", "false")
        }
        // Measured on this file before this block existed:
        //   ./gradlew :app:generateProfileBuildConfig --offline
        //     -> profile/im/barechat/BuildConfig.java: DEV_OVERLAY_ALLOWED = true
        // `defaultConfig` sets the constant from the property and only `release`
        // overrode it, so an Android PROFILE build drew the DEBUG ribbon and the
        // accessibility FABs -- and profile is exactly what the UX audit
        // photographs on Android, which is the frames this whole switch exists
        // to keep clean. Every other platform already hid it there: the Dart
        // default for a build with no `--dart-define` is `kDebugMode`, which is
        // false for profile. So the two disagreed, and only Android had the
        // developer tool in its audit frames.
        //
        // The pin is a literal false, like release's: `-Pbarechat.devOverlay`
        // reaches debug, where the overlay is a tool the audit may want, and
        // reaches nothing else.
        // `getByName("profile")`, not a bare `profile {` and not
        // `create("profile")`: the Android plugin already creates a build type
        // of that name (both were measured — rc=1: "Expression 'profile'
        // cannot be invoked as a function", then "Cannot add a BuildType with
        // name 'profile' as a BuildType with that name already exists"), so
        // this has to configure the existing one.
        getByName("profile") {
            buildConfigField("boolean", "DEV_OVERLAY_ALLOWED", "false")
        }
    }

    // 16 KB page size (Google Play requirement since November 2025): the
    // `webcrypto` pub package (BoringSSL) ships a prebuilt libwebcrypto.so
    // built with 4K page alignment (p_align=0x1000, confirmed with
    // `readelf -lW`/`objdump -p` on the release APK). It reaches this
    // project ONLY transitively -- unifiedpush -> unifiedpush_linux ->
    // webpush_encryption -> webcrypto (see `flutter pub deps --style=compact`)
    // -- for the desktop (Linux) UnifiedPush backend's Web Push payload
    // encryption. Nothing under lib/ imports webcrypto directly
    // (`grep -rn "webcrypto" lib/ pubspec.yaml` is empty), and the actual
    // Android UnifiedPush implementation (unifiedpush_android) does not
    // depend on webcrypto at all -- Flutter's plugin registrant still bundles
    // its Android .so because webcrypto declares Android platform support in
    // its own pubspec, regardless of whether Dart code on this platform ever
    // calls into it. Upstream fixed the alignment (google/webcrypto.dart#239,
    // PR #247, merged 2026-02-10) but has not cut a pub.dev release with the
    // fix as of this writing (latest published is 0.6.1, predates the merge).
    // Until that ships, exclude the unused, misaligned .so from the APK/AAB
    // instead of waiting on upstream or forking the package.
    // `scripts/check_16kb_alignment.py` enforces this stays fixed.
    //
    // `**/libonnxruntime.so` (ONNX Runtime, ~18 MB arm64) is excluded to keep
    // the APK small: lib/barechat/features/onnx_runtime_fetch.dart downloads
    // it (sha256-pinned) on first use of ML sticker background removal and the
    // patched flutter_onnxruntime plugin System.load()s it. The small
    // libonnxruntime4j_jni.so stays packaged.
    packaging {
        jniLibs {
            excludes += setOf("**/libwebcrypto.so", "**/libonnxruntime.so")
        }
    }
}

flutter {
    source = "../.."
}
