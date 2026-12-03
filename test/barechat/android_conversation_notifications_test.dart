// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

import 'package:barechat/barechat/app/app_state.dart';
import 'package:barechat/barechat/domain/matrix_backend.dart';
import 'package:barechat/barechat/domain/models.dart';
import 'package:barechat/barechat/domain/sync_usecase.dart';
import 'package:barechat/barechat/generated/settings.g.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'notification_l10n_en.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _FakeBackend implements MatrixBackend {
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  setUpAll(loadEnL10n);
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    // AppState() is a process-wide singleton whose in-memory bool cache
    // isn't reset by SharedPreferences.setMockInitialValues alone — pin
    // showContent back to its default explicitly so tests aren't sensitive
    // to run order relative to the "Show message content off" test below.
    await AppState().setBool(SettingKeys.showContent, true);
  });

  // covers: REQ-PLAT-031
  group('REQ-PLAT-031: SyncUseCase.messagingStyleFor', () {
    test('is null when nothing is pending for the room', () {
      final useCase = SyncUseCase(_FakeBackend());
      expect(
        useCase.messagingStyleFor(
          '!nothing:server.org',
          conversationTitle: 'X',
          isGroup: false,
          l10n: enL10n,
        ),
        isNull,
      );
    });

    test('a DM\'s latest message becomes an accurate MessagingStyle preview '
        '(sender name + text) — the actual content Android renders inside a '
        'bubble/Priority Conversation', () async {
      final useCase = SyncUseCase(_FakeBackend());
      final room = BCRoom('!dm:server.org', name: 'Alice', isDirectChat: true);
      final ev = BCEvent(
        'e1',
        senderId: '@alice:server.org',
        senderName: 'Alice',
        body: 'hey, are you free tonight?',
        eventType: 'm.room.message',
      );

      await useCase.debugShowRoomNotification(room, ev);

      final style = useCase.messagingStyleFor(
        room.id,
        conversationTitle: 'Alice',
        isGroup: false,
        l10n: enL10n,
      );
      expect(style, isNotNull);
      expect(style!.messages, hasLength(1));
      expect(style.messages!.single.text, 'hey, are you free tonight?');
      expect(style.messages!.single.person!.name, 'Alice');
      expect(style.messages!.single.person!.key, '@alice:server.org');
      // A 1:1 DM should not show a group conversation title bar.
      expect(style.groupConversation, isFalse);
      expect(style.conversationTitle, isNull);
    });

    test('a group room sets groupConversation + conversationTitle so '
        'multiple senders are distinguishable in the bubble', () async {
      final useCase = SyncUseCase(_FakeBackend());
      final room = BCRoom(
        '!group:server.org',
        name: 'Team Chat',
        isDirectChat: false,
      );
      final ev1 = BCEvent(
        'e1',
        senderId: '@alice:server.org',
        senderName: 'Alice',
        body: 'hi',
      );
      final ev2 = BCEvent(
        'e2',
        senderId: '@bob:server.org',
        senderName: 'Bob',
        body: 'hello',
      );

      await useCase.debugShowRoomNotification(room, ev1);
      await useCase.debugShowRoomNotification(room, ev2);

      final style = useCase.messagingStyleFor(
        room.id,
        conversationTitle: 'Team Chat',
        isGroup: true,
        l10n: enL10n,
      );
      expect(style, isNotNull);
      expect(style!.groupConversation, isTrue);
      expect(style.conversationTitle, 'Team Chat');
      expect(style.messages, hasLength(2));
      expect(style.messages!.map((m) => m.person!.name), ['Alice', 'Bob']);
      expect(style.messages!.map((m) => m.text), ['hi', 'hello']);
    });

    test(
      'falls back to a shortened Matrix ID when senderName is unset',
      () async {
        final useCase = SyncUseCase(_FakeBackend());
        final room = BCRoom('!dm:server.org', isDirectChat: true);
        final ev = BCEvent(
          'e1',
          senderId: '@carol:server.org',
          body: 'no display name set',
        );

        await useCase.debugShowRoomNotification(room, ev);

        final style = useCase.messagingStyleFor(
          room.id,
          conversationTitle: room.id,
          isGroup: false,
          l10n: enL10n,
        );
        expect(style!.messages!.single.person!.name, 'carol');
      },
    );

    test(
      'respects "Show message content" off — the bubble preview must not '
      'leak message text when that setting is disabled (#49/#1588)',
      () async {
        final state = AppState();
        await state.setBool(SettingKeys.showContent, false);
        final useCase = SyncUseCase(_FakeBackend());
        final room = BCRoom('!dm:server.org', isDirectChat: true);
        final ev = BCEvent(
          'e1',
          senderId: '@alice:server.org',
          senderName: 'Alice',
          body: 'secret plans',
        );

        await useCase.debugShowRoomNotification(room, ev);

        final style = useCase.messagingStyleFor(
          room.id,
          conversationTitle: room.id,
          isGroup: false,
          l10n: enL10n,
        );
        expect(style!.messages!.single.text, 'New message');
      },
    );

    test('caps at the same inbox-line limit as before, keeping only the '
        'most recent messages', () async {
      final useCase = SyncUseCase(_FakeBackend());
      final room = BCRoom('!dm:server.org', isDirectChat: true);
      for (var i = 0; i < 12; i++) {
        await useCase.debugShowRoomNotification(
          room,
          BCEvent(
            'e$i',
            senderId: '@alice:server.org',
            senderName: 'Alice',
            body: 'msg $i',
          ),
        );
      }

      final style = useCase.messagingStyleFor(
        room.id,
        conversationTitle: room.id,
        isGroup: false,
        l10n: enL10n,
      );
      expect(style!.messages, hasLength(8)); // _kMaxInboxLines
      expect(style.messages!.first.text, 'msg 4');
      expect(style.messages!.last.text, 'msg 11');
    });

    test(
      'cancelRoomNotification clears pending messages for that room',
      () async {
        final useCase = SyncUseCase(_FakeBackend());
        final room = BCRoom('!dm:server.org', isDirectChat: true);
        await useCase.debugShowRoomNotification(
          room,
          BCEvent(
            'e1',
            senderId: '@alice:server.org',
            senderName: 'Alice',
            body: 'hi',
          ),
        );
        expect(
          useCase.messagingStyleFor(
            room.id,
            conversationTitle: room.id,
            isGroup: false,
            l10n: enL10n,
          ),
          isNotNull,
        );

        useCase.cancelRoomNotification(room.id);

        expect(
          useCase.messagingStyleFor(
            room.id,
            conversationTitle: room.id,
            isGroup: false,
            l10n: enL10n,
          ),
          isNull,
        );
      },
    );
  });

  // covers: REQ-PUSH-010
  group('REQ-PUSH-010: cross-room group-summary notification', () {
    test('does not show for zero or one room with pending messages', () async {
      final useCase = SyncUseCase(_FakeBackend());
      expect(useCase.shouldShowGroupSummary, isFalse);
      expect(useCase.groupSummaryLines, isEmpty);

      final room = BCRoom('!dm:server.org', name: 'Alice', isDirectChat: true);
      await useCase.debugShowRoomNotification(
        room,
        BCEvent(
          'e1',
          senderId: '@alice:server.org',
          senderName: 'Alice',
          body: 'hi',
        ),
      );

      // A single room's own notification is already expandable — no
      // cross-room summary is needed until a second room has news too.
      expect(useCase.shouldShowGroupSummary, isFalse);
    });

    test('shows once 2+ rooms have pending messages, one line per room '
        'formatted as "<room name>: <latest message>"', () async {
      final useCase = SyncUseCase(_FakeBackend());
      final dm = BCRoom('!dm:server.org', name: 'Alice', isDirectChat: true);
      final group = BCRoom(
        '!group:server.org',
        name: 'Team Chat',
        isDirectChat: false,
      );
      // Merge into the store so groupSummaryLines can resolve display names,
      // exactly as the real sync-poll path does before showing notifications.
      useCase.store.merge([dm, group]);

      await useCase.debugShowRoomNotification(
        dm,
        BCEvent(
          'e1',
          senderId: '@alice:server.org',
          senderName: 'Alice',
          body: 'hey there',
        ),
      );
      await useCase.debugShowRoomNotification(
        group,
        BCEvent(
          'e2',
          senderId: '@bob:server.org',
          senderName: 'Bob',
          body: 'lunch?',
        ),
      );

      expect(useCase.shouldShowGroupSummary, isTrue);
      expect(
        useCase.groupSummaryLines,
        unorderedEquals(<String>['Alice: hey there', 'Team Chat: lunch?']),
      );
    });

    test('a room with no store entry falls back to its room id in the '
        'summary line rather than throwing', () async {
      final useCase = SyncUseCase(_FakeBackend());
      final r1 = BCRoom('!a:server.org', isDirectChat: true);
      final r2 = BCRoom('!b:server.org', isDirectChat: true);
      // Deliberately not merged into `store` — mirrors a room whose name
      // hasn't been resolved yet.
      await useCase.debugShowRoomNotification(
        r1,
        BCEvent('e1', senderId: '@a:server.org', senderName: 'A', body: 'one'),
      );
      await useCase.debugShowRoomNotification(
        r2,
        BCEvent('e2', senderId: '@b:server.org', senderName: 'B', body: 'two'),
      );

      expect(
        useCase.groupSummaryLines,
        unorderedEquals(<String>['!a:server.org: one', '!b:server.org: two']),
      );
    });

    test(
      'drops back below the summary threshold once a room is read/cancelled',
      () async {
        final useCase = SyncUseCase(_FakeBackend());
        final dm = BCRoom('!dm:server.org', name: 'Alice', isDirectChat: true);
        final group = BCRoom(
          '!group:server.org',
          name: 'Team',
          isDirectChat: false,
        );
        useCase.store.merge([dm, group]);
        await useCase.debugShowRoomNotification(
          dm,
          BCEvent(
            'e1',
            senderId: '@alice:server.org',
            senderName: 'Alice',
            body: 'hi',
          ),
        );
        await useCase.debugShowRoomNotification(
          group,
          BCEvent(
            'e2',
            senderId: '@bob:server.org',
            senderName: 'Bob',
            body: 'hey',
          ),
        );
        expect(useCase.shouldShowGroupSummary, isTrue);

        useCase.cancelRoomNotification(group.id);

        expect(useCase.shouldShowGroupSummary, isFalse);
      },
    );
  });

  // covers: REQ-PLAT-034
  group('REQ-PLAT-034: Android Auto reply/mark-as-read semantic actions', () {
    // Android Auto's car notification UI (and Wear OS) specifically look
    // for an action tagged SEMANTIC_ACTION_REPLY/SEMANTIC_ACTION_MARK_AS_READ
    // to recognize which action is the hands-free reply/mark-read
    // affordance — previously these actions existed (with a RemoteInput
    // attached to 'reply') but carried no semantic tag at all (the
    // AndroidNotificationAction default, SemanticAction.none), so a phone
    // notification looked fine while Android Auto had no documented way to
    // recognize either action as its hands-free interface.
    test('the reply action carries a RemoteInput and SemanticAction.reply', () {
      final reply = SyncUseCase.messageNotificationActions(
        enL10n,
      ).firstWhere((a) => a.id == 'reply');
      expect(reply.semanticAction, SemanticAction.reply);
      expect(reply.inputs, isNotEmpty);
    });

    test('the mark-as-read action carries SemanticAction.markAsRead', () {
      final markRead = SyncUseCase.messageNotificationActions(
        enL10n,
      ).firstWhere((a) => a.id == 'mark_read');
      expect(markRead.semanticAction, SemanticAction.markAsRead);
    });

    test('exactly these two actions are offered — no unexpected extra/'
        'missing action that would confuse Auto\'s fixed reply/mark-read '
        'slots', () {
      expect(SyncUseCase.messageNotificationActions(enL10n).map((a) => a.id), [
        'reply',
        'mark_read',
      ]);
    });
  });

  // covers: REQ-PLAT-031
  group(
    'REQ-PLAT-031: dynamic conversation shortcut published for bubbling',
    () {
      // Android additionally requires a matching dynamic shortcut — published
      // natively via ShortcutManagerCompat.pushDynamicShortcut, see
      // MainActivity.kt's `im.barechat/shortcuts` channel — before it will
      // *offer* bubbling for a notification's `shortcutId`. This exercises
      // the Dart half of that: that `_showRoomNotification` actually calls
      // the publish channel, with the right roomId/label/person, every time
      // it builds a room notification. The native Kotlin half isn't
      // reachable from `flutter test` (same limitation ScreenSecurity's own
      // test documents for MainActivity.kt's other channel).
      const channel = MethodChannel('im.barechat/shortcuts');
      final calls = <MethodCall>[];

      setUp(() {
        calls.clear();
        debugDefaultTargetPlatformOverride = TargetPlatform.android;
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(channel, (call) async {
              calls.add(call);
              return null;
            });
      });

      tearDown(() {
        debugDefaultTargetPlatformOverride = null;
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(channel, null);
      });

      test(
        'showing a DM notification publishes that room\'s shortcut with '
        'the room title as label and the sender as the shortcut\'s Person',
        () async {
          final useCase = SyncUseCase(_FakeBackend());
          final room = BCRoom(
            '!dm:server.org',
            name: 'Alice',
            isDirectChat: true,
          );
          final ev = BCEvent(
            'e1',
            senderId: '@alice:server.org',
            senderName: 'Alice',
            body: 'hey, are you free tonight?',
          );

          await useCase.debugShowRoomNotification(room, ev);

          expect(calls, hasLength(1));
          expect(calls.single.method, 'publishConversationShortcut');
          final args = calls.single.arguments as Map;
          expect(args['roomId'], '!dm:server.org');
          expect(args['shortLabel'], 'Alice');
          expect(args['longLabel'], 'Alice');
          expect(args['personName'], 'Alice');
        },
      );

      test('falls back to the room id as the label/shortcut id when the room '
          'has no name, and to the shortened Matrix ID as the Person name '
          'when the sender has no display name — same fallbacks '
          'messagingStyleFor already uses', () async {
        final useCase = SyncUseCase(_FakeBackend());
        final room = BCRoom('!noname:server.org', isDirectChat: true);
        final ev = BCEvent(
          'e1',
          senderId: '@carol:server.org',
          body: 'no display name set',
        );

        await useCase.debugShowRoomNotification(room, ev);

        final args = calls.single.arguments as Map;
        expect(args['roomId'], '!noname:server.org');
        expect(args['shortLabel'], '!noname:server.org');
        expect(args['personName'], 'carol');
      });

      test('publishes again (refreshing the shortcut) on every subsequent '
          'notification for the same room, not just the first', () async {
        final useCase = SyncUseCase(_FakeBackend());
        final room = BCRoom(
          '!dm:server.org',
          name: 'Alice',
          isDirectChat: true,
        );

        await useCase.debugShowRoomNotification(
          room,
          BCEvent(
            'e1',
            senderId: '@alice:server.org',
            senderName: 'Alice',
            body: 'hi',
          ),
        );
        await useCase.debugShowRoomNotification(
          room,
          BCEvent(
            'e2',
            senderId: '@alice:server.org',
            senderName: 'Alice',
            body: 'you there?',
          ),
        );

        expect(calls, hasLength(2));
        expect(
          calls.every((c) => c.method == 'publishConversationShortcut'),
          isTrue,
        );
      });

      test('does not publish a shortcut on non-Android platforms', () async {
        debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
        final useCase = SyncUseCase(_FakeBackend());
        final room = BCRoom(
          '!dm:server.org',
          name: 'Alice',
          isDirectChat: true,
        );

        await useCase.debugShowRoomNotification(
          room,
          BCEvent(
            'e1',
            senderId: '@alice:server.org',
            senderName: 'Alice',
            body: 'hi',
          ),
        );

        expect(calls, isEmpty);
      });
    },
  );
}
