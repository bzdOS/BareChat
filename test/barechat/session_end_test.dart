// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

// REQ-AUTH-013 (hard logout, no requirement of its own): a hard logout (server ended the session for good) must route
// to sign-in; a soft logout must not.

import 'dart:async';

import 'package:barechat/barechat/domain/matrix_backend.dart';
import 'package:barechat/barechat/domain/models.dart';
import 'package:barechat/barechat/domain/sync_usecase.dart';
import 'package:barechat/barechat/features/session_end_router.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _FakeBackend implements MatrixBackend, SessionEndedSource {
  _FakeBackend(this.sessionEnded);
  @override
  bool sessionEnded;
  @override
  Future<void> syncStart({String? since}) async {}
  @override
  Future<BCSyncResult?> syncPoll() async => null;
  @override
  Future<List<BCRoom>> getRooms() async => [];
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() => SharedPreferences.setMockInitialValues({}));

  testWidgets('hard logout flag makes SyncUseCase stop and emit onSessionEnded', (tester) async {
    final uc = SyncUseCase(_FakeBackend(true));
    var fired = 0;
    uc.onSessionEnded.listen((_) => fired++);
    final ended = uc.onSessionEnded.first.timeout(const Duration(seconds: 5));
    uc.start();
    // the first poll fires after 1 s; the bound below is the old timeout
    await tester.pump(const Duration(seconds: 5));
    await ended;
    await tester.pump(const Duration(milliseconds: 50));
    expect(fired, 1);
    uc.stop();
  });

  testWidgets('no hard-logout flag (soft logout) emits nothing', (tester) async {
    final uc = SyncUseCase(_FakeBackend(false));
    var fired = 0;
    uc.onSessionEnded.listen((_) => fired++);
    uc.start();
    await tester.pump(const Duration(milliseconds: 2500));
    uc.stop();
    expect(fired, 0);
  });

  test('router: signal ends the session then goes to sign-in', () async {
    final c = StreamController<void>.broadcast();
    final calls = <String>[];
    routeToSignInOnSessionEnd(
      signal: c.stream,
      endSession: () async => calls.add('end'),
      goToSignIn: () => calls.add('signin'),
    );
    c.add(null);
    await Future<void>.delayed(Duration.zero);
    await Future<void>.delayed(Duration.zero);
    expect(calls, ['end', 'signin']);
  });

  testWidgets('router: a second hard logout after re-sign-in is handled again', (tester) async {
    final c = StreamController<void>.broadcast();
    final calls = <String>[];
    routeToSignInOnSessionEnd(
      signal: c.stream,
      endSession: () async => calls.add('end'),
      goToSignIn: () => calls.add('signin'),
    );
    c.add(null);
    await tester.pump(const Duration(milliseconds: 20));
    // User signed in again; the new session's token is revoked later.
    c.add(null);
    await tester.pump(const Duration(milliseconds: 20));
    expect(calls, ['end', 'signin', 'end', 'signin']);
  });

  testWidgets('router: no signal, no navigation', (tester) async {
    final c = StreamController<void>.broadcast();
    final calls = <String>[];
    routeToSignInOnSessionEnd(
      signal: c.stream,
      endSession: () async => calls.add('end'),
      goToSignIn: () => calls.add('signin'),
    );
    await tester.pump(const Duration(milliseconds: 20));
    expect(calls, isEmpty);
  });
}
