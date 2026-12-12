// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later
plugins {
    id("com.android.application")
    id("kotlin-android")
    // The Flutter Gradle Plugin must be applied after the Android and Kotlin Gradle plugins.
    id("dev.flutter.flutter-gradle-plugin")
}

dependencies {
    // flutter_local_notifications requires core library desugaring.
    coreLibraryDesugaring("com.android.tools:desugar_jdk_libs:2.1.4")
    // Builds native/barechat_core (the shared Rust/matrix-sdk core) for every
    // Android ABI via the prebuilt store, and bundles the resulting
    // libbarechat_core.so as this module's jniLibs dependency.
    implementation(project(":rust_builder"))
}

// Workaround for https://pub.dev/packages/unifiedpush#the-build-fails-because-of-duplicate-classes
// (the same resolution the root runner applies).
configurations.all {
    val tink = "com.google.crypto.tink:tink-android:1.17.0"
    resolutionStrategy {
        force(tink)
        dependencySubstitution {
            substitute(module("com.google.crypto.tink:tink")).using(module(tink))
        }
    }
}

android {
    // The shell is its own app, not a second face of im.barechat: a distinct id
    // keeps both installed side by side on one device while the migration
    // runs, so the shell can be started and photographed without replacing
    // the client it hosts.
    namespace = "im.barechat.shell"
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

    defaultConfig {
        applicationId = "im.barechat.shell"
        // Same floor as the root app: eight bundled plugins declare minSdk 24.
        minSdk = 24
        targetSdk = 36
        versionCode = flutter.versionCode
        versionName = flutter.versionName
        ndk {
            abiFilters += listOf("armeabi-v7a", "arm64-v8a", "x86_64")
        }
    }

    buildTypes {
        release {
            // Signed with the debug key until a real keystore is supplied, the
            // same arrangement as the root app: a clean checkout builds.
            signingConfig = signingConfigs.getByName("debug")
        }
    }
}

flutter {
    // The shell Flutter project is shell/ itself; the shared client is a path
    // dependency of it (see shell/pubspec.yaml).
    source = "../.."
}
