// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// START_DELETE_OWN_MESSAGE_STUB_TEST
// purpose: Deleting a message leaves its redacted stub in the timeline.
// intent: The controller used to drop the event, so the deleted-message
//   bubble only appeared after a reload; the stub has to be there at once,
//   at the same index, in the shape history gives a redacted event.
// END_DELETE_OWN_MESSAGE_STUB_TEST
import 'dart:async';

import 'package:barechat/barechat/barechat_backend.dart';
import 'package:barechat/barechat/domain/matrix_backend.dart';
import 'package:barechat/barechat/domain/models.dart';
import 'package:barechat/barechat/ui/chat_controller.dart';
import 'package:barechat/barechat/ui/widgets/message_bubble.dart';
import 'package:barechat/l10n/l10n.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

const _roomId = '!r:localhost';
const _me = '@me:localhost';

class _RedactBackend implements MatrixBackend {
  bool fail = false;

  /// When set, redact() parks until the completer fires: lets a test hold
  /// the redact round-trip open while asserting what is already on screen.
  Completer<void>? hang;
  final redacted = <String>[];

  @override
  String? get userId => _me;

  @override
  Future<void> redact(String roomId, String eventId, {String? reason}) async {
    if (fail) throw Exception('rejected');
    if (hang != null) await hang!.future;
    redacted.add(eventId);
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

BCEvent _msg(String id, String body) => BCEvent(
  id,
  senderId: _me,
  body: body,
  messageType: 'm.text',
  eventType: 'm.room.message',
  originServerTs: 1700000000000,
  content: <String, dynamic>{'body': body, 'msgtype': 'm.text'},
);

ChatController _controller(_RedactBackend b, {bool autoDispose = true}) {
  BareChatBackend.injectTestBackend(b);
  final c = ChatController(_roomId, BareChatBackend());
  if (autoDispose) addTearDown(c.dispose);
  c.events = [
    _msg(r'$c', 'third'),
    _msg(r'$b', 'second'),
    _msg(r'$a', 'first'),
  ];
  return c;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() => SharedPreferences.setMockInitialValues({}));
  tearDown(BareChatBackend.resetBackend);

  test(
    'successful delete keeps the event, redacted, at the same index',
    () async {
      final b = _RedactBackend();
      final c = _controller(b);
      final target = c.events[1];
      expect(await c.deleteMessage(target), isTrue);
      expect(b.redacted, [r'$b']);
      expect(c.events.map((e) => e.id), [r'$c', r'$b', r'$a']);
      final stub = c.events[1];
      expect(stub.redacted, isTrue);
      expect(stub.body, '');
      expect(stub.content, isEmpty);
      expect(stub.senderId, _me);
      expect(c.events[0].redacted, isFalse);
      expect(c.events[2].body, 'first');
    },
  );

  test(
    'a later sync copy of the same id does not duplicate the stub',
    () async {
      final c = _controller(_RedactBackend());
      await c.deleteMessage(c.events[1]);
      c.events = mergeIncomingEvents(c.events, [_msg(r'$b', 'second')]);
      expect(c.events.where((e) => e.id == r'$b').length, 1);
      expect(c.events[1].redacted, isTrue);
    },
  );

  test('failed redact leaves the event untouched', () async {
    final b = _RedactBackend()..fail = true;
    final c = _controller(b);
    final target = c.events[1];
    expect(await c.deleteMessage(target), isFalse);
    expect(c.events[1], same(target));
    expect(c.events[1].redacted, isFalse);
    expect(c.events.length, 3);
  });

  test('stub is on screen before the redact round-trip settles', () async {
    final b = _RedactBackend()..hang = Completer<void>();
    final c = _controller(b);
    final target = c.events[1];
    final deleting = c.deleteMessage(target);
    await Future<void>.delayed(Duration.zero);
    expect(c.events[1].redacted, isTrue);
    expect(c.events[1], isNot(same(target)));
    expect(b.redacted, isEmpty);
    b.hang!.complete();
    expect(await deleting, isTrue);
    expect(c.events[1].redacted, isTrue);
    expect(c.events.map((e) => e.id), [r'$c', r'$b', r'$a']);
  });

  testWidgets('bubble shows the removed label right after delete', (
    tester,
  ) async {
    final c = _controller(_RedactBackend(), autoDispose: false);
    await tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: L10n.localizationsDelegates,
        supportedLocales: L10n.supportedLocales,
        home: Scaffold(
          body: ListenableBuilder(
            listenable: c,
            builder: (context, _) => ListView(
              children: [
                BCMessageBubble(
                  event: c.events[1],
                  roomId: _roomId,
                  outgoing: true,
                  canRedactOthers: false,
                  reactions: const [],
                  resolveMxc: (s) => s,
                  onReact: (_) {},
                  onDelete: () {},
                ),
              ],
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('second'), findsOneWidget);
    expect(find.text('Message removed'), findsNothing);
    await tester.runAsync(() => c.deleteMessage(c.events[1]));
    await tester.pumpAndSettle();
    expect(find.text('Message removed'), findsOneWidget);
    expect(find.text('second'), findsNothing);
    await tester.pumpWidget(const SizedBox());
    c.dispose();
  });
}
