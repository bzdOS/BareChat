// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// Chat-list row preview text.
// Each group is one former test file; the group name is the old file name.
import 'package:barechat/barechat/barechat_backend.dart';
import 'package:barechat/barechat/domain/hidden_messages.dart';
import 'package:barechat/barechat/domain/matrix_backend.dart';
import 'package:barechat/barechat/domain/models.dart';
import 'package:barechat/barechat/domain/room_store.dart';
import 'package:barechat/barechat/ui/widgets/chat_list_item.dart';
import 'package:barechat/l10n/l10n.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

// --- chat_list_item_hidden_preview_test.dart ---
class _Thin implements MatrixBackend {
  @override
  String? get userId => '@me:s.org';
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

// --- chat_list_preview_reaction_redaction_test.dart ---
BCEvent _msgC(String id, {String? name}) => BCEvent(
  id,
  senderId: '@ilya:example.org',
  senderName: name,
  messageType: 'm.text',
  eventType: 'm.room.message',
  body: 'Проверю',
  originServerTs: 1000,
);

BCEvent _reactionC() => BCEvent(
  'r1',
  senderId: '@ilya:example.org',
  eventType: 'm.reaction',
  originServerTs: 2000,
);

BCEvent _redactionC() => BCEvent(
  'r2',
  senderId: '@ilya:example.org',
  eventType: 'm.room.redaction',
  originServerTs: 3000,
  content: {'redacts': 'r1'},
);

// --- chat_list_preview_sender_displayname_test.dart ---
BCEvent _msgD(String id, {String? name}) => BCEvent(
  id,
  senderId: '@ilya:example.org',
  senderName: name,
  messageType: 'm.text',
  eventType: 'm.room.message',
  body: 'Проверю',
  originServerTs: 1000,
);

void main() {
  // The Russian locale library is deferred: load it once on real time so a
  // group that runs after the English ones does not race the first frame.
  setUpAll(() async {
    await L10n.delegate.load(const Locale('ru'));
    await L10n.delegate.load(const Locale('en'));
  });

  // covers: REQ-CHAT-071
  group('chat_list_item_hidden_preview_test.dart', () {
    TestWidgetsFlutterBinding.ensureInitialized();

    Future<void> show(WidgetTester tester, BCRoom room) async {
      await tester.pumpWidget(
        MaterialApp(
          locale: const Locale('en'),
          localizationsDelegates: L10n.localizationsDelegates,
          supportedLocales: L10n.supportedLocales,
          home: Scaffold(
            body: BCChatListItem(room: room, onTap: () {}),
          ),
        ),
      );
      await tester.pumpAndSettle();
    }

    testWidgets(
      'preview of a hidden latest message stays hidden after restart',
      (tester) async {
        SharedPreferences.setMockInitialValues({
          'hidden_events:!z:s.org': <String>['\$m'],
        });
        BareChatBackend.injectTestBackend(_Thin());
        addTearDown(BareChatBackend.resetBackend);
        // The mirror is process-wide: clear it before and after so the
        // hidden id does not leak into the other groups of this file.
        addTearDown(HiddenMessages.resetMemory);
        HiddenMessages.resetMemory(); // a fresh process: only storage remains
        final room = BCRoom(
          '!z:s.org',
          name: 'Chat',
          isDirectChat: true,
          latestEventTime: 1700000000000,
          latestEvent: BCEvent('\$m', senderId: '@a:s', body: 'secret words'),
        );
        await show(tester, room);
        // before the list loads storage, the mirror is empty: preview visible
        expect(find.textContaining('secret words'), findsOneWidget);

        await HiddenMessages.loadAll(SharedPreferences.getInstance);
        await show(tester, room);
        expect(find.textContaining('secret words'), findsNothing);
      },
    );
  });

  group('chat_list_item_preview_test.dart', () {
    setUpAll(() async {
      SharedPreferences.setMockInitialValues({});
      await BareChatBackend().init();
    });

    Future<void> show(WidgetTester tester, BCRoom room, String locale) async {
      await tester.pumpWidget(
        MaterialApp(
          locale: Locale(locale),
          localizationsDelegates: L10n.localizationsDelegates,
          supportedLocales: L10n.supportedLocales,
          home: Scaffold(
            body: BCChatListItem(room: room, onTap: () {}),
          ),
        ),
      );
      await tester.pumpAndSettle();
    }

    testWidgets('empty room preview is localized, not the hardcoded English', (
      tester,
    ) async {
      final room = BCRoom('!e:s.org', name: 'Empty', isDirectChat: true);
      await show(tester, room, 'ru');
      expect(find.text('Пока нет сообщений'), findsOneWidget);
      expect(find.textContaining('Say hi'), findsNothing);
      await show(tester, room, 'en');
      expect(find.text('No messages yet'), findsOneWidget);
      expect(find.textContaining('Say hi'), findsNothing);
    });

    testWidgets('encrypted room with unreadable traffic is not "no messages"', (
      tester,
    ) async {
      final room = BCRoom(
        '!x:s.org',
        name: 'Enc',
        isDirectChat: true,
        isEncrypted: true,
        latestEventTime: 1700000000000,
      );
      await show(tester, room, 'ru');
      expect(find.text('Зашифрованное сообщение'), findsOneWidget);
      expect(find.text('Пока нет сообщений'), findsNothing);
    });

    testWidgets(
      'proven UTD (event present, not decrypted) shows unavailable-on-this-device',
      (tester) async {
        final room = BCRoom(
          '!y:s.org',
          name: 'Enc2',
          isDirectChat: true,
          isEncrypted: true,
          latestEvent: BCEvent('\$e', eventType: 'm.room.encrypted'),
        );
        await show(tester, room, 'en');
        expect(find.text('Message unavailable on this device'), findsOneWidget);
      },
    );

    testWidgets('a real message still wins over the placeholders', (
      tester,
    ) async {
      final room = BCRoom(
        '!z:s.org',
        name: 'Chat',
        isDirectChat: true,
        isEncrypted: true,
        latestEventTime: 1700000000000,
        latestEvent: BCEvent('\$m', senderId: '@a:s', body: 'hello there'),
      );
      await show(tester, room, 'en');
      expect(find.textContaining('hello there'), findsOneWidget);
    });
  });

  group('chat_list_preview_reaction_redaction_test.dart', () {
    setUpAll(() async {
      SharedPreferences.setMockInitialValues({});
      await BareChatBackend().init();
    });

    Future<void> show(WidgetTester tester, BCRoom room) async {
      await tester.pumpWidget(
        MaterialApp(
          localizationsDelegates: L10n.localizationsDelegates,
          supportedLocales: L10n.supportedLocales,
          home: Scaffold(
            body: BCChatListItem(room: room, onTap: () {}),
          ),
        ),
      );
      await tester.pumpAndSettle();
    }

    testWidgets('a reaction as latest event never renders a bare "name:"', (
      tester,
    ) async {
      final room = BCRoom('!g:s.org', name: 'G', latestEvent: _redactionC());
      await show(tester, room);
      expect(find.textContaining('ilya:'), findsNothing);
      expect(find.textContaining(RegExp(r':\s*$')), findsNothing);
    });

    test(
      'store keeps the last visible message over a reaction and its redaction',
      () {
        final store = RoomStore();
        store.merge([
          BCRoom('!g:s.org', latestEvent: _msgC('m'), latestEventTime: 1000),
        ]);
        store.merge([
          BCRoom('!g:s.org', latestEvent: _reactionC(), latestEventTime: 2000),
        ]);
        expect(store.byId('!g:s.org')!.latestEvent!.id, 'm');
        store.merge([
          BCRoom('!g:s.org', latestEvent: _redactionC(), latestEventTime: 3000),
        ]);
        expect(store.byId('!g:s.org')!.latestEvent!.id, 'm');
        expect(store.byId('!g:s.org')!.latestEvent!.body, 'Проверю');
      },
    );
  });

  group('chat_list_preview_sender_displayname_test.dart', () {
    setUpAll(() async {
      SharedPreferences.setMockInitialValues({});
      await BareChatBackend().init();
    });

    Future<void> show(WidgetTester tester, BCRoom room) async {
      await tester.pumpWidget(
        MaterialApp(
          localizationsDelegates: L10n.localizationsDelegates,
          supportedLocales: L10n.supportedLocales,
          home: Scaffold(
            body: BCChatListItem(room: room, onTap: () {}),
          ),
        ),
      );
      await tester.pumpAndSettle();
    }

    testWidgets('prefix is the member display name', (tester) async {
      final room = BCRoom(
        '!g:s.org',
        name: 'G',
        latestEvent: _msgD('m', name: 'Илья Воронов'),
      );
      await show(tester, room);
      expect(find.text('Илья Воронов: Проверю'), findsOneWidget);
    });

    testWidgets('prefix falls back to the localpart', (tester) async {
      final room = BCRoom('!g:s.org', name: 'G', latestEvent: _msgD('m'));
      await show(tester, room);
      expect(find.text('ilya: Проверю'), findsOneWidget);
    });
  });
}
