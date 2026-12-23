// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:barechat/barechat/agent/hub/hub_core.dart';
import 'package:barechat/barechat/app/local_data_reset.dart';
import 'package:barechat/barechat/app/settings_keys.dart';
import 'package:barechat/barechat/app/store_key_service.dart';
import 'package:barechat/barechat/startup.dart';
import 'package:barechat/barechat/ui/generated/keys.g.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../mocks/fake_hub_core.dart';

Future<void> _settle(WidgetTester tester) async {
  for (var i = 0; i < 10; i++) {
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 50)));
    await tester.pump(const Duration(milliseconds: 120));
  }
}

HubCore _hub(Directory dir) =>
    FakeHub().core(directory: '${dir.path}/support/hub');

void main() {
  testWidgets('a failed step offers Retry and a reset; reset asks first', (tester) async {
    var retried = 0;
    var resets = 0;
    final w = await runStartupSteps(
      [() async => throw const FileSystemException('cannot open store', '/old/home/barechat.db')],
      () => retried++,
      onReset: () async => resets++,
    );
    await tester.pumpWidget(w!);
    await _settle(tester);
    expect(find.byKey(StartupErrorKeys.title), findsOneWidget);
    expect(find.textContaining('cannot open store'), findsOneWidget);
    expect(find.byKey(StartupErrorKeys.retry), findsOneWidget);
    expect(find.byKey(StartupErrorKeys.reset), findsOneWidget);
    expect(find.text('Sign out and reset local data'), findsOneWidget);

    // Cancel: nothing is reset.
    await tester.tap(find.byKey(StartupErrorKeys.reset));
    await _settle(tester);
    expect(find.text('Reset local data?'), findsOneWidget);
    expect(resets, 0);
    await tester.tap(find.text('Cancel'));
    await _settle(tester);
    expect(resets, 0);

    // Confirm: reset runs exactly once.
    await tester.tap(find.byKey(StartupErrorKeys.reset));
    await _settle(tester);
    await tester.tap(find.text('Reset'));
    await _settle(tester);
    expect(resets, 1);
    expect(retried, 0);
  });

  testWidgets('without a reset callback only Retry is shown', (tester) async {
    final w = await runStartupSteps([() async => throw StateError('boom')], () {});
    await tester.pumpWidget(w!);
    await _settle(tester);
    expect(find.byKey(StartupErrorKeys.retry), findsOneWidget);
    expect(find.byKey(StartupErrorKeys.reset), findsNothing);
  });

  testWidgets('a reset that throws shows its error, not a silent screen', (tester) async {
    final w = await runStartupSteps(
      [() async => throw StateError('boom')],
      () {},
      onReset: () async => throw const FileSystemException('read-only'),
    );
    await tester.pumpWidget(w!);
    await _settle(tester);
    await tester.tap(find.byKey(StartupErrorKeys.reset));
    await _settle(tester);
    await tester.tap(find.text('Reset'));
    await _settle(tester);
    expect(find.textContaining('Could not reset local data'), findsOneWidget);
  });

  testWidgets('a never-completing step ends in the screen with a readable reason', (tester) async {
    final never = Completer<void>();
    final w = await tester.runAsync(
      () => runStartupSteps(
        [() => startupStep(() => never.future, timeout: const Duration(milliseconds: 50))],
        () {},
        onReset: () async {},
      ),
    );
    await tester.pumpWidget(w!);
    await _settle(tester);
    expect(find.byKey(StartupErrorKeys.title), findsOneWidget);
    expect(find.textContaining('did not finish within'), findsOneWidget);
    expect(find.byKey(StartupErrorKeys.reset), findsOneWidget);
    never.complete();
  });

  test('default start-up deadline is bounded and below the init ceiling', () {
    expect(startupTimeout, const Duration(seconds: 30));
    expect(appInitStepTimeout, greaterThan(startupTimeout));
  });

  group('resetLocalData', () {
    late Directory dir;
    setUp(() => dir = Directory.systemTemp.createTempSync('reset_'));
    tearDown(() => dir.deleteSync(recursive: true));

    test('deletes every account store and the account list, keeps other files', () async {
      Directory('${dir.path}/barechat.db').createSync();
      File('${dir.path}/barechat.db/session.json').writeAsStringSync('{}');
      Directory('${dir.path}/barechat_new_1.db').createSync();
      File('${dir.path}/barechat_77.db').writeAsStringSync('x');
      File('${dir.path}/unrelated.txt').writeAsStringSync('keep');
      SharedPreferences.setMockInitialValues({
        'accounts': ['@a:x.org\u0001http://x.org\u0001/old/home/barechat.db'],
        'active_account': 0,
        PrefKeys.themeMode: 'dark',
      });
      final prefs = await SharedPreferences.getInstance();
      await resetLocalData(docsDir: dir.path, prefs: prefs, hub: _hub(dir));
      expect(Directory('${dir.path}/barechat.db').existsSync(), isFalse);
      expect(Directory('${dir.path}/barechat_new_1.db').existsSync(), isFalse);
      expect(File('${dir.path}/barechat_77.db').existsSync(), isFalse);
      expect(File('${dir.path}/unrelated.txt').existsSync(), isTrue);
      expect(prefs.getStringList('accounts'), isNull);
      expect(prefs.getInt('active_account'), isNull);
      expect(prefs.getString(PrefKeys.themeMode), 'dark');
    });

    test('the keys of the deleted stores are forgotten, and no others', () async {
      FlutterSecureStorage.setMockInitialValues({});
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      final keys = StoreKeyService();
      final stores = ['${dir.path}/barechat.db', '${dir.path}/barechat_77.db'];
      final other = '${dir.path}/elsewhere/barechat.db';
      Directory(stores[0]).createSync();
      File(stores[1]).createSync();
      for (final path in [...stores, other]) {
        await keys.keyFor(path, randomB64: (n) => base64Encode(List.filled(n, 7)));
      }

      await resetLocalData(
        docsDir: dir.path,
        prefs: prefs,
        hub: _hub(dir),
        keys: keys,
      );

      for (final path in stores) {
        expect(await keys.existingKeyFor(path), isNull);
      }
      expect(await keys.existingKeyFor(other), isNotNull);
    });

    test('a secure storage that fails or hangs does not stop a reset', () async {
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      for (final keys in [
        FakeStoreKeys()..error = StateError('locked'),
        FakeStoreKeys()..hang = true,
      ]) {
        Directory('${dir.path}/barechat.db').createSync();
        await resetLocalData(
          docsDir: dir.path,
          prefs: prefs,
          hub: _hub(dir),
          keys: keys,
          budget: const Duration(milliseconds: 100),
        );
        expect(Directory('${dir.path}/barechat.db').existsSync(), isFalse);
      }
    });

    test('a missing data directory is not an error', () async {
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      await resetLocalData(
        docsDir: '${dir.path}/nope',
        prefs: prefs,
        hub: _hub(dir),
      );
    });
  });
}
