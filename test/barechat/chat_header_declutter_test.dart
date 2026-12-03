// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// A2: the room header stops being a toolbar. Pumps the real BCChatView (and
// BCChatList) and checks what is on screen: no second "copy my user id" door
// in the header, the overflow menu still has it, selection mode swaps the
// room actions for a toolbar and Escape leaves it, and no refresh control.
import 'package:barechat/barechat/app/account_manager.dart';
import 'package:barechat/barechat/barechat_backend.dart';
import 'package:barechat/barechat/domain/matrix_backend.dart';
import 'package:barechat/barechat/domain/models.dart';
import 'package:barechat/barechat/ui/chat_list.dart';
import 'package:barechat/barechat/ui/chat_view.dart';
import 'package:barechat/config/setting_keys.dart';
import 'package:barechat/l10n/l10n.dart';
import 'package:barechat/l10n/l10n_en.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _Backend implements MatrixBackend {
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
  }) async => BCMessagesResult([
    BCEvent(
      '\$m0',
      senderId: '@bob:localhost',
      senderName: 'Bob',
      body: 'hello',
      messageType: 'm.text',
      eventType: 'm.room.message',
      originServerTs: DateTime.now().millisecondsSinceEpoch,
    ),
  ], end: '');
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
  TestWidgetsFlutterBinding.ensureInitialized();
  final en = L10nEn();

  setUpAll(() async {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    await initializeDateFormatting();
    await BareChatBackend().init();
    await AppSettings.init(loadWebConfigFile: false);
  });
  setUp(() => BareChatBackend.injectTestBackend(_Backend()));
  tearDown(BareChatBackend.resetBackend);

  Future<void> open(WidgetTester tester) async {
    tester.view.physicalSize = const Size(1280, 800);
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
  }

  Future<void> openOverflowMenu(WidgetTester tester) async {
    await tester.tap(find.byTooltip(en.chatViewRoomOptionsTooltip));
    await tester.pump(const Duration(milliseconds: 400));
  }

  group('the header carries no duplicate of an overflow action', () {
    testWidgets('no "copy my user id" button in the header', (tester) async {
      await open(tester);
      expect(find.byTooltip(en.chatViewRoomOptionsTooltip), findsWidgets);
      expect(find.byTooltip(en.chatViewCopyMyUserIdTooltip), findsNothing);
      expect(find.bySemanticsLabel(en.chatViewCopyMyUserIdTooltip),
          findsNothing);
    });

    testWidgets('the overflow menu still performs that action',
        (tester) async {
      await open(tester);
      await openOverflowMenu(tester);
      expect(find.text(en.chatViewCopyMyUserIdTooltip), findsOneWidget,
          reason: 'removing the header button must not remove the action');
      expect(find.text(en.chatViewSelectMessagesTooltip), findsWidgets,
          reason: 'the way into selection mode lives in the overflow menu');
    });
  });

  group('selection mode is a toolbar, not the header plus more', () {
    testWidgets('room actions step aside while selection is on and Escape '
        'brings them back', (tester) async {
      await open(tester);
      expect(find.byTooltip(en.chatViewSearchCtrlFTooltip), findsOneWidget);
      expect(find.byTooltip(en.chatViewRoomOptionsTooltip), findsWidgets);
      expect(find.byTooltip(en.chatViewShortcutSelectAll), findsNothing);

      await tester.tap(find.byTooltip(en.chatViewSelectMessagesTooltip).first);
      await tester.pump(const Duration(milliseconds: 300));

      expect(find.byTooltip(en.chatViewShortcutSelectAll), findsOneWidget,
          reason: 'selection toolbar shows');
      expect(find.byTooltip(en.chatViewSearchCtrlFTooltip), findsNothing);
      expect(find.byTooltip(en.chatViewRoomOptionsTooltip), findsNothing);
      expect(find.byTooltip(en.chatViewSelectMessagesTooltip), findsNothing);

      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pump(const Duration(milliseconds: 300));

      expect(find.byTooltip(en.chatViewShortcutSelectAll), findsNothing,
          reason: 'a selection mode that cannot be left is a trap');
      expect(find.byTooltip(en.chatViewSearchCtrlFTooltip), findsOneWidget);
      expect(find.byTooltip(en.chatViewRoomOptionsTooltip), findsWidgets);
    });
  });

  group('the refresh action is gone entirely', () {
    testWidgets('the chat header and its menu have no refresh control',
        (tester) async {
      await open(tester);
      expect(find.byTooltip(RegExp('refresh', caseSensitive: false)),
          findsNothing);
      await openOverflowMenu(tester);
      expect(find.textContaining(RegExp('refresh', caseSensitive: false)),
          findsNothing);
    });

    testWidgets('the chat list carries no refresh control (live sync covers '
        'it)', (tester) async {
      AccountManager().load();
      await tester.pumpWidget(MaterialApp(
        localizationsDelegates: L10n.localizationsDelegates,
        supportedLocales: L10n.supportedLocales,
        home: BCChatList(
          rooms: [BCRoom('!r:localhost', name: 'Room')],
          isLoggedIn: true,
        ),
      ));
      for (var i = 0; i < 10; i++) {
        await tester.pump(const Duration(milliseconds: 120));
      }
      expect(find.byType(BCChatList), findsOneWidget);
      expect(find.byTooltip(RegExp('refresh', caseSensitive: false)),
          findsNothing);
      expect(find.byIcon(Icons.refresh), findsNothing);
    });
  });
}
