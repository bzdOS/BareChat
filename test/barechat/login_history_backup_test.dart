// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// A successful sign-in asks the backend once to ensure the history backup
// (so a later device can read earlier encrypted history): a new recovery key
// is shown once, an existing backup shows nothing, and a backup this device
// cannot open yet offers the existing recover-backup screen in a snack bar. None
// of it may hold up or fail the sign-in itself.
import 'dart:async';

import 'package:barechat/barechat/app/account_manager.dart';
import 'package:barechat/barechat/barechat_backend.dart';
import 'package:barechat/barechat/domain/history_backup_capable.dart';
import 'package:barechat/barechat/ui/generated/keys.g.dart' show LoginKeys, DialogIds;
import 'package:barechat/barechat/ui/login.dart';
import 'package:barechat/config/setting_keys.dart' as cfg;
import 'package:barechat/l10n/l10n.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/test/test_flutter_secure_storage_platform.dart';
import 'package:flutter_secure_storage_platform_interface/flutter_secure_storage_platform_interface.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:mocktail/mocktail.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../mocks/mock_matrix_backend.dart';

const _key = 'EsTc 1234 abcd 5678 EFGH';

class _Backend extends MockMatrixBackend implements HistoryBackupCapable {
  _Backend(this.onEnsure);
  final Future<Map<String, dynamic>> Function() onEnsure;
  int ensureCalls = 0;

  @override
  Future<Map<String, dynamic>> ensureHistoryBackup() {
    ensureCalls++;
    return onEnsure();
  }

  @override
  Future<Map<String, dynamic>> resetHistoryBackup() =>
      throw UnimplementedError('not used by the sign-in tests');
}

/// A keyring that takes no recovery key.
class _NoKeyStorage extends TestFlutterSecureStoragePlatform {
  _NoKeyStorage(super.data);

  @override
  Future<void> write({
    required String key,
    required String value,
    required Map<String, String> options,
  }) async {
    if (key.startsWith('recovery_key_')) throw Exception('no secure storage');
    await super.write(key: key, value: value, options: options);
  }
}

Future<_Backend> _signIn(
  WidgetTester tester,
  Future<Map<String, dynamic>> Function() onEnsure, {
  TestFlutterSecureStoragePlatform? storage,
}) async {
  SharedPreferences.setMockInitialValues(<String, Object>{});
  await cfg.AppSettings.init(loadWebConfigFile: false);
  FlutterSecureStoragePlatform.instance =
      storage ?? TestFlutterSecureStoragePlatform(<String, String>{});
  BareChatBackend.enableTestMode();
  final backend = _Backend(onEnsure);
  when(() => backend.discoverHomeserver(any())).thenAnswer(
    (_) async => 'https://example.org',
  );
  when(() => backend.login(any(), any(), any())).thenAnswer((_) async {
    backend.fakeLogin('alice', 'https://example.org');
  });
  BareChatBackend.injectTestBackend(backend);
  await BareChatBackend().init(dbPath: ':memory:');

  final router = GoRouter(
    initialLocation: '/bc/login',
    routes: [
      GoRoute(path: '/bc/login', builder: (_, _) => const BCLogin()),
      GoRoute(
        path: '/bc/rooms',
        builder: (_, _) => const Scaffold(body: Text('ROOMS_SCREEN')),
      ),
      GoRoute(
        path: '/bc/settings/backup',
        builder: (_, _) => const Scaffold(body: Text('RECOVER_SCREEN')),
      ),
    ],
  );
  await tester.pumpWidget(
    MaterialApp.router(
      routerConfig: router,
      localizationsDelegates: L10n.localizationsDelegates,
      supportedLocales: L10n.supportedLocales,
    ),
  );
  await tester.pumpAndSettle();
  await tester.enterText(find.byKey(LoginKeys.homeserver), 'https://example.org');
  await tester.enterText(find.byKey(LoginKeys.username), 'alice');
  await tester.enterText(find.byKey(LoginKeys.password), 'pw');
  await tester.pump();
  await tester.ensureVisible(find.text('Sign in'));
  await tester.tap(find.text('Sign in'));
  // The server check has a 400 ms floor; bounded pumps, not pumpAndSettle.
  for (var i = 0; i < 30; i++) {
    await tester.pump(const Duration(milliseconds: 100));
  }
  return backend;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(AccountManager.resetForTest);

  tearDown(() {
    AccountManager.resetForTest();
    BareChatBackend.resetBackend();
    BareChatBackend.disableTestMode();
  });

  testWidgets('sign-in calls ensureHistoryBackup once and reaches the rooms '
      'even when it never completes', (tester) async {
    final never = Completer<Map<String, dynamic>>();
    final b = await _signIn(tester, () => never.future);
    expect(find.text('ROOMS_SCREEN'), findsOneWidget);
    expect(b.ensureCalls, 1);
  });

  testWidgets('sign-in reaches the rooms when ensureHistoryBackup throws',
      (tester) async {
    final b = await _signIn(tester, () async => throw Exception('boom $_key'));
    expect(find.text('ROOMS_SCREEN'), findsOneWidget);
    expect(b.ensureCalls, 1);
    expect(find.text(_key), findsNothing);
  });

  testWidgets('a newly created recovery key is kept and the notice leads to '
      'the backup page', (tester) async {
    final b = await _signIn(
      tester,
      () async => {'state': 'created', 'recovery_key': _key},
    );
    expect(b.ensureCalls, 1);
    expect(await BareChatBackend().unsavedRecoveryKey(), _key);
    // A non-blocking notice, no dialog unasked and no key in it.
    expect(
      find.text(
        'A key backup was created. Save your recovery key: without it your earlier messages will not open on a new device.',
      ),
      findsOneWidget,
    );
    expect(find.text(_key), findsNothing);
    expect(find.bySemanticsIdentifier(DialogIds.secretCopy), findsNothing);
    await tester.tap(find.text('Show recovery key'));
    await tester.pumpAndSettle();
    expect(find.text('RECOVER_SCREEN'), findsOneWidget);
  });

  testWidgets('with no secure storage the new key is shown at once, copyable',
      (tester) async {
    final held = <String, String>{};
    await _signIn(
      tester,
      () async => {'state': 'created', 'recovery_key': _key},
      storage: _NoKeyStorage(held),
    );
    final copied = <String>[];
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      SystemChannels.platform,
      (call) async {
        if (call.method == 'Clipboard.setData') {
          copied.add((call.arguments as Map)['text'] as String);
        }
        return null;
      },
    );
    addTearDown(() => tester.binding.defaultBinaryMessenger
        .setMockMethodCallHandler(SystemChannels.platform, null));
    await tester.tap(find.bySemanticsIdentifier(DialogIds.secretCopy));
    await tester.pumpAndSettle();
    expect(copied, [_key]);
    expect(held.values, isNot(contains(_key)));
  });

  testWidgets('an existing backup shows nothing', (tester) async {
    final b = await _signIn(tester, () async => {'state': 'enabled'});
    expect(b.ensureCalls, 1);
    expect(find.text('Your recovery key'), findsNothing);
    expect(find.text('RECOVER_SCREEN'), findsNothing);
    expect(find.text('ROOMS_SCREEN'), findsOneWidget);
  });

  testWidgets('a backup needing the recovery key stays on the rooms and '
      'offers Restore in a snack bar', (tester) async {
    final b = await _signIn(
      tester,
      () async => {'state': 'needs_recovery_key'},
    );
    expect(b.ensureCalls, 1);
    expect(find.text('Your recovery key'), findsNothing);
    // No navigation: still on the post-login route.
    expect(find.text('RECOVER_SCREEN'), findsNothing);
    expect(find.text('ROOMS_SCREEN'), findsOneWidget);
    expect(
      find.text("This device can't read earlier encrypted messages yet"),
      findsOneWidget,
    );
    await tester.tap(find.text('Restore'));
    await tester.pumpAndSettle();
    expect(find.text('RECOVER_SCREEN'), findsOneWidget);
  });

  testWidgets('the Restore snack bar dismisses itself after its duration',
      (tester) async {
    await _signIn(tester, () async => {'state': 'needs_recovery_key'});
    const hint = "This device can't read earlier encrypted messages yet";
    expect(find.text(hint), findsOneWidget);
    await tester.pump(const Duration(seconds: 11));
    await tester.pump(const Duration(seconds: 1));
    expect(find.text(hint), findsNothing);
    expect(find.text('ROOMS_SCREEN'), findsOneWidget);
  });
}
