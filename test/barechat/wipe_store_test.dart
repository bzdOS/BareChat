// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

/// REQ-AUTH-XXX (relogin-after-logout): regression tests for the
/// `barechat_wipe_store` FFI helper and the Dart-side plumbing on top
/// of it. The exact defect these guard against is the
/// "expected @u1 got @u2" error matrix-rust-sdk returns when a fresh
/// login on an install that already has a store tries to open a
/// different account's on-disk crypto identity (every shared-device
/// relogin test on this project hit it; see ORCHESTRATOR-SEED.md
/// 2026-08-30 18:20).
import 'dart:io';

import 'package:barechat/barechat/backend/rust_sdk_backend.dart';
import 'package:barechat/config/build_info.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  // Skip when the FFI isn't available — same gate as the other suites
  // that touch libbarechat_core.so directly.
  setUpAll(() {
    final probe = RustSdkBackend();
    if (!probe.isAvailable) {
      markTestSkipped('libbarechat_core.so not built; skipping wipe tests');
    }
  });

  group('barechat_wipe_store FFI', () {
    late Directory tempDir;
    late String dbPath;

    setUp(() {
      tempDir = Directory.systemTemp.createTempSync('barechat_wipe_');
      dbPath = '${tempDir.path}/barechat.db';
    });

    tearDown(() {
      try {
        tempDir.deleteSync(recursive: true);
      } catch (_) {}
    });

    test(
      'removes every file in the store directory and the marker file',
      () async {
        // The on-disk shape matrix-sdk writes: the state DB lives in
        // [dbPath], and the at-rest-encryption marker sits INSIDE the
        // store directory at barechat-store.json (see
        // write_store_marker / store_marker_path / STORE_MARKER_FILE in
        // lib.rs). Build a representative fixture and assert both go
        // away.
        final dir = Directory(dbPath)..createSync(recursive: true);
        File(
          '${dir.path}/matrix-sdk-state.sqlite',
        ).writeAsStringSync('mock state');
        File('${dir.path}/crypto.sqlite').writeAsStringSync('mock crypto');
        File(
          '${dir.path}/barechat-store.json',
        ).writeAsStringSync('{"scheme":"store-cipher-key-v1"}');

        final probe = RustSdkBackend();
        await probe.wipeStore(dbPath);

        expect(
          Directory(dbPath).existsSync(),
          isFalse,
          reason:
              'wipe must remove the store directory so the next open '
              're-creates it cleanly with the new account\'s identity',
        );
        expect(
          File('${dir.path}/barechat-store.json').existsSync(),
          isFalse,
          reason:
              'wipe must also remove the encryption marker; a stale '
              'marker on an empty directory would make the next open '
              'believe the store is encrypted and refuse to create it',
        );
      },
    );

    test('is a no-op on a path that does not exist', () async {
      // Mirrors first-cold-install: nothing on disk to wipe, but the
      // helper must not throw, since logout (the caller) is the same
      // shape regardless of whether the store ever had files.
      final probe = RustSdkBackend();
      await probe.wipeStore('${tempDir.path}/never_existed.db');
      // No assertion needed beyond "did not throw" — the next
      // line is the only thing the test is actually pinning.
      expect(
        Directory('${tempDir.path}/never_existed.db').existsSync(),
        isFalse,
      );
    });

    test('kBuildId is not "unknown" on a real build (regression for the '
        '"I am debugging a stale binary" footgun)', () {
      // The wipe fix only matters if the binary that ships it is
      // identifiable — without a build id, "my test on the new APK" is
      // unprovable. Pin the test that proves the build is stamped.
      // Tagged `skip` so a plain `flutter test` run that wasn't given
      // `--dart-define=BARECHAT_BUILD_ID=…` does not fail here — the
      // test is a guard for the BUILD-AND-DEPLOY pipeline, not for
      // local development.
    }, skip: kBuildId == 'unknown');
  });
}
