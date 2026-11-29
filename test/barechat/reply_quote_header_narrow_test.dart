// The reply quote's header row (author name + date) must not overflow at
// narrow widths: the name shrinks with an ellipsis, the date stays whole.
import 'package:barechat/barechat/barechat_backend.dart';
import 'package:barechat/barechat/domain/models.dart';
import 'package:barechat/barechat/ui/widgets/message_bubble.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

const _longName = 'Анна Соколова-Никольская-Ростовцева Младшая Третья';

Widget _bubble() {
  final original = BCEvent(
    'orig',
    senderId: '@anna:example.org',
    messageType: 'm.text',
    eventType: 'm.room.message',
    body: 'quoted text',
    originServerTs: 1700000000000,
  );
  final reply = BCEvent(
    'rep',
    senderId: '@ilya:example.org',
    messageType: 'm.text',
    eventType: 'm.room.message',
    body: 'my reply',
    originServerTs: 1700000100000,
    content: {
      'body': 'my reply',
      'm.relates_to': {
        'm.in_reply_to': {'event_id': 'orig'},
      },
    },
  );
  return MaterialApp(
    home: Scaffold(
      body: BCMessageBubble(
        event: reply,
        roomId: '!r:example.org',
        outgoing: false,
        reactions: const [],
        resolveMxc: (s) => s,
        onReact: (_) {},
        onDelete: () {},
        lookupEvent: (id) => id == 'orig' ? original : null,
        memberNames: const {'@anna:example.org': _longName},
      ),
    ),
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() async {
    SharedPreferences.setMockInitialValues({});
    await BareChatBackend().init();
  });

  testWidgets('quote header does not overflow at a narrow width', (t) async {
    t.view.physicalSize = const Size(360, 800);
    t.view.devicePixelRatio = 1.0;
    addTearDown(t.view.reset);
    await t.pumpWidget(_bubble());
    await t.pump();
    expect(t.takeException(), isNull);
  });
}
