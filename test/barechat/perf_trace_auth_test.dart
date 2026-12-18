// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

// A revoked access token (401 M_UNKNOWN_TOKEN) seen by the sync loop must end
// the session, route to the sign-in screen, and leave a `signin_shown`
// count-only line in perf-trace — no token, id or message text.

import 'dart:convert';

import 'package:barechat/barechat/domain/core_error_kind.dart';
import 'package:barechat/barechat/domain/matrix_backend.dart';
import 'package:barechat/barechat/domain/models.dart';
import 'package:barechat/barechat/domain/sync_usecase.dart';
import 'package:barechat/barechat/features/session_end_router.dart';
import 'package:barechat/barechat/perf_trace.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _RevokedBackend implements MatrixBackend, SessionEndedSource {
  _RevokedBackend();
  @override
  bool sessionEnded = false;
  @override
  Future<void> syncStart({String? since}) async {}
  @override
  Future<BCSyncResult?> syncPoll() async {
    sessionEnded = true;
    throw CoreError('M_UNKNOWN_TOKEN: Unknown access token',
        kind: CoreErrorKind.sessionExpired);
  }
  @override
  Future<List<BCRoom>> getRooms() async => [];
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

List<Map<String, dynamic>> authLines() => PerfTrace.recentLines
    .map((l) => jsonDecode(l) as Map<String, dynamic>)
    .where((m) => m['k'] == 'auth')
    .toList();

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() => SharedPreferences.setMockInitialValues({}));

  testWidgets('401 on sync ends the session, shows sign-in, traces signin_shown',
      (tester) async {
    final b = _RevokedBackend();
    final uc = SyncUseCase(b);
    var signedIn = false;
    routeOnSessionEnd(
      signal: uc.onSessionEnded,
      endSession: () async {},
      goToSignIn: () {
        signedIn = true;
        PerfTrace.authEvent('signin_shown');
      },
    );
    final ended = uc.onSessionEnded.first.timeout(const Duration(seconds: 8));
    uc.start();
    // the first poll fires after ~1 s and the revoked token ends the session.
    await tester.pump(const Duration(seconds: 8));
    await ended;
    await tester.pump(const Duration(seconds: 2));
    uc.stop();
    expect(signedIn, isTrue);
    expect(
      authLines().where((m) => m['call'] == 'auth_lost' && m['p'] == 'sync'),
      isNotEmpty,
      reason: authLines().toString(),
    );
    expect(
      authLines().where((m) => m['call'] == 'signin_shown'),
      isNotEmpty,
      reason: authLines().toString(),
    );
    // Count-only: no token, id or message text may leak into the trace.
    for (final m in authLines()) {
      expect(
        m.keys.toSet().difference({'t', 'src', 'k', 'call', 'p'}),
        isEmpty,
        reason: m.toString(),
      );
    }
  });

  testWidgets('unclassified 401 on sync still traces auth_lost(sync)',
      (tester) async {
    final b = _UnClassifiedBackend();
    final uc = SyncUseCase(b);
    var signedIn = false;
    routeOnSessionEnd(
      signal: uc.onSessionEnded,
      endSession: () async {},
      goToSignIn: () {
        signedIn = true;
        PerfTrace.authEvent('signin_shown');
      },
    );
    final ended = uc.onSessionEnded.first.timeout(const Duration(seconds: 8));
    uc.start();
    await tester.pump(const Duration(seconds: 8));
    await ended;
    await tester.pump(const Duration(seconds: 2));
    uc.stop();
    expect(signedIn, isTrue);
    expect(
      authLines().where((m) => m['call'] == 'auth_lost' && m['p'] == 'sync'),
      isNotEmpty,
      reason: authLines().toString(),
    );
  });
}

class _UnClassifiedBackend implements MatrixBackend, SessionEndedSource {
  _UnClassifiedBackend();
  @override
  bool sessionEnded = false;
  @override
  Future<void> syncStart({String? since}) async {}
  @override
  Future<BCSyncResult?> syncPoll() async {
    sessionEnded = true;
    // The broad kind is absent (unclassified), but the core's dedicated
    // auth-lost signal is set: a revoked token still traces auth_lost(sync)
    // through the typed flag, with no Dart errcode match.
    throw CoreError('M_UNKNOWN_TOKEN: Unknown access token', authLost: true);
  }

  @override
  Future<List<BCRoom>> getRooms() async => [];
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
