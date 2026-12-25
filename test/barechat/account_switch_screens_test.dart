// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// Two accounts may be in one room. What was open under the account that is
// leaving must be gone before the other account's core is opened, what was
// typed there stays with its account, and a switch that fails brings the
// previous account back.

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:barechat/barechat/domain/store_key.dart';
import 'package:barechat/barechat/app/account_manager.dart';
import 'package:barechat/barechat/barechat_backend.dart';
import 'package:barechat/barechat/app/account_drafts.dart';
import 'package:barechat/barechat/ui/account_switch.dart';
import 'package:barechat/barechat/ui/widgets/bc_avatar.dart';
import 'package:barechat/barechat/ui/widgets/shell_nav.dart';
import 'package:barechat/barechat/app/account_record.dart';
import 'package:barechat/l10n/l10n.dart';

import '../mocks/mock_matrix_backend.dart';

final _events = <String>[];

class _Accounts extends MockMatrixBackend {
  String? refuse;

  @override
  Future<void> init({String? dbPath, required StoreKey storeKey}) async {
    _events.add('init ${dbPath?.split('/').last}');
    if (refuse != null && dbPath!.endsWith(refuse!)) {
      throw StateError('the store does not open');
    }
  }
}

/// The picture of each account is its own.
class _Pictured extends _Accounts {
  String store = 'a.db';
  final changed = <String, String>{};

  @override
  Future<void> init({String? dbPath, required StoreKey storeKey}) async {
    store = dbPath!.split('/').last;
    await super.init(dbPath: dbPath, storeKey: storeKey);
  }

  @override
  Future<String?> getProfileField(String key) async =>
      changed[store] ?? 'mxc://pic/$store';

  @override
  Future<void> setOwnAvatar(String mxcUrl) async => changed[store] = mxcUrl;
}

Widget _rail() => Scaffold(
  body: Row(
    children: [ShellRail(current: ShellTab.chats, onSelect: (_) {})],
  ),
);

String? _railPicture(WidgetTester tester) => tester
    .widget<BCAvatar>(
      find.descendant(
        of: find.byType(ShellRail),
        matching: find.byType(BCAvatar),
      ),
    )
    .avatarUrl;

class _Chat extends StatefulWidget {
  const _Chat();
  @override
  State<_Chat> createState() => _ChatState();
}

class _ChatState extends State<_Chat> {
  @override
  void dispose() {
    _events.add('chat gone');
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => const Scaffold(body: Text('chat'));
}

GoRouter _router() => GoRouter(
  initialLocation: '/bc/rooms/r',
  routes: [
    GoRoute(path: '/bc/rooms', builder: (_, _) => const Scaffold()),
    GoRoute(path: '/bc/rooms/r', builder: (_, _) => const _Chat()),
    GoRoute(path: '/bc/login', builder: (_, _) => const Scaffold()),
    GoRoute(path: '/rail', builder: (_, _) => _rail()),
    GoRoute(
      path: accountSwitchingRoute,
      pageBuilder: (_, _) =>
          const NoTransitionPage(child: BCAccountSwitching()),
    ),
  ],
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    _events.clear();
    SharedPreferences.setMockInitialValues({});
    AccountManager.resetForTest();
    AccountDrafts.clear();
  });
  tearDown(() {
    BareChatBackend.disableTestMode();
    BareChatBackend.resetBackend();
    AccountManager.resetForTest();
  });

  test('a draft stays with the account it was typed under', () {
    AccountDrafts.put('@a:localhost', '!r', 'half a sentence');
    expect(AccountDrafts.of('@b:localhost', '!r'), '');
    expect(AccountDrafts.of('@a:localhost', '!r'), 'half a sentence');
    AccountDrafts.put('@a:localhost', '!r', '  ');
    expect(AccountDrafts.of('@a:localhost', '!r'), '');
  });

  test('signing out forgets what that account typed, and only that', () async {
    AccountDrafts.put('@a:localhost', '!r', 'mine');
    AccountDrafts.put('@b:localhost', '!r', 'theirs');
    SharedPreferences.setMockInitialValues({
      kAccountRecordsPrefKey: [
        encodeAccountRecord(
          userId: '@a:localhost',
          homeserver: 'https://localhost',
          dbPath: '/nowhere/a.db',
        ),
      ],
    });
    await AccountManager().load();
    await AccountManager()
        .removeAccountByUserId('@a:localhost')
        .then((_) {}, onError: (Object _) {});
    // The chat screen of the signed-out account closes after this.
    AccountDrafts.put('@a:localhost', '!r', 'mine');
    AccountDrafts.put('@b:localhost', '!other', 'still theirs');
    expect(AccountDrafts.of('@b:localhost', '!r'), 'theirs');
    expect(AccountDrafts.of('@b:localhost', '!other'), 'still theirs');
    expect(AccountDrafts.of('@a:localhost', '!r'), '');
  });

  Future<GoRouter> open(WidgetTester tester, _Accounts core) async {
    SharedPreferences.setMockInitialValues({
      kAccountRecordsPrefKey: [
        for (final name in ['a', 'b'])
          encodeAccountRecord(
            userId: '@$name:localhost',
            homeserver: 'https://localhost',
            dbPath: '/nowhere/$name.db',
          ),
      ],
    });
    FlutterSecureStorage.setMockInitialValues({});
    await AccountManager().load();
    BareChatBackend.enableTestMode();
    BareChatBackend.injectTestBackend(core);
    final router = _router();
    await tester.pumpWidget(
      MaterialApp.router(
        localizationsDelegates: L10n.localizationsDelegates,
        supportedLocales: L10n.supportedLocales,
        routerConfig: router,
      ),
    );
    await tester.pumpAndSettle();
    _events.clear();
    return router;
  }

  Future<void> switchToSecond(WidgetTester tester) async {
    var done = false;
    final context = tester.element(find.byType(_Chat));
    unawaited(switchAccountFromUi(context, 1).whenComplete(() => done = true));
    for (var i = 0; i < 100 && !done; i++) {
      await tester.pump(const Duration(milliseconds: 20));
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 5)),
      );
    }
    expect(done, isTrue, reason: _events.join(', '));
    await tester.pumpAndSettle();
  }

  testWidgets('the open chat is gone before the other core opens', (
    tester,
  ) async {
    final router = await open(tester, _Accounts());
    await switchToSecond(tester);
    expect(_events.take(2), ['chat gone', 'init b.db']);
    expect(find.byType(_Chat), findsNothing);
    expect(
      router.routerDelegate.currentConfiguration.uri.path,
      isNot('/bc/rooms/r'),
    );
  });

  testWidgets('a switch that fails reopens the previous account and says so', (
    tester,
  ) async {
    await open(tester, _Accounts()..refuse = 'b.db');
    await switchToSecond(tester);
    expect(_events.where((e) => e.startsWith('init')), [
      'init b.db',
      'init a.db',
    ]);
    expect(AccountManager().activeIndex, 0);
    expect(find.byType(SnackBar), findsOneWidget);
  });

  testWidgets('choosing the account already open changes nothing', (
    tester,
  ) async {
    await open(tester, _Accounts());
    await switchAccountFromUi(tester.element(find.byType(_Chat)), 0);
    await tester.pumpAndSettle();
    expect(_events, isEmpty);
    expect(find.byType(_Chat), findsOneWidget);
  });

  testWidgets('the rail shows the picture of the account switched to', (
    tester,
  ) async {
    final router = await open(tester, _Pictured());
    router.go('/rail');
    await tester.pumpAndSettle();
    expect(_railPicture(tester), 'mxc://pic/a.db');

    var done = false;
    final context = tester.element(find.byType(ShellRail));
    unawaited(switchAccountFromUi(context, 1).whenComplete(() => done = true));
    for (var i = 0; i < 100 && !done; i++) {
      await tester.pump(const Duration(milliseconds: 20));
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 5)),
      );
    }
    expect(done, isTrue, reason: _events.join(', '));
    router.go('/rail');
    await tester.pumpAndSettle();
    expect(_railPicture(tester), 'mxc://pic/b.db');
  });

  testWidgets('the rail follows a picture changed or removed in the app', (
    tester,
  ) async {
    final router = await open(tester, _Pictured());
    router.go('/rail');
    await tester.pumpAndSettle();
    expect(_railPicture(tester), 'mxc://pic/a.db');

    // the settings page writes through a screen's handle, as here
    await BareChatBackend.screen().setOwnAvatar('mxc://pic/new');
    await tester.pumpAndSettle();
    expect(_railPicture(tester), 'mxc://pic/new');

    await BareChatBackend.screen().setOwnAvatar('');
    await tester.pumpAndSettle();
    expect(_railPicture(tester), isNull);
  });
}
