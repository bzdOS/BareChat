// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

// REQ-AUTH-013 (hard logout, no requirement of its own): the core's session
// view decides hard vs soft end; Dart parses it, signals once, and routes
// (wipe only on hard). The JSON samples follow the serde output of the
// core's SessionView (native/barechat_core/src/session_model.rs, pinned by
// tests_session_model.rs view_serializes_snake_case and
// tests_session_wiring.rs): snake_case, tagged EndReason.

import 'dart:async';
import 'dart:convert';

import 'package:barechat/barechat/domain/matrix_backend.dart';
import 'package:barechat/barechat/domain/models.dart';
import 'package:barechat/barechat/domain/sync_core_state.dart';
import 'package:barechat/barechat/domain/sync_usecase.dart';
import 'package:barechat/barechat/features/session_end_router.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

const _active =
    '{"phase":"synced","last_ok_ms":1000,"last_error_kind":"none","consecutive_failures":0,'
    '"session_ended":false,"session":{"route":"chats","status":{"kind":"synced","last_ok_ms":1000,'
    '"failing_since_ms":0,"error_kind":"none","consecutive_failures":0},"ended_reason":null,"keep_account":false}}';
const _soft =
    '{"phase":"failing","last_ok_ms":1000,"last_error_kind":"auth","consecutive_failures":1,'
    '"session_ended":false,"session":{"route":"sign_in","status":{"kind":"ended","last_ok_ms":1000,'
    '"failing_since_ms":0,"error_kind":"auth","consecutive_failures":0},'
    '"ended_reason":{"kind":"unknown_token","soft_logout":true},"keep_account":true}}';
const _hard =
    '{"phase":"failing","last_ok_ms":1000,"last_error_kind":"auth","consecutive_failures":1,'
    '"session_ended":true,"session":{"route":"sign_in","status":{"kind":"ended","last_ok_ms":1000,'
    '"failing_since_ms":0,"error_kind":"auth","consecutive_failures":0},'
    '"ended_reason":{"kind":"unknown_token","soft_logout":false},"keep_account":false}}';

BCSyncState _parse(String s) => BCSyncState.fromJson(jsonDecode(s) as Map<String, dynamic>);

class _Backend implements MatrixBackend, SyncStateSource {
  _Backend(this.state);
  BCSyncState state;
  @override
  Future<BCSyncState> readSyncState() async => state;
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

  group('BCSyncState parses the core session view', () {
    test('active', () {
      final s = _parse(_active);
      expect(s.session!.route, 'chats');
      expect(s.session!.statusKind, 'synced');
      expect(s.session!.endedReason, isNull);
      expect(s.session!.keepAccount, isFalse);
      expect(s.sessionOver, isFalse);
      expect(s.sessionEnd, isNull);
    });
    test('soft logout keeps the account', () {
      final s = _parse(_soft);
      expect(s.sessionEnded, isFalse, reason: 'legacy flag is hard-only');
      expect(s.session!.route, 'sign_in');
      expect(s.session!.statusKind, 'ended');
      expect(s.session!.endedReason, 'unknown_token');
      expect(s.session!.keepAccount, isTrue);
      expect(s.sessionOver, isTrue);
      expect(s.sessionEnd!.keepAccount, isTrue);
      expect(s.sessionEnd!.reason, 'unknown_token');
    });
    test('hard end does not keep the account', () {
      final s = _parse(_hard);
      expect(s.sessionEnded, isTrue);
      expect(s.session!.keepAccount, isFalse);
      expect(s.sessionEnd!.keepAccount, isFalse);
    });
    test('a library without the session view falls back to the legacy flag', () {
      final s = BCSyncState.fromJson({'phase': 'idle', 'session_ended': true});
      expect(s.session, isNull);
      expect(s.sessionEnd!.keepAccount, isFalse);
      expect(BCSyncState.fromJson({'phase': 'idle'}).sessionEnd, isNull);
    });
  });

  group('SyncUseCase signals the end once, with keep_account', () {
    Future<List<BCSessionEnd>> run(WidgetTester tester, String json) async {
      final uc = SyncUseCase(_Backend(_parse(json)));
      final got = <BCSessionEnd>[];
      uc.onSessionEnded.listen(got.add);
      uc.start();
      await tester.pump(const Duration(seconds: 5));
      await tester.pump(const Duration(milliseconds: 50));
      uc.stop();
      return got;
    }

    testWidgets('soft', (tester) async {
      final got = await run(tester, _soft);
      expect(got.length, 1);
      expect(got.single.keepAccount, isTrue);
      expect(got.single.reason, 'unknown_token');
    });
    testWidgets('hard', (tester) async {
      final got = await run(tester, _hard);
      expect(got.length, 1);
      expect(got.single.keepAccount, isFalse);
    });
    testWidgets('active emits nothing', (tester) async {
      expect(await run(tester, _active), isEmpty);
    });
  });

  group('router', () {
    late StreamController<BCSessionEnd> c;
    late int wiped, toSignIn, toSignInKeep;
    late StreamSubscription<BCSessionEnd> sub;
    setUp(() {
      c = StreamController<BCSessionEnd>.broadcast();
      wiped = toSignIn = toSignInKeep = 0;
      sub = routeOnSessionEnd(
        signal: c.stream,
        endSession: () async => wiped++,
        goToSignIn: () => toSignIn++,
        goToSignInKeepAccount: (_) => toSignInKeep++,
      );
    });
    tearDown(() async {
      await sub.cancel();
      await c.close();
    });

    test('hard end wipes and goes to sign-in', () async {
      c.add(const BCSessionEnd.hard());
      await Future<void>.delayed(Duration.zero);
      expect((wiped, toSignIn, toSignInKeep), (1, 1, 0));
    });
    test('soft end never wipes', () async {
      c.add(const BCSessionEnd(keepAccount: true, reason: 'unknown_token'));
      await Future<void>.delayed(Duration.zero);
      expect((wiped, toSignIn, toSignInKeep), (0, 0, 1));
    });
  });
}
