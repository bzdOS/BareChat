// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// A poll that is still running when its session is disposed, as an account
// switch disposes one, ends quietly whether it answers or fails.

import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:barechat/barechat/domain/matrix_backend.dart';
import 'package:barechat/barechat/domain/models.dart';
import 'package:barechat/barechat/domain/sync_usecase.dart';

class _Held implements MatrixBackend {
  final answer = Completer<BCSyncResult?>();

  @override
  Future<void> syncStart({String? since}) async {}
  @override
  Future<BCSyncResult?> syncPoll() => answer.future;
  @override
  String? get userId => '@me:localhost';
  @override
  Future<List<BCRoom>> getRooms() async => const [];
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  for (final fails in [true, false]) {
    test('a poll ending after dispose is quiet (fails: $fails)', () async {
      SharedPreferences.setMockInitialValues({});
      final uncaught = <Object>[];
      await runZonedGuarded(() async {
        final backend = _Held();
        final sync = SyncUseCase(backend);
        sync.start(fromLogin: false);
        await Future<void>.delayed(const Duration(milliseconds: 50));
        sync.dispose();
        if (fails) {
          backend.answer.completeError(const SessionClosedError());
        } else {
          backend.answer.complete(
            BCSyncResult('n', rooms: [BCRoom('!r:l', name: 'r')]),
          );
        }
        await Future<void>.delayed(const Duration(milliseconds: 100));
      }, (e, _) => uncaught.add(e));
      expect(uncaught, isEmpty);
    });
  }
}
