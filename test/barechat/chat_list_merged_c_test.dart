// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// Chat-list and chat-title layout, focus and localization.
// Each group is one former test file; the group name is the old file name.
import 'package:barechat/barechat/app/account_manager.dart';
import 'package:barechat/barechat/app/app_state.dart';
import 'package:barechat/barechat/barechat_backend.dart';
import 'package:barechat/barechat/domain/matrix_backend.dart';
import 'package:barechat/barechat/domain/models.dart';
import 'package:barechat/barechat/ui/chat_list.dart';
import 'package:barechat/barechat/ui/chat_view.dart';
import 'package:barechat/barechat/ui/generated/keys.g.dart' show ChatlistKeys;
import 'package:barechat/config/setting_keys.dart';
import 'package:barechat/l10n/l10n.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:shared_preferences/shared_preferences.dart';

// --- chat_list_chips_narrow_ru_test.dart ---
class _ThinBackendA implements MatrixBackend {
  @override
  String? get userId => '@me:example.org';
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

// --- chat_list_focus_traversal_test.dart ---
class _Backend implements MatrixBackend {
  @override
  String? get userId => '@me:localhost';
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

// --- chat_title_width_test.dart ---
class _ThinBackendE implements MatrixBackend {
  @override
  String? get userId => '@me:localhost';
  @override
  Future<void> syncStart({String? since}) async {}
  @override
  Future<void> markRead(String roomId, String eventId) async {}
  @override
  Future<BCSyncResult?> syncPoll() async => null;
  @override
  Future<BCMessagesResult> getMessages(
    String roomId, {
    String? from,
    int limit = 30,
  }) async => BCMessagesResult(const [], end: '');
  @override
  Future<BCRoom?> getRoom(String roomId) async =>
      BCRoom(roomId, name: 'Room', memberCount: 2, isEncrypted: false);
  @override
  Future<List<BCRoom>> getRooms() async => [
    BCRoom('!r:localhost', name: 'Room', memberCount: 2, isEncrypted: false),
  ];
  @override
  Future<String?> getStateEvent(String roomId, String eventType) async => null;
  @override
  Future<List<String>> getIgnoredUsers() async => const [];
  @override
  Future<String?> getRoomImagePack(String roomId) async => null;
  @override
  Future<String?> getUserImagePack() async => null;
  @override
  Future<List<BCUser>> getMembers(String roomId) async => const [];
  @override
  String? getAccessTokenSync() => null;
  @override
  Future<String?> decryptMedia(String jobId, String fileJson) async => null;
  @override
  Future<void> setTyping(String roomId, bool typing) async {}
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  // Deferred locale libraries: load them once on real time so a group that
  // runs after another locale's group does not race the first frame.
  setUpAll(() async {
    await L10n.delegate.load(const Locale('ru'));
    await L10n.delegate.load(const Locale('en'));
  });

  group('chat_list_chips_narrow_ru_test.dart', () {
    TestWidgetsFlutterBinding.ensureInitialized();
    setUpAll(
      () => SharedPreferences.setMockInitialValues({
        'whats_new_seen_version': 'test-version',
      }),
    );
    setUp(() => BareChatBackend.injectTestBackend(_ThinBackendA()));
    tearDown(BareChatBackend.resetBackend);

    testWidgets('400px ru: All and Unread chips sit on one row', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(400, 860);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final rooms = [
        BCRoom('!a:s.org', name: 'Работа', unreadCount: 5),
        BCRoom('!b:s.org', name: 'Книги', unreadCount: 2),
      ];
      final router = GoRouter(
        routes: [
          GoRoute(
            path: '/',
            builder: (c, s) => BCChatList(rooms: rooms, isLoggedIn: true),
          ),
        ],
      );
      await tester.pumpWidget(
        MaterialApp.router(
          locale: const Locale('ru'),
          localizationsDelegates: L10n.localizationsDelegates,
          supportedLocales: L10n.supportedLocales,
          routerConfig: router,
        ),
      );
      await tester.pumpAndSettle();
      final chips = find.byType(FilterChip);
      expect(chips, findsNWidgets(2));
      final a = tester.getRect(chips.at(0));
      final b = tester.getRect(chips.at(1));
      expect(b.top, a.top, reason: 'chips wrapped onto two rows');
      expect(find.text('Все'), findsOneWidget);
      expect(find.textContaining('Непрочитанные'), findsOneWidget);
      // Labels are shown at natural size, not scaled down to fit.
      for (final t in tester.widgetList<FittedBox>(
        find.descendant(of: chips, matching: find.byType(FittedBox)),
      )) {
        expect(t.fit, BoxFit.scaleDown);
      }
      final more = tester.getRect(find.byKey(ChatlistKeys.moreFilters));
      expect(more.top, lessThan(a.bottom), reason: 'More button wrapped');
    });
  });

  group('chat_list_filter_title_test.dart', () {
    TestWidgetsFlutterBinding.ensureInitialized();

    setUpAll(() async {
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
      await BareChatBackend().init();
    });

    setUp(() async {
      SharedPreferences.setMockInitialValues({
        'whats_new_seen_version': 'test-version',
      });
      await AppState().setRoomListFilter(BCChatFilter.all.name);
      await AppState().setManualOrder(false);
    });

    BCRoom room(String id) => BCRoom(id, name: id);

    Future<void> pump(
      WidgetTester tester, {
      required BCChatFilter filter,
    }) async {
      await AppState().setRoomListFilter(filter.name);
      tester.view.physicalSize = const Size(1280, 800);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final router = GoRouter(
        initialLocation: '/',
        routes: [
          GoRoute(
            path: '/',
            builder: (context, state) =>
                BCChatList(rooms: [room('r1')], isLoggedIn: true),
          ),
          GoRoute(
            path: '/bc/login',
            builder: (context, state) => const Scaffold(body: Text('login')),
          ),
          GoRoute(
            path: '/bc/rooms/:roomid',
            builder: (context, state) => const Scaffold(body: Text('room')),
          ),
          GoRoute(
            path: '/bc/settings',
            builder: (context, state) => const Scaffold(body: Text('settings')),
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
    }

    testWidgets('active filter name appears in the title', (tester) async {
      await pump(tester, filter: BCChatFilter.groups);
      final l10n = L10n.of(tester.element(find.byType(BCChatList)));
      expect(find.textContaining('· ${l10n.groups}'), findsWidgets);
    });
  });

  group('chat_list_focus_traversal_test.dart', () {
    TestWidgetsFlutterBinding.ensureInitialized();
    setUpAll(() async {
      SharedPreferences.setMockInitialValues(<String, Object>{});
      await AppSettings.init(loadWebConfigFile: false);
    });
    setUp(() {
      BareChatBackend.injectTestBackend(_Backend());
      AccountManager().load();
    });
    tearDown(BareChatBackend.resetBackend);

    testWidgets('Tab reaches the chat-list room-options button', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(1280, 800);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      await tester.pumpWidget(
        MaterialApp(
          localizationsDelegates: L10n.localizationsDelegates,
          supportedLocales: L10n.supportedLocales,
          home: BCChatList(
            rooms: [BCRoom('!r:localhost', name: 'Room')],
            isLoggedIn: true,
          ),
        ),
      );
      for (var i = 0; i < 10; i++)
        await tester.pump(const Duration(milliseconds: 120));

      final btnFinder = find.byKey(ChatlistKeys.popupRoomOptions);
      expect(btnFinder, findsOneWidget);

      final firstField = tester.widget<TextField>(find.byType(TextField).first);
      firstField.focusNode?.requestFocus();
      await tester.pump();
      var reached = false;
      for (var i = 0; i < 40; i++) {
        await tester.sendKeyEvent(LogicalKeyboardKey.tab);
        await tester.pump();
        final focused = tester.binding.focusManager.primaryFocus;
        var onButton = false;
        if (focused?.context != null) {
          final ctx = focused!.context!;
          if (btnFinder.evaluate().contains(ctx)) {
            onButton = true;
          } else {
            ctx.visitAncestorElements((ancestor) {
              if (btnFinder.evaluate().contains(ancestor)) {
                onButton = true;
                return false;
              }
              return true;
            });
          }
        }
        if (onButton) {
          reached = true;
          break;
        }
      }
      expect(
        reached,
        isTrue,
        reason: 'Tab must reach the chat-list room-options button',
      );
    });
  });

  group('chat_list_ux242_ru_test.dart', () {
    TestWidgetsFlutterBinding.ensureInitialized();

    setUpAll(() async {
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
      await BareChatBackend().init();
      await AppState().setRoomListFilter(BCChatFilter.all.name);
      await AppState().setManualOrder(false);
    });

    testWidgets('5: chip tooltips are localized (ru has no English literal)', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(1280, 900);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final rooms = [BCRoom('!a:s.org', name: 'Alpha Room')];
      final router = GoRouter(
        initialLocation: '/',
        routes: [
          GoRoute(
            path: '/',
            builder: (context, state) =>
                BCChatList(rooms: rooms, isLoggedIn: true),
          ),
          GoRoute(
            path: '/bc/login',
            builder: (c, s) => const Scaffold(body: Text('login')),
          ),
          GoRoute(
            path: '/bc/whatsnew',
            builder: (c, s) => const Scaffold(body: Text('whatsnew')),
          ),
        ],
      );
      await tester.pumpWidget(
        MaterialApp.router(
          locale: const Locale('ru'),
          localizationsDelegates: L10n.localizationsDelegates,
          supportedLocales: L10n.supportedLocales,
          routerConfig: router,
        ),
      );
      await tester.pumpAndSettle();
      final tips = find
          .byType(Tooltip)
          .evaluate()
          .map((e) => (e.widget as Tooltip).message ?? '')
          .toList();
      // Visible chips: Unread keeps its Russian tooltip.
      expect(
        tips,
        contains(
          L10n.of(
            tester.element(find.byType(Scaffold).first),
          ).chatListChipTipUnread,
        ),
      );
      expect(tips, isNot(contains('Show unread chats')));
      // The More-filters button itself is Russian.
      expect(tips, contains('Другие фильтры'));
      expect(tips, isNot(contains('More filters')));
      // Filters moved into the menu: open it; each item's text and tooltip
      // must be Russian (no Latin-only English literal).
      await tester.tap(find.byKey(ChatlistKeys.moreFilters));
      await tester.pumpAndSettle();
      final items = find.byType(CheckedPopupMenuItem<Object>);
      expect(items.evaluate().length, 8);
      final menuTips = find
          .descendant(of: items, matching: find.byType(Tooltip))
          .evaluate()
          .map((e) => (e.widget as Tooltip).message ?? '')
          .toList();
      expect(menuTips.length, 8);
      expect(menuTips, contains('Показать только групповые комнаты'));
      expect(menuTips, isNot(contains('Show only group rooms')));
      final english = RegExp(r'^[A-Za-z0-9 ()]+$');
      for (final t in menuTips) {
        expect(english.hasMatch(t), isFalse, reason: 'English tooltip: $t');
      }
      for (final e
          in find
              .descendant(of: items, matching: find.byType(Text))
              .evaluate()) {
        final txt = (e.widget as Text).data ?? '';
        expect(english.hasMatch(txt), isFalse, reason: 'English item: $txt');
      }
    });
  });

  group('chat_title_width_test.dart', () {
    TestWidgetsFlutterBinding.ensureInitialized();
    setUpAll(() async {
      SharedPreferences.setMockInitialValues(<String, Object>{});
      await initializeDateFormatting();
      await BareChatBackend().init();
    });
    setUp(() => BareChatBackend.injectTestBackend(_ThinBackendE()));
    tearDown(BareChatBackend.resetBackend);

    testWidgets('title gets at least 48 logical px width on device viewport', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(360, 640);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      await tester.pumpWidget(
        MaterialApp(
          localizationsDelegates: L10n.localizationsDelegates,
          supportedLocales: L10n.supportedLocales,
          home: const BCChatView(roomId: '!r:localhost'),
        ),
      );
      for (var i = 0; i < 10; i++) {
        await tester.pump(const Duration(milliseconds: 120));
      }

      final titleFinder = find.text('Room');
      expect(titleFinder, findsOneWidget);
      final titleSize = tester.getSize(titleFinder);
      expect(
        titleSize.width,
        greaterThanOrEqualTo(48.0),
        reason: 'title width ${titleSize.width} < 48',
      );
    });
  });
}
