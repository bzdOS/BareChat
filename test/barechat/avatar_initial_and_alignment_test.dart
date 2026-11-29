import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:barechat/barechat/domain/models.dart';
import 'package:barechat/barechat/ui/utils.dart';
import 'package:barechat/barechat/ui/widgets/bc_avatar.dart';
import 'package:barechat/barechat/ui/widgets/message_bubble.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:barechat/barechat/barechat_backend.dart';

Widget _bubble({String? senderName, String body = 'hello'}) {
  final e = BCEvent(
    '1',
    senderId: '@bc_test_a1:example.org',
    senderName: senderName,
    messageType: 'm.text',
    eventType: 'm.room.message',
    body: body,
    originServerTs: DateTime.now().millisecondsSinceEpoch,
  );
  return MaterialApp(
    home: Scaffold(
      body: Align(
        alignment: Alignment.topLeft,
        child: SizedBox(
          width: 600,
          child: BCMessageBubble(
            event: e,
            roomId: '!r:example.org',
            outgoing: false,
            reactions: const [],
            resolveMxc: (s) => s,
            onReact: (_) {},
            onDelete: () {},
          ),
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

  test('initial: display name wins', () {
    expect(avatarInitialName('Zed', '@bc_test_a1:example.org'), 'Zed');
  });

  test('initial: technical prefix b[ce]_ is stripped from the localpart', () {
    expect(avatarInitialName(null, '@bc_test_a1:example.org'), 'test_a1');
    expect(avatarInitialName(null, '@be_zed_a1:example.org'), 'zed_a1');
    expect(avatarInitialName('', '@alice:example.org'), 'alice');
    // A display name that is really the raw id is treated as no name.
    expect(avatarInitialName('@bc_test_a1:example.org', null), 'test_a1');
  });

  testWidgets('bubble avatar letter comes from the localpart, not the prefix',
      (t) async {
    await t.pumpWidget(_bubble());
    await t.pump();
    final av = t.widget<BCAvatar>(find.byType(BCAvatar).first);
    expect(av.name!.characters.first.toUpperCase(), 'T');
  });

  testWidgets('bubble avatar is aligned to the bottom of the bubble',
      (t) async {
    await t.pumpWidget(
      _bubble(body: 'line one\nline two\nline three\nline four\nline five'),
    );
    await t.pump();
    final avatarBottom = t.getBottomLeft(find.byType(BCAvatar).first).dy;
    final bubbleBottom = t.getBottomLeft(find.byType(BCMessageBubble)).dy;
    // Tolerance covers the footer line padding only; centred would be far off.
    expect(bubbleBottom - avatarBottom, lessThan(12));
  });

  testWidgets('single-line bubble: avatar still sits at the bubble bottom',
      (t) async {
    await t.pumpWidget(_bubble());
    await t.pump();
    final avatarBottom = t.getBottomLeft(find.byType(BCAvatar).first).dy;
    final bubbleBottom = t.getBottomLeft(find.byType(BCMessageBubble)).dy;
    expect(bubbleBottom - avatarBottom, lessThan(12));
  });
}
