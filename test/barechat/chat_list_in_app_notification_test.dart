// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// REQ-PUSH-002: while the app is foregrounded, SyncUseCase deliberately
// suppresses the OS notification for every room (see its own
// `_isAppActive` gate) — chat_list.dart's SnackBar is the ONLY in-app
// substitute for "receives a notification with the app open" in that case.
// A prior audit pass found two real defects in it: (1) it showed the
// room's name where the requirement explicitly asks for the sender's name,
// and (2) a `previousCount > 0` guard meant a room's very first new
// message during a session (starting from zero unread) never triggered it
// at all.
//
// `inAppNotificationTextFor` (chat_list.dart) is the pure decision function
// extracted from `BCChatListController._onData` so this can be tested
// without mounting the full `BCChatList` widget, which needs a live
// logged-in Matrix session with no fake seam (see
// chat_list_layout_lifecycle_test.dart's own doc comment on the exact same
// constraint).
import 'package:barechat/barechat/domain/models.dart';
import 'package:barechat/barechat/ui/chat_list.dart';
import 'package:flutter_test/flutter_test.dart';

// covers: REQ-PUSH-002
void main() {
  BCEvent event({String? senderId, String? senderName, String? body}) =>
      BCEvent(
        'e1',
        senderId: senderId,
        senderName: senderName,
        body: body,
        eventType: 'm.room.message',
      );

  test(
    'a room never checked before (previousCount null) never notifies, even with unread messages',
    () {
      final room = BCRoom(
        '!r:localhost',
        notificationCount: 3,
        latestEvent: event(senderId: '@a:localhost', body: 'hi'),
      );
      expect(
        inAppNotificationTextFor(room, null, newMessageLabel: 'New message'),
        isNull,
      );
    },
  );

  // The actual regression: a room seeded at 0 unread (not "never seen")
  // getting its very first message this session must still notify.
  test(
    'a room seeded at 0 unread that gets its first message this session DOES notify',
    () {
      final room = BCRoom(
        '!r:localhost',
        notificationCount: 1,
        latestEvent: event(senderId: '@alice:localhost', body: 'hello'),
      );
      expect(
        inAppNotificationTextFor(room, 0, newMessageLabel: 'New message'),
        isNotNull,
      );
    },
  );

  test('an existing room whose count increases again notifies', () {
    final room = BCRoom(
      '!r:localhost',
      notificationCount: 3,
      latestEvent: event(senderId: '@alice:localhost', body: 'again'),
    );
    expect(
      inAppNotificationTextFor(room, 2, newMessageLabel: 'New message'),
      isNotNull,
    );
  });

  test('a count that did not increase does not notify', () {
    final room = BCRoom(
      '!r:localhost',
      notificationCount: 2,
      latestEvent: event(senderId: '@alice:localhost', body: 'hi'),
    );
    expect(
      inAppNotificationTextFor(room, 2, newMessageLabel: 'New message'),
      isNull,
    );
  });

  test(
    'a room with zero unread does not notify even if "previously" tracked at a negative-shaped edge',
    () {
      final room = BCRoom('!r:localhost', notificationCount: 0);
      expect(
        inAppNotificationTextFor(room, 0, newMessageLabel: 'New message'),
        isNull,
      );
    },
  );

  test(
    'shows the sender\'s display name (not the room name) for a group room',
    () {
      final room = BCRoom(
        '!group:localhost',
        name: 'Project X',
        notificationCount: 1,
        latestEvent: event(
          senderId: '@alice:localhost',
          senderName: 'Alice',
          body: 'standup at 10',
        ),
      );
      final text = inAppNotificationTextFor(
        room,
        0,
        newMessageLabel: 'New message',
      )!;
      expect(text, contains('Alice'));
      expect(text, contains('standup at 10'));
      expect(
        text,
        contains('Project X'),
        reason: 'group rooms still need the room name for context',
      );
    },
  );

  test('falls back to a shortened sender id when no display name is known', () {
    final room = BCRoom(
      '!group:localhost',
      name: 'Project X',
      notificationCount: 1,
      latestEvent: event(senderId: '@bob:example.org', body: 'shipped it'),
    );
    final text = inAppNotificationTextFor(
      room,
      0,
      newMessageLabel: 'New message',
    )!;
    expect(text, contains('bob'));
    expect(
      text,
      isNot(contains('@bob:example.org')),
      reason: 'the raw Matrix id should be shortened',
    );
  });

  test('a direct chat shows just the sender, not a redundant room name', () {
    final room = BCRoom(
      '!dm:localhost',
      name: 'Alice',
      isDirectChat: true,
      notificationCount: 1,
      latestEvent: event(
        senderId: '@alice:localhost',
        senderName: 'Alice',
        body: 'hey',
      ),
    );
    final text = inAppNotificationTextFor(
      room,
      0,
      newMessageLabel: 'New message',
    )!;
    expect(text, 'Alice: hey');
  });

  test('a group room includes both the room name and the sender', () {
    final room = BCRoom(
      '!group:localhost',
      name: 'Project X',
      notificationCount: 1,
      latestEvent: event(
        senderId: '@alice:localhost',
        senderName: 'Alice',
        body: 'standup at 10',
      ),
    );
    final text = inAppNotificationTextFor(
      room,
      0,
      newMessageLabel: 'New message',
    )!;
    expect(text, 'Project X · Alice: standup at 10');
  });

  test('no sender info at all falls back to the room name (never blank)', () {
    final room = BCRoom(
      '!r:localhost',
      name: 'Mystery Room',
      notificationCount: 1,
    );
    final text = inAppNotificationTextFor(
      room,
      0,
      newMessageLabel: 'New message',
    )!;
    expect(text, 'Mystery Room: New message');
  });

  test(
    'a blank message body falls back to the "New message" placeholder, never blank text',
    () {
      final room = BCRoom(
        '!r:localhost',
        notificationCount: 1,
        latestEvent: event(
          senderId: '@alice:localhost',
          senderName: 'Alice',
          body: '',
        ),
      );
      final text = inAppNotificationTextFor(
        room,
        0,
        newMessageLabel: 'New message',
      )!;
      expect(text, contains('New message'));
    },
  );
}
