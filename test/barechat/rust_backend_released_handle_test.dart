// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

// purpose: An account switch releases the native handle while the screens of
// the account that is leaving can still start a read. Such a call fails as a
// core call does; it must not reach the core with a null pointer, which ended
// the process. A release that comes while a call is inside the core waits for
// it: rust_backend_reinit_releases_handle_test.dart.
import 'dart:ffi';
import 'dart:io';

import 'package:barechat/barechat/backend/rust_sdk_backend.dart';
import 'package:barechat/barechat/domain/matrix_backend.dart';
import 'package:ffi/ffi.dart';
import 'package:flutter_test/flutter_test.dart';

Function? _lookup(String symbol) => switch (symbol) {
      'barechat_destroy' => (Pointer<Void> h) {},
      'barechat_free_string' => (Pointer<Utf8> s) {},
      _ => null,
    };

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('a call after the release fails, on every path off the UI isolate',
      () async {
    final b = RustSdkBackend.withLookup(_lookup, handleAddress: 7);
    b.dispose();
    final calls = <String, Future<Object?> Function()>{
      'getReadUpTo': () => b.getReadUpTo('!r:s'),
      'syncPoll': () => b.syncPoll(),
      'backupState': () => b.backupState(),
      'getProfileField': () => b.getProfileField('k'),
      'startLocationBeacon': () => b.startLocationBeacon('!r:s', 'd', 1),
    };
    for (final MapEntry(:key, :value) in calls.entries) {
      await expectLater(
        value(),
        throwsA(isA<CoreError>()
            .having((e) => e.message, 'message', 'session closed')),
        reason: key,
      );
    }
  });

  test('the handle leaves this isolate only through the checked getter', () {
    final source = File('lib/barechat/backend/rust_sdk_backend.dart')
        .readAsLinesSync()
        .where((l) => !l.trimLeft().startsWith('//'))
        .join('\n');
    expect('_handle.address'.allMatches(source).length, 0);
    expect('_liveHandle.address'.allMatches(source).length, 1);
  });
}
