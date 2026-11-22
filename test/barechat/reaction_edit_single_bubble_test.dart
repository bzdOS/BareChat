// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// START_REACTION_EDIT_BUBBLE_TEST
// purpose: Repro of the "own reaction shows as an empty outgoing bubble"
//   defect: a plain `m.reaction` from the local user plus an edit of its
//   target message leave exactly one message bubble, the reaction rendered
//   as the chip row under it, and the header counting a single message.
// intent: The timeline is built through [mergeIncomingEvents] — the same
//   path a sync tick takes (applyEdits + applyRedactions) — so the
//   replacement folds into the original instead of standing next to it as
//   a second bubble, and the reaction never becomes a bubble of its own.
// END_REACTION_EDIT_BUBBLE_TEST
import 'package:barechat/barechat/barechat_backend.dart';
import 'package:barechat/barechat/domain/matrix_backend.dart';
import 'package:barechat/barechat/domain/models.dart';
import 'package:barechat/barechat/ui/chat_controller.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _MeBackend implements MatrixBackend {
  @override
  String? get userId => '@me:localhost';

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() => SharedPreferences.setMockInitialValues({}));

  const peer = '@peer:localhost';

  BCEvent msg() => BCEvent(
    r'$m',
    senderId: peer,
    body: 'hello',
    messageType: 'm.text',
    eventType: 'm.room.message',
    originServerTs: 1000,
  );
  BCEvent ownReaction() => BCEvent(
    r'$r',
    senderId: '@me:localhost',
    eventType: 'm.reaction',
    originServerTs: 1500,
    content: {
      'm.relates_to': {
        'rel_type': 'm.annotation',
        'event_id': r'$m',
        'key': '👍',
      },
    },
  );
  BCEvent edit() => BCEvent(
    r'$e',
    senderId: peer,
    body: 'hello EDITED',
    messageType: 'm.text',
    eventType: 'm.room.message',
    originServerTs: 2000,
    content: {
      'body': '* hello EDITED',
      'msgtype': 'm.text',
      'm.new_content': {'body': 'hello EDITED', 'msgtype': 'm.text'},
      'm.relates_to': {'rel_type': 'm.replace', 'event_id': r'$m'},
    },
  );

  test('own reaction + edit: one bubble, chip on target, count is 1', () async {
    BareChatBackend.injectTestBackend(_MeBackend());
    final c = ChatController('!r:x', BareChatBackend());
    addTearDown(() {
      c.dispose();
      BareChatBackend.resetBackend();
    });

    // incoming is oldest-first, exactly as a sync poll delivers it.
    c.events = mergeIncomingEvents([], [msg(), ownReaction(), edit()]);

    // Exactly one message bubble: the reaction is not a bubble and the
    // replacement is folded into its target instead of a second one.
    expect(c.filteredEvents.map((e) => e.id).toList(), [r'$m']);
    expect(c.filteredEvents.single.body, 'hello EDITED');
    expect(c.filteredEvents.single.isEdited, isTrue);

    // The own reaction renders as the chip row under its target, not as an
    // empty outgoing "You" bubble, and the header counts the message once.
    expect(c.groupedReactions()[r'$m']?.map((e) => e.id), [r'$r']);
    expect(c.messageCount, 1);
    expect(c.myMessages.map((e) => e.id).contains(r'$r'), isFalse);
  });
}
