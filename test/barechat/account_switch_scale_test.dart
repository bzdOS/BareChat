// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// Switching to a large account (300 rooms, 30 spaces, no previews yet) reads
// and parses the room list once, tells the screens about the new data in a
// bounded number of events, and leaves the chat list listening to the new
// account's sync.
import 'dart:convert';

import 'package:barechat/barechat/app/account_manager.dart';
import 'package:barechat/barechat/backend/rust_sdk_backend.dart';
import 'package:barechat/barechat/barechat_backend.dart';
import 'package:barechat/barechat/domain/matrix_backend.dart';
import 'package:barechat/barechat/domain/models.dart';
import 'package:barechat/barechat/domain/startup_progress.dart';
import 'package:barechat/barechat/domain/sync_core_state.dart';
import 'package:barechat/barechat/perf_trace.dart';
import 'package:barechat/barechat/ui/chat_list.dart';
import 'package:barechat/barechat/ui/generated/keys.g.dart'
    show AccountSwitchKeys;
import 'package:barechat/barechat/ui/widgets/spaces_sidebar.dart';
import 'package:barechat/l10n/l10n.dart';
import 'package:barechat/config/setting_keys.dart' as cfg;
import 'package:flutter/material.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:shared_preferences/shared_preferences.dart';

const _alice = '@alice:example.org';
const _bob = '@bob:example.org';
const _spaces = 30;
const _rooms = 300;

/// Bob's account: [_spaces] spaces of 10 children each among [_rooms] rooms,
/// none with a preview, as a store read right after a switch returns them.
List<BCRoom> _bigAccount() => [
  for (var i = 0; i < _spaces; i++)
    BCRoom(
      '!s$i:x',
      name: 'Space $i',
      isSpace: true,
      latestEventTime: 1000 + i,
      spaceChildren: [for (var j = 0; j < 10; j++) '!r${i * 9 + j}:x'],
    ),
  for (var i = 0; i < _rooms - _spaces; i++)
    BCRoom('!r$i:x', name: 'Room $i', latestEventTime: 2000 + i),
];

/// A live core that counts what a switch asks of it.
class _Core implements RustSdkBackend {
  String user = _alice;
  String bobDbPath = '';
  int getRoomsCalls = 0;
  int stateCalls = 0;
  Duration previewDelay = Duration.zero;
  BCSyncResult? nextPoll;
  void Function()? wake;

  List<BCRoom> get _account => user == _bob
      ? _bigAccount()
      : [BCRoom('!a:x', name: 'Alice room', latestEventTime: 1)];

  @override
  bool get isAvailable => true;
  @override
  bool get isLoggedIn => true;
  @override
  String? get userId => user;
  @override
  Future<void> init({String? dbPath, String? storeKey}) async {
    user = dbPath == bobDbPath ? _bob : _alice;
  }

  @override
  void dispose() {}
  @override
  bool get sessionEnded => false;
  @override
  Future<BCStoreState> storeState(String dbPath) async => const BCStoreState(
    exists: false,
    encrypted: false,
    needsMigration: false,
  );
  @override
  Future<BCStartupProgress> readStartupProgress() async =>
      BCStartupProgress.none;
  @override
  String randomBytesBase64(int length) => 'a2V5';
  @override
  Future<List<BCRoom>> getRooms() async {
    getRoomsCalls++;
    return _account;
  }

  @override
  Future<void> syncStart({String? since}) async {}
  @override
  Future<BCSyncResult?> syncPoll() async {
    final r = nextPoll;
    nextPoll = null;
    return r;
  }

  @override
  void setSyncWakeListener(void Function()? onWake) => wake = onWake;
  @override
  Future<BCSyncState> readSyncState() async => const BCSyncState();

  @override
  Future<BCMessagesResult?> getCachedMessages(
    String roomId, {
    int limit = 30,
  }) async {
    if (previewDelay > Duration.zero) await Future<void>.delayed(previewDelay);
    return BCMessagesResult(
      [
        BCEvent(
          '\$$roomId',
          senderId: _bob,
          senderName: 'Bob',
          body: 'hello',
          messageType: 'm.text',
          eventType: 'm.room.message',
          originServerTs: 1 << 40,
        ),
      ],
      end: '',
      start: '',
    );
  }

  @override
  Future<void> chatListLatestEvent(String roomId, String eventJson) async {}

  @override
  Map<String, dynamic> chatListStateNow(String configJson) {
    stateCalls++;
    final rooms = _account;
    return {
      'ok': true,
      'rev': stateCalls,
      'state': {
        'sections': {
          'active': [
            for (final r in rooms.where((r) => !r.isSpace).take(5))
              {'id': r.id},
          ],
        },
        'top_level_spaces': [
          for (final r in rooms.where((r) => r.isSpace)) r.id,
        ],
      },
    };
  }

  @override
  Future<Map<String, dynamic>> chatListBanner(String rowsJson) async => {
    'ok': true,
  };

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late _Core core;
  var events = 0;
  void count() => events++;

  setUp(() async {
    PackageInfo.setMockInitialValues(
      appName: 'BareChat',
      packageName: 'chat.barechat.barechat',
      version: 'test-version',
      buildNumber: '1',
      buildSignature: '',
    );
    SharedPreferences.setMockInitialValues({
      'whats_new_seen_version': 'test-version',
    });
    FlutterSecureStorage.setMockInitialValues(<String, String>{});
    await cfg.AppSettings.init(loadWebConfigFile: false);
    AccountManager.resetForTest();
    AccountManager.backgroundSessionStarter = ({
      required String userId,
      required String homeserver,
      required String dbPath,
    }) async => null;
    BareChatBackend.enableTestMode();
    core = _Core();
    BareChatBackend.injectTestBackend(core);
  });

  tearDown(() {
    BareChatBackend().removeListener(count);
    BareChatBackend.resetBackend();
    BareChatBackend.disableTestMode();
    AccountManager().disposeBackgroundSessionsForTest();
    AccountManager.resetForTest();
  });

  /// Alice's chat list beside the spaces panel, then a switch to Bob through
  /// the screen's own account sheet.
  Future<void> switchToBob(WidgetTester tester) async {
    await tester.runAsync(() async {
      final am = AccountManager();
      await am.load();
      await am.addAccount(userId: _bob, homeserver: 'https://example.org');
      await am.addAccount(userId: _alice, homeserver: 'https://example.org');
      core.bobDbPath = am.accounts.first.dbPath;
    });
    tester.view.physicalSize = const Size(1280, 900);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final router = GoRouter(
      initialLocation: '/',
      routes: [
        GoRoute(
          path: '/',
          builder: (_, _) => const Row(
            children: [
              SizedBox(width: 300, child: BCSpacesSidebar()),
              Expanded(child: BCChatList()),
            ],
          ),
        ),
        GoRoute(path: '/bc/rooms/:id', builder: (_, _) => const BCChatList()),
        GoRoute(path: '/bc/login', builder: (_, _) => const SizedBox()),
        GoRoute(path: '/bc/whatsnew', builder: (_, _) => const SizedBox()),
      ],
    );
    await tester.pumpWidget(
      MaterialApp.router(
        localizationsDelegates: L10n.localizationsDelegates,
        supportedLocales: L10n.supportedLocales,
        routerConfig: router,
      ),
    );
    await tester.pump(const Duration(seconds: 2));

    await tester.tap(find.byIcon(Icons.swap_horiz));
    await tester.pump(const Duration(milliseconds: 500));
    await tester.pump(const Duration(milliseconds: 500));
    core.getRoomsCalls = 0;
    core.stateCalls = 0;
    events = 0;
    BareChatBackend().addListener(count);
    await tester.tap(
      find.descendant(
        of: find.byKey(AccountSwitchKeys.accountSwitchRows),
        matching: find.text(_bob),
      ),
    );
    for (var i = 0; i < 60; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    expect(core.user, _bob);
    expect(BareChatBackend().rooms.length, _rooms);
    expect(
      BareChatBackend().rooms.where((r) => r.latestEvent == null),
      isEmpty,
      reason: 'every preview was filled',
    );
    // ignore: avoid_print
    print(
      'COUNT switch to $_rooms rooms (preview read '
      '${core.previewDelay.inMilliseconds} ms): getRooms=${core.getRoomsCalls} '
      'syncEvents=$events chatListStateNow=${core.stateCalls}',
    );
  }

  Future<void> stop(WidgetTester tester) async {
    BareChatBackend().stopSync();
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 10));
  }

  testWidgets('one switch: one room read, bounded events and state reads', (
    tester,
  ) async {
    await switchToBob(tester);
    expect(core.getRoomsCalls, 1, reason: 'rooms read and parsed once');
    expect(events, lessThanOrEqualTo(2), reason: 'sync events per switch');
    expect(core.stateCalls, lessThanOrEqualTo(6));
    await stop(tester);
  });

  testWidgets('the switch and a room open are marked on the trace', (
    tester,
  ) async {
    List<String> marks() => [
      for (final line in PerfTrace.recentLines)
        if (jsonDecode(line) case {'k': 'app', 'call': final String call}
            when call.startsWith('account_switch') || call == 'room_open')
          call,
    ];
    final before = marks().length;
    await switchToBob(tester);
    tester
        .state<BCChatListController>(find.byType(BCChatList))
        .onChatTap(BareChatBackend().rooms.firstWhere((r) => !r.isSpace));
    await tester.pump(const Duration(seconds: 1));
    expect(marks().skip(before), [
      'account_switch_begin',
      'account_switch_end',
      'room_open',
    ]);
    await stop(tester);
  });

  testWidgets('slow preview reads are reported in windows, not per room', (
    tester,
  ) async {
    // 300 reads, 8 at a time, 50 ms each: about 1.9 s of hydration.
    core.previewDelay = const Duration(milliseconds: 50);
    await switchToBob(tester);
    expect(events, lessThanOrEqualTo(12), reason: 'one per 250 ms window');
    expect(core.stateCalls, lessThanOrEqualTo(30));
    await stop(tester);
  });

  testWidgets('after a switch the list follows the new account\'s sync', (
    tester,
  ) async {
    await switchToBob(tester);
    expect(find.textContaining('Synced'), findsNothing);
    core.nextPoll = BCSyncResult('b1', rooms: const []);
    core.wake!();
    await tester.pump(const Duration(milliseconds: 500));
    expect(
      find.textContaining('Synced'),
      findsOneWidget,
      reason: 'the answer of the new account\'s sync reaches the screen',
    );
    await stop(tester);
  });
}
