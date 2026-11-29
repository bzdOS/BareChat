// A reply quote names the quoted message's sender by room-member display
// name, like the message header does; localpart only when none is known.
import 'package:barechat/barechat/barechat_backend.dart';
import 'package:barechat/barechat/domain/models.dart';
import 'package:barechat/barechat/ui/widgets/message_bubble.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

Widget _bubble(Map<String, String>? names) {
  final original = BCEvent(
    'orig',
    senderId: '@timur:example.org',
    messageType: 'm.text',
    eventType: 'm.room.message',
    body: 'quoted text',
    originServerTs: 1000,
  );
  final reply = BCEvent(
    'rep',
    senderId: '@ilya:example.org',
    messageType: 'm.text',
    eventType: 'm.room.message',
    body: 'my reply',
    originServerTs: 2000,
    content: {
      'body': 'my reply',
      'm.relates_to': {
        'm.in_reply_to': {'event_id': 'orig'},
      },
    },
  );
  return MaterialApp(
    home: Scaffold(
      body: SizedBox(
        width: 600,
        child: BCMessageBubble(
          event: reply,
          roomId: '!r:example.org',
          outgoing: false,
          reactions: const [],
          resolveMxc: (s) => s,
          onReact: (_) {},
          onDelete: () {},
          lookupEvent: (id) => id == 'orig' ? original : null,
          memberNames: names ?? const {},
        ),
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

  testWidgets('quote shows the member display name', (t) async {
    await t.pumpWidget(_bubble({'@timur:example.org': 'Тимур Н.'}));
    await t.pump();
    expect(find.textContaining('Тимур Н.'), findsOneWidget);
    expect(find.textContaining('timur'), findsNothing);
  });

  testWidgets('quote falls back to the localpart without a display name',
      (t) async {
    await t.pumpWidget(_bubble(null));
    await t.pump();
    expect(find.textContaining('timur'), findsOneWidget);
  });
}
