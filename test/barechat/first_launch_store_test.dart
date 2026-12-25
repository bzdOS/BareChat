// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// Property: with no session on disk the sign-in form does not wait for secure
// storage, and a sign-in pressed early waits for it; with a session nothing is
// shown before the store key is read.
import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:barechat/barechat/app/store_key_service.dart';
import 'package:barechat/barechat/barechat_backend.dart';
import 'package:barechat/barechat/ui/login.dart';
import 'package:barechat/config/setting_keys.dart' as cfg;
import 'package:barechat/l10n/l10n.dart';

import '../mocks/mock_matrix_backend.dart';

/// Secure storage that answers after 20 seconds, as a first launch on a busy
/// device does.
class _SlowStoreKeys extends StoreKeyService {
  _SlowStoreKeys({this.fails = false})
    : super(storage: const FlutterSecureStorage());

  final bool fails;

  @override
  Future<String> keyFor(String dbPath, {String Function(int n)? randomB64}) =>
      Future<String>.delayed(const Duration(seconds: 20), () {
        // Timed out, not refused: a Linux host without a session bus may go on
        // unencrypted after a refusal.
        if (fails) throw TimeoutException('keystore');
        return 'a2V5';
      });
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory dir;
  late MockMatrixBackend backend;

  setUp(() async {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    await cfg.AppSettings.init(loadWebConfigFile: false);
    dir = Directory.systemTemp.createTempSync('barechat_first_launch_');
    BareChatBackend.enableTestMode();
    backend = MockMatrixBackend();
    when(() => backend.login(any(), any(), any())).thenAnswer((_) async {});
    BareChatBackend.injectTestBackend(backend);
    BareChatBackend().storeKeys = _SlowStoreKeys();
  });

  tearDown(() {
    BareChatBackend.resetBackend();
    BareChatBackend.disableTestMode();
    dir.deleteSync(recursive: true);
  });

  /// What start-up does: the splash until [BareChatBackend.init] completes,
  /// then the app, which with no session is the sign-in form.
  Future<void> start(WidgetTester tester) async {
    BareChatBackend().openSignedOutStoreBeside = true;
    final init = BareChatBackend().init(dbPath: '${dir.path}/barechat.db');
    await tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: L10n.localizationsDelegates,
        supportedLocales: L10n.supportedLocales,
        home: FutureBuilder<void>(
          future: init,
          builder: (context, snapshot) =>
              snapshot.connectionState == ConnectionState.done
              ? const BCLogin()
              : const Text('splash'),
        ),
      ),
    );
    for (var i = 0; i < 10; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
  }

  testWidgets('no session: the form is there within a second and an early '
      'sign-in waits for the store', (tester) async {
    await start(tester);
    expect(find.byType(BCLogin), findsOneWidget);
    expect(find.byType(TextField), findsWidgets);

    var signedIn = false;
    BareChatBackend()
        .login('https://example.org', 'alice', 'pw')
        .then((_) => signedIn = true);
    await tester.pump(const Duration(seconds: 10));
    expect(signedIn, isFalse);
    verifyNever(() => backend.login(any(), any(), any()));

    await tester.pump(const Duration(seconds: 11));
    await tester.pump();
    expect(signedIn, isTrue);
    verify(() => backend.login(any(), any(), any())).called(1);
  });

  testWidgets('with a session nothing is shown before the key is read', (
    tester,
  ) async {
    File('${dir.path}/barechat.db/session.json')
      ..createSync(recursive: true)
      ..writeAsStringSync('{}');
    await start(tester);
    expect(find.byType(BCLogin), findsNothing);
    await tester.pump(const Duration(seconds: 17));
    expect(find.byType(BCLogin), findsNothing);
    await tester.pump(const Duration(seconds: 4));
    await tester.pumpAndSettle();
    expect(find.byType(BCLogin), findsOneWidget);
  });

  testWidgets('a store that cannot be opened fails storeReady and the early '
      'sign-in', (tester) async {
    BareChatBackend().storeKeys = _SlowStoreKeys(fails: true);
    await start(tester);
    Object? ready;
    Object? signIn;
    BareChatBackend().storeReady.catchError((Object e) {
      ready = e;
    });
    BareChatBackend().login('https://example.org', 'alice', 'pw').catchError((
      Object e,
    ) {
      signIn = e;
    });
    await tester.pump(const Duration(seconds: 21));
    await tester.pump();
    expect(ready, isA<StoreKeyUnavailableException>());
    expect(signIn, isA<StoreKeyUnavailableException>());
    verifyNever(() => backend.login(any(), any(), any()));
  });
}
