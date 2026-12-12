# barechat_shell

Thin platform shell hosting the shared BareChat client as a separate Flutter
project.

The shell exists only to do what the shared client cannot: provide the
platform window and runner, and (on each platform) the small amount of glue
the platform demands. All application logic — Matrix protocol, E2EE, sync,
storage, UI — lives in the root `barechat` package and is reached through a
path dependency (`barechat: path: ../`). The entrypoint in `lib/main.dart`
forwards straight to `package:barechat/main.dart`; there is no shell-specific
logic and no shell-specific test layer — the common barechat test set is the
single test layer.

## Layout

- `lib/main.dart` — entrypoint, forwards to the shared client.
- `linux/` — GTK runner (CMake, application id `im.barechat`).
- `android/` — Gradle runner (application id `im.barechat.shell`, so the
  shell and the client it hosts can be installed side by side during the
  migration). It builds the shared Rust core through `android/rust_builder`
  exactly as the root runner does, and its activity answers the
  `im.barechat/test_login` channel so a debug launch carrying the
  `im.barechat.TEST_LOGIN` extra signs in without typing.
- `ios/`, `macos/`, `windows/` — platform runners added per platform as the
  shell takes over that platform.

## Relationship to the top-level platform folders

The top-level `android/`, `ios/`, `linux/`, `macos/` folders are frozen
(deletion only) and remain the production build until the shell build is
switched in. See `MIGRATION.md` for the switch plan and why both builds
exist during the transition.

## Building

```sh
flutter pub get
flutter build linux          # debug bundle
flutter build linux --release
flutter build apk --debug --target-platform android-x64
```

The Linux bundle starts the client and renders its chat list. The Android
APK needs `android/local.properties` (`sdk.dir`, `flutter.sdk`), and its
debug build takes `libbarechat_core.so` for the built ABIs from the shared
core store (`scripts/build-core.sh` fills it).
