// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

// START_AI_HEADER
// module: test/barechat/hub_key_test
// purpose: The key the app gives the core for the hub's device key: passed on
//   open, kept per hub directory, never replaced while a sealed key exists,
//   and removed only by the full reset of local data.
// END_AI_HEADER
import 'dart:io';

import 'package:barechat/barechat/agent/hub/hub_core.dart';
import 'package:barechat/barechat/agent/hub/hub_overview_page.dart';
import 'package:barechat/barechat/app/local_data_reset.dart';
import 'package:barechat/barechat/app/store_key_service.dart';
import 'package:barechat/barechat/barechat_backend.dart';
import 'package:barechat/barechat/startup.dart';
import 'package:barechat/barechat/ui/generated/keys.g.dart';
import 'package:barechat/l10n/l10n.dart';
import 'package:flutter/material.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../mocks/fake_hub_core.dart';
import '../mocks/mock_matrix_backend.dart';
import 'support/finders.g.dart';

const _dir = '/app-data/hub';
const _sealed = {'state': 'offline', 'joined': true, 'key_storage': 'sealed'};

List<List<String>> _opens(FakeHub hub) => [
  for (final call in hub.calls)
    if (call.$1 == 'barechat_hub_open') call.$2,
];

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('opening', () {
    test(
      'the key goes to the core as the second argument, and stays',
      () async {
        final hub = FakeHub();
        await hub.core().rooms();
        await hub.core().rooms();
        expect(_opens(hub), [
          [_dir, kFakeHubKey],
          [_dir, kFakeHubKey],
        ]);
        expect(hub.keys.made, 0);
      },
    );

    test('a new hub gets one key; a second start takes the same', () async {
      final hub = FakeHub()..keys.stored.clear();
      await hub.core().rooms();
      await hub.core().rooms();
      expect(hub.keys.made, 1);
      expect(_opens(hub), [
        [_dir, ''],
        [_dir, kFakeHubKey],
        [_dir, kFakeHubKey],
      ]);
    });

    test('a sealed hub whose key is gone gets no new one', () async {
      final hub = FakeHub()
        ..keys.stored.clear()
        ..state = _sealed;
      await expectLater(hub.core().rooms(), throwsA(isA<HubKeyUnavailable>()));
      expect(hub.keys.made, 0);
      expect(hub.keys.stored, isEmpty);
      expect(_opens(hub), [
        [_dir, ''],
      ]);
    });

    test(
      'a failing secure storage opens nothing, and is asked again',
      () async {
        final hub = FakeHub()..keys.error = StateError('locked');
        final core = hub.core();
        await expectLater(core.rooms(), throwsA(isA<HubKeyUnavailable>()));
        expect(_opens(hub), isEmpty);
        hub.keys.error = null;
        await core.rooms();
        expect(_opens(hub), [
          [_dir, kFakeHubKey],
        ]);
      },
    );

    test('a secure storage that never answers opens nothing', () async {
      final hub = FakeHub()..keys.hang = true;
      await expectLater(
        hub.core(noKeyring: true).rooms(),
        throwsA(isA<HubKeyUnavailable>()),
      );
      expect(_opens(hub), isEmpty);
    });

    test('a session with no keyring keeps an unsealed hub usable', () async {
      final hub = FakeHub()..keys.error = StateError('no service');
      await hub.core(noKeyring: true).rooms();
      expect(_opens(hub).last, [_dir, '']);
      expect(hub.count('barechat_hub_rooms'), 1);
    });

    test('a session with no keyring does not take over a sealed hub', () async {
      final hub = FakeHub()
        ..keys.error = StateError('no service')
        ..state = _sealed;
      await expectLater(
        hub.core(noKeyring: true).rooms(),
        throwsA(isA<HubKeyUnavailable>()),
      );
      expect(hub.count('barechat_hub_rooms'), 0);
    });

    test('a joined hub whose key the core left in the open is refused', () async {
      final hub = FakeHub()
        ..ignoresKey = true
        ..state = {'state': 'synced', 'joined': true};
      await expectLater(hub.core().rooms(), throwsA(isA<HubKeyNotSealed>()));
      expect(hub.count('barechat_hub_rooms'), 0);
    });

    test('a core that says nothing about the key of a joined hub is refused', () async {
      final hub = FakeHub()..state = {'joined': true, 'key_storage': null};
      await expectLater(hub.core().rooms(), throwsA(isA<HubKeyNotSealed>()));
    });

    for (final (what, storage, transport, passes) in const [
      ('a sealed key', 'sealed', 'ssh', true),
      ('a key in the open', 'plain', 'ssh', false),
      ('a word it does not know', 'vault', 'disk', false),
      ('no word on the key over ssh', null, 'ssh', false),
      ('no word on the key of a repository on this disk', null, 'disk', true),
    ]) {
      test('a joined hub with $what ${passes ? 'opens' : 'is refused'}', () async {
        final hub = FakeHub()
          ..state = {
            'joined': true,
            'key_storage': storage,
            'transport': transport,
          };
        await expectLater(
          hub.core().rooms(),
          passes ? completes : throwsA(isA<HubKeyNotSealed>()),
        );
      });
    }

    test('a join that leaves the key in the open is not a success', () async {
      final hub = FakeHub()
        ..ignoresKey = true
        ..stateAfterJoin = {'state': 'synced', 'joined': true};
      final core = hub.core();
      await core.rooms();
      await expectLater(core.join('code'), throwsA(isA<HubKeyNotSealed>()));
    });

    test(
      'a key the core refuses is not in the error and not replaced',
      () async {
        final hub = FakeHub()
          ..errors['barechat_hub_open'] = 'bad storage key $kFakeHubKey';
        final core = hub.core();
        await expectLater(
          core.rooms(),
          throwsA(
            isA<HubError>().having(
              (e) => e.message,
              'message',
              allOf(contains('bad storage key'), isNot(contains(kFakeHubKey))),
            ),
          ),
        );
        expect(hub.keys.made, 0);
        expect(hub.keys.stored, {_dir: kFakeHubKey});
        hub.errors.clear();
        await core.rooms();
      },
    );
  });

  test('signing out of an account keeps the hub key', () async {
    FlutterSecureStorage.setMockInitialValues({});
    final keys = StoreKeyService(
      storage: const FlutterSecureStorage(),
      randomB64: (_) => kFakeHubKey,
    );
    final hub = FakeHub();
    HubCore core() =>
        HubCore(invoke: hub.invoke, directory: () async => _dir, keys: keys);
    await core().rooms();

    final backend = MockMatrixBackend();
    when(() => backend.wipeStore(any())).thenAnswer((_) async {});
    BareChatBackend.enableTestMode();
    BareChatBackend.injectTestBackend(backend);
    addTearDown(BareChatBackend.resetBackend);
    addTearDown(BareChatBackend.disableTestMode);
    BareChatBackend().storeKeys = keys;
    await keys.keyFor('/docs/barechat.db');
    await BareChatBackend().init(dbPath: '/docs/barechat.db');
    await BareChatBackend().wipeStore();

    verify(() => backend.wipeStore('/docs/barechat.db')).called(1);
    expect(await keys.existingKeyFor(_dir), kFakeHubKey);
    await core().rooms();
    expect(_opens(hub).last, [_dir, kFakeHubKey]);
  });

  group('full reset', () {
    late Directory tmp;
    late String dir;
    late FakeHub hub;

    setUp(() {
      tmp = Directory.systemTemp.createTempSync('hub_reset_');
      dir = '${tmp.path}/hub';
      Directory('$dir/.git').createSync(recursive: true);
      File('$dir.node').writeAsStringSync('bc-1');
      File('${tmp.path}/other').writeAsStringSync('keep');
      hub = FakeHub()..keys.stored[dir] = kFakeHubKey;
      SharedPreferences.setMockInitialValues({});
    });
    tearDown(() => tmp.deleteSync(recursive: true));

    Future<void> reset() async => resetLocalData(
      docsDir: '${tmp.path}/docs',
      prefs: await SharedPreferences.getInstance(),
      hub: hub.core(directory: dir),
    );

    void expectGone() {
      expect(Directory(dir).existsSync(), isFalse);
      expect(File('$dir.node').existsSync(), isFalse);
      expect(File('${tmp.path}/other').existsSync(), isTrue);
    }

    test('closes the hub, then removes its files and key', () async {
      await reset();
      expect(hub.calls.map((c) => c.$1), ['barechat_hub_close']);
      expectGone();
      expect(hub.keys.stored.containsKey(dir), isFalse);
    });

    test('goes through when neither the core nor the storage helps', () async {
      hub.errors['barechat_hub_close'] = 'no core';
      hub.keys.error = StateError('locked');
      await reset();
      expectGone();
    });
  });

  test('unsent changes are asked of an open hub only', () async {
    final hub = FakeHub()..state = {'state': 'offline', 'unsent': true};
    expect(await hub.core().unsentIfOpen(), isTrue);
    hub.errors['barechat_hub_status'] = 'hub is not open';
    expect(await hub.core().unsentIfOpen(), isFalse);
    expect(_opens(hub), isEmpty);
  });

  for (final unsent in [true, false]) {
    testWidgets('the reset question names unsent changes: $unsent', (t) async {
      final screen = await runStartupSteps(
        [() async => throw StateError('boom')],
        () {},
        onReset: () async {},
        hubUnsent: () async => unsent,
      );
      await t.pumpWidget(screen!);
      await t.pumpAndSettle();
      await t.tap(StartupErrorFinders.reset);
      await t.pumpAndSettle();
      expect(
        StartupErrorFinders.resetUnsent,
        unsent ? findsOneWidget : findsNothing,
      );
    });
  }

  testWidgets('the hub page says the key is unavailable', (t) async {
    final hub = FakeHub()
      ..keys.stored.clear()
      ..state = _sealed;
    await t.pumpWidget(
      MaterialApp(
        localizationsDelegates: L10n.localizationsDelegates,
        supportedLocales: L10n.supportedLocales,
        home: HubOverviewPage(core: hub.core()),
      ),
    );
    await t.pumpAndSettle();
    expect(
      HubOverviewFinders.keyUnavailable,
      findsOneWidget,
    );
    expect(hub.keys.made, 0);
  });
}
