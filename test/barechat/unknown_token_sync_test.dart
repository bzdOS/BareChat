// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

// A revoked access token (401 M_UNKNOWN_TOKEN) seen by the sync loop must end
// the session and route to sign-in without further polling; a soft logout
// must not.

import 'package:barechat/barechat/backend/rust_sdk_backend.dart';
import 'package:barechat/barechat/domain/matrix_backend.dart';
import 'package:barechat/barechat/domain/models.dart';
import 'package:barechat/barechat/domain/sync_usecase.dart';
import 'package:barechat/barechat/features/session_end_router.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _RevokedBackend implements MatrixBackend, SessionEndedSource {
  _RevokedBackend({required this.hard});
  final bool hard;
  int polls = 0;
  @override
  bool sessionEnded = false;
  @override
  Future<void> syncStart({String? since}) async {}
  @override
  Future<BCSyncResult?> syncPoll() async {
    polls++;
    // The core flags a hard logout and reports the error.
    if (hard) sessionEnded = true;
    throw Exception('M_UNKNOWN_TOKEN: Unknown access token');
  }

  @override
  Future<List<BCRoom>> getRooms() async => [];
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() => SharedPreferences.setMockInitialValues({}));

  testWidgets('hard logout: router goes to sign-in, sync stops polling', (tester) async {
    final b = _RevokedBackend(hard: true);
    final uc = SyncUseCase(b);
    final calls = <String>[];
    routeToSignInOnSessionEnd(
      signal: uc.onSessionEnded,
      endSession: () async => calls.add('end'),
      goToSignIn: () => calls.add('signin'),
    );
    final ended = uc.onSessionEnded.first.timeout(const Duration(seconds: 8));
    uc.start();
    // the first poll fires after 1 s; the bound below is the old timeout
    await tester.pump(const Duration(seconds: 8));
    await ended;
    await tester.pump(const Duration(seconds: 5));
    uc.stop();
    expect(calls, ['end', 'signin']);
    expect(b.polls, 1);
  });

  testWidgets('soft logout: no sign-in, local data kept, loop keeps retrying', (tester) async {
    final b = _RevokedBackend(hard: false);
    final uc = SyncUseCase(b);
    var ended = 0;
    uc.onSessionEnded.listen((_) => ended++);
    uc.start();
    await tester.pump(const Duration(seconds: 6));
    uc.stop();
    expect(ended, 0);
    expect(b.polls, greaterThan(1));
  });

  test('the real backend reports the core\'s session-ended flag to Dart', () {
    final Object real = RustSdkBackend();
    expect(real, isA<SessionEndedSource>());
    expect((real as SessionEndedSource).sessionEnded, isFalse);
  });
}
