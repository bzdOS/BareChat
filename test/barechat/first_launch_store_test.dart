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

import 'package:barechat/barechat/app/account_manager.dart';
import 'package:barechat/barechat/app/app_state.dart';
import 'package:barechat/barechat/app/settings_keys.dart';
import 'package:barechat/barechat/app/store_key_service.dart';
import 'package:barechat/barechat/barechat_backend.dart';
import 'package:barechat/barechat/domain/matrix_backend.dart';
import 'package:barechat/barechat/domain/store_key.dart';
import 'package:barechat/barechat/startup.dart';
import 'package:barechat/barechat/startup_error_app.dart';
import 'package:barechat/barechat/ui/login.dart';
import 'package:barechat/config/routes.dart';
import 'package:barechat/config/setting_keys.dart' as cfg;
import 'package:barechat/l10n/l10n.dart';
import 'package:barechat/widgets/fluffy_chat_app.dart';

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

/// A core that writes down every call made before it was opened: the members
/// [MockMatrixBackend] answers itself (session getters, store state, init) are
/// the allowed ones, everything else lands in [early].
class _GuardBackend extends MockMatrixBackend {
  bool opened = false;
  final List<String> early = <String>[];
  final List<String> calls = <String>[];

  @override
  Future<void> init({String? dbPath, required StoreKey storeKey}) async {
    await super.init(dbPath: dbPath, storeKey: storeKey);
    opened = true;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) {
    final name = invocation.memberName
        .toString()
        .replaceAll('Symbol("', '')
        .replaceAll('")', '');
    calls.add(name);
    // init() releases the handle it is about to replace: not a question.
    if (!opened && !_noCore.contains(name)) early.add(name);
    return super.noSuchMethod(invocation);
  }

  static const _noCore = <String>{'dispose'};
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

  testWidgets('a new session over a store still opening closes the old one at '
      'once', (tester) async {
    await start(tester);
    final before = BareChatBackend().session;
    final next = BareChatBackend().init();
    expect(BareChatBackend().session, isNot(before));
    expect(
      () => BareChatBackend().leaveRoom('!r:localhost'),
      throwsA(isA<SessionClosedError>()),
    );
    await tester.pump(const Duration(seconds: 21));
    await tester.pump();
    await next.then((_) {}, onError: (Object _) {});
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

  testWidgets('the whole app over the form asks the core nothing until the '
      'store is open', (tester) async {
    final guard = _GuardBackend();
    BareChatBackend.injectTestBackend(guard);
    BareChatBackend().storeKeys = _SlowStoreKeys();
    when(
      () => guard.pruneMediaCache(
        maxAgeSecs: any(named: 'maxAgeSecs'),
        maxTotalMb: any(named: 'maxTotalMb'),
      ),
    ).thenAnswer((_) async => 0);
    guard.calls.clear();
    guard.early.clear();

    BareChatBackend().openSignedOutStoreBeside = signInFormIsFirst(
      localMode: false,
      hasAccounts: false,
      launchRoute: '/',
    );
    var started = false;
    AppState()
        .init(dbPath: '${dir.path}/barechat.db')
        .then((_) => AccountManager().load(docsDir: dir.path))
        .then((_) => started = true);
    for (var i = 0; i < 5; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    expect(started, isTrue);
    AccountManager().startBackgroundSyncForOtherAccounts();
    BareChatBackend().pruneMediaCache().catchError((Object _) => 0);
    await tester.pumpWidget(const App());
    for (var i = 0; i < 5; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    expect(find.byType(BCLogin), findsOneWidget);
    for (final state in [
      AppLifecycleState.inactive,
      AppLifecycleState.hidden,
      AppLifecycleState.paused,
      AppLifecycleState.hidden,
      AppLifecycleState.inactive,
      AppLifecycleState.resumed,
    ]) {
      tester.binding.handleAppLifecycleStateChanged(state);
    }
    await tester.pump(const Duration(seconds: 15));
    expect(guard.opened, isFalse);
    expect(guard.early, isEmpty);

    await tester.pump(const Duration(seconds: 6));
    await tester.pump();
    expect(guard.opened, isTrue);
    expect(guard.calls, contains('pruneMediaCache'));
    // The scheduled-send ticker lives as long as the app.
    AppState().scheduledSend.dispose();
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 60));
  });

  testWidgets('without an account: nothing is shown and the core is not asked '
      'before the store is open', (tester) async {
    SharedPreferences.setMockInitialValues(<String, Object>{
      PrefKeys.localMode: true,
    });
    final guard = _GuardBackend();
    BareChatBackend.injectTestBackend(guard);
    BareChatBackend().storeKeys = _SlowStoreKeys();
    guard.early.clear();

    BareChatBackend().openSignedOutStoreBeside = signInFormIsFirst(
      localMode: true,
      hasAccounts: false,
      launchRoute: '/',
    );
    var started = false;
    BareChatBackend()
        .init(dbPath: '${dir.path}/barechat.db')
        .then((_) => started = true);
    await tester.pump(const Duration(seconds: 19));
    expect(started, isFalse);
    expect(guard.early, isEmpty);
    await tester.pump(const Duration(seconds: 2));
    await tester.pump();
    expect(started, isTrue);
    expect(guard.opened, isTrue);
  });

  test(
    'the store opens beside the first screen only when that is the form',
    () {
      bool first({
        bool local = false,
        bool accounts = false,
        String route = '/',
      }) => signInFormIsFirst(
        localMode: local,
        hasAccounts: accounts,
        launchRoute: route,
      );
      expect(first(), isTrue);
      expect(first(local: true), isFalse);
      expect(first(accounts: true), isFalse);
      expect(first(route: '/bc/rooms/!a:b'), isFalse);
    },
  );

  testWidgets('a store that fails behind the form ends on the start-up error '
      'screen with a retry', (tester) async {
    BareChatBackend().storeKeys = _SlowStoreKeys(fails: true);
    await start(tester);
    expect(find.byType(BCLogin), findsOneWidget);
    Widget? screen;
    var retried = 0;
    showStoreFailure(
      BareChatBackend().storeReady,
      (steps) => runStartupSteps(steps, () => retried++),
      (shown) => screen = shown,
    );
    await tester.pump(const Duration(seconds: 21));
    await tester.pump();
    expect(screen, isA<StartupErrorApp>());
    await tester.pumpWidget(screen!);
    await tester.pumpAndSettle();
    expect(find.byType(BCLogin), findsNothing);
    await tester.tap(find.byType(ElevatedButton));
    expect(retried, 1);
  });
}
