import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:barechat/barechat/app/app_state.dart';
import 'package:barechat/barechat/barechat_backend.dart';
import 'package:barechat/barechat/domain/models.dart';
import 'package:barechat/barechat/generated/design_tokens.g.dart';
import 'package:barechat/barechat/generated/settings.g.dart';
import 'package:barechat/barechat/ui/chat_controller.dart';
import 'package:barechat/barechat/ui/widgets/message_bubble.dart';
import 'package:barechat/barechat/ui/generated/keys.g.dart' show ChatKeys;
import 'package:barechat/barechat/generated/design_icons.g.dart';
import 'package:barechat/barechat/ui/widgets/bc_icon.dart';

BCEvent _msg(String id, String sender, String body, int ts) => BCEvent(
  id,
  senderId: sender,
  messageType: 'm.text',
  eventType: 'm.room.message',
  body: body,
  originServerTs: ts,
  content: {'body': body, 'msgtype': 'm.text'},
);

BCEvent _redaction(String target) => BCEvent(
  r'$red1',
  senderId: '@bob:example.org',
  eventType: 'm.room.redaction',
  content: {'redacts': target},
);

BCEvent _edit(String id, String target, String sender, String body, int ts) =>
    BCEvent(
      id,
      senderId: sender,
      eventType: 'm.room.message',
      messageType: 'm.text',
      body: '* $body',
      originServerTs: ts,
      content: {
        'body': '* $body',
        'm.new_content': {'body': body, 'msgtype': 'm.text'},
        'm.relates_to': {'rel_type': 'm.replace', 'event_id': target},
      },
    );

Widget _bubble(BCEvent e, BCDeliveryState d, {bool outgoing = true}) =>
    MaterialApp(
      home: Scaffold(
        body: SizedBox(
          width: 600,
          child: BCMessageBubble(
            event: e,
            roomId: '!r:example.org',
            outgoing: outgoing,
            deliveryState: d,
            reactions: const [],
            resolveMxc: (s) => s,
            onReact: (_) {},
            onDelete: () {},
          ),
        ),
      ),
    );

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() async {
    SharedPreferences.setMockInitialValues({});
    await BareChatBackend().init();
  });

  group('tick states', () {
    final mine = _msg(r'$a', '@alice:example.org', 'hi', 1);
    test('own message alone is sent', () {
      expect(
        deliveryStateOf(mine, [mine], ownId: '@alice:example.org'),
        BCDeliveryState.sent,
      );
    });
    test('a newer message from the other side makes it delivered', () {
      final reply = _msg(r'$b', '@bob:example.org', 'yo', 2);
      expect(
        deliveryStateOf(mine, [reply, mine], ownId: '@alice:example.org'),
        BCDeliveryState.delivered,
      );
    });
    test('a read receipt at or after it makes it read', () {
      expect(
        deliveryStateOf(mine, [mine],
            ownId: '@alice:example.org', readUpToEventId: r'$a'),
        BCDeliveryState.read,
      );
    });
    test('a read-up-to marker on a newer event makes an older one read', () {
      final newer = _msg(r'$b', '@alice:example.org', 'again', 2);
      expect(
        deliveryStateOf(mine, [newer, mine],
            ownId: '@alice:example.org', readUpToEventId: r'$b'),
        BCDeliveryState.read,
      );
    });
    test('a read-up-to marker on an older event does not make it read', () {
      final older = _msg(r'$0', '@alice:example.org', 'first', 0);
      expect(
        deliveryStateOf(mine, [mine, older],
            ownId: '@alice:example.org', readUpToEventId: r'$0'),
        BCDeliveryState.sent,
      );
    });
    test('a read-up-to marker outside the loaded events is ignored', () {
      expect(
        deliveryStateOf(mine, [mine],
            ownId: '@alice:example.org', readUpToEventId: r'$gone'),
        BCDeliveryState.sent,
      );
    });
    testWidgets('bubble draws one tick, two ticks, two highlighted ticks',
        (tester) async {
      await tester.pumpWidget(_bubble(mine, BCDeliveryState.sent));
      await tester.pump();
      expect(find.byKey(ChatKeys.xTickSent), findsOneWidget);
      await tester.pumpWidget(_bubble(mine, BCDeliveryState.delivered));
      await tester.pump();
      expect(find.byKey(ChatKeys.xTickDelivered), findsOneWidget);
      await tester.pumpWidget(_bubble(mine, BCDeliveryState.read));
      await tester.pump();
      final icon = tester.widget<BCIcon>(find.byKey(ChatKeys.xTickRead));
      expect(icon.glyph, BCIcons.checks);
      // Read ticks take the design palette's blue (design system 0.9),
      // which differs from the delivered tick's colour.
      final palette = BCPalette.of(tester.element(find.byKey(ChatKeys.xTickRead)));
      expect(icon.color, palette.blue);
      expect(icon.color, isNot(Theme.of(tester.element(find.byKey(ChatKeys.xTickRead))).colorScheme.onSurfaceVariant));
    });
  });

  group('redaction', () {
    final target = _msg(r'$t', '@bob:example.org', 'secret', 5);
    test('setting off: text is kept and marked deleted by the sender', () {
      final out = applyRedactions([target], [_redaction(r'$t')], null,
          eraseLocal: false);
      expect(out.single.body, 'secret');
      expect(out.single.redacted, isFalse);
      expect(out.single.isRemoteDeleted, isTrue);
    });
    test('setting on: local copy is blanked', () {
      final out = applyRedactions([target], [_redaction(r'$t')], null,
          eraseLocal: true);
      expect(out.single.body, '');
      expect(out.single.redacted, isTrue);
      expect(out.single.isRemoteDeleted, isFalse);
    });
    test('the setting defaults to off', () {
      expect(AppState().boolOf(SettingKeys.allowErase), isFalse);
      final out = applyRedactions([target], [_redaction(r'$t')], null);
      expect(out.single.body, 'secret');
    });
    testWidgets('bubble shows the text and a cross instead of the tick',
        (tester) async {
      final kept = applyRedactions([target], [_redaction(r'$t')], null,
          eraseLocal: false).single;
      await tester.pumpWidget(_bubble(kept, BCDeliveryState.sent));
      await tester.pump();
      expect(find.text('secret'), findsOneWidget);
      expect(find.byKey(ChatKeys.xTickDeleted), findsOneWidget);
      expect(find.byKey(ChatKeys.xTickSent), findsNothing);
    });
  });

  group('edit history', () {
    final orig = _msg(r'$o', '@bob:example.org', 'first', 10);
    test('setting off: every version is kept, original first', () {
      final out = applyEdits([
        _edit(r'$e2', r'$o', '@bob:example.org', 'third', 30),
        _edit(r'$e1', r'$o', '@bob:example.org', 'second', 20),
        orig,
      ], eraseLocal: false);
      expect(out.single.body, 'third');
      expect(out.single.editHistory.map((v) => v['body']).toList(),
          ['first', 'second', 'third']);
    });
    test('a later edit appends to an already folded message', () {
      final once = applyEdits(
          [_edit(r'$e1', r'$o', '@bob:example.org', 'second', 20), orig],
          eraseLocal: false);
      final twice = applyEdits(
          [_edit(r'$e2', r'$o', '@bob:example.org', 'third', 30), ...once],
          eraseLocal: false);
      expect(twice.single.editHistory.map((v) => v['body']).toList(),
          ['first', 'second', 'third']);
    });
    test('setting on: no history is kept', () {
      final out = applyEdits(
          [_edit(r'$e1', r'$o', '@bob:example.org', 'second', 20), orig],
          eraseLocal: true);
      expect(out.single.body, 'second');
      expect(out.single.editHistory, isEmpty);
    });
    testWidgets('tapping the edited tag opens the history', (tester) async {
      final folded = applyEdits(
          [_edit(r'$e1', r'$o', '@bob:example.org', 'second', 20), orig],
          eraseLocal: false).single;
      await tester.pumpWidget(_bubble(folded, BCDeliveryState.sent, outgoing: false));
      await tester.pump();
      await tester.tap(find.byKey(ChatKeys.xEditHistoryOpen));
      // the bubble's double-tap recognizer holds the arena for its timeout
      await tester.pump(const Duration(milliseconds: 400));
      await tester.pumpAndSettle();
      expect(find.byKey(ChatKeys.xEditHistoryDialog), findsOneWidget);
      expect(find.text('first'), findsOneWidget);
      expect(find.text('second'), findsWidgets);
    });
  });
}
