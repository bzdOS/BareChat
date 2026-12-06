// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// A message with one reaction chip must give a screen reader / UIA client
// exactly ONE node carrying the chip's "tap to toggle" hint, with and without
// the mouse hovering the chip (the hover tooltip must not add a second node
// with the same text). The AXTree spy runs over the hover.
import 'package:barechat/barechat/barechat_backend.dart';
import 'package:barechat/barechat/domain/matrix_backend.dart';
import 'package:barechat/barechat/domain/models.dart';
import 'package:barechat/barechat/ui/generated/keys.g.dart' show ChatIds;
import 'package:barechat/barechat/ui/widgets/message_bubble.dart';
import 'package:barechat/l10n/l10n.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/semantics.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/semantics.dart';
import 'support/semantics_update_spy.dart';

class _ThinBackend implements MatrixBackend {
  @override
  String? get userId => '@me:example.org';
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

BCEvent _reaction(String id, String sender, String key) => BCEvent(
  id,
  senderId: sender,
  eventType: 'm.reaction',
  content: {
    'm.relates_to': {
      'event_id': r'$t1',
      'key': key,
      'rel_type': 'm.annotation',
    },
  },
);

void main() {
  final spy = SpyTestBinding.ensureInitialized();
  setUp(() {
    SharedPreferences.setMockInitialValues({});
    BareChatBackend.injectTestBackend(_ThinBackend());
  });
  tearDown(BareChatBackend.resetBackend);

  /// Every node (walked from the root, hidden ones included) whose label or
  /// tooltip contains [hint], as "id label | tooltip".
  List<String> nodesWith(WidgetTester tester, String hint) {
    final out = <String>[];
    void walk(SemanticsNode n) {
      final d = n.getSemanticsData();
      if (d.label.contains(hint) || d.tooltip.contains(hint)) {
        out.add('node ${n.id} label="${d.label}" tooltip="${d.tooltip}"');
      }
      n.visitChildren((c) {
        walk(c);
        return true;
      });
    }

    walk(rootSemanticsNodeOf(tester));
    return out;
  }

  Future<String> pumpBubble(WidgetTester tester) async {
    await tester.binding.setSurfaceSize(const Size(900, 700));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(
      MaterialApp(
        locale: const Locale('en'),
        localizationsDelegates: L10n.localizationsDelegates,
        supportedLocales: L10n.supportedLocales,
        home: Scaffold(
          body: Builder(
            builder: (context) => BCMessageBubble(
              event: BCEvent(
                r'$t1',
                senderId: '@bob:localhost',
                body: 'hello',
                messageType: 'm.text',
                eventType: 'm.room.message',
                originServerTs: 1700000000000,
                status: BCEventStatus.sent,
                content: {'msgtype': 'm.text', 'body': 'hello'},
              ),
              roomId: '!r:localhost',
              outgoing: false,
              reactions: [_reaction('r1', '@carol:localhost', '❤')],
              onReact: (_) {},
              onDelete: () {},
              resolveMxc: (s) => s,
              isImage: false,
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    return L10n.of(
      tester.element(find.byType(BCMessageBubble)),
    ).chatViewTapReactionToToggleHint;
  }

  testWidgets('one reaction chip: exactly one toggle node, resting and hovered', (
    tester,
  ) async {
    final handle = tester.ensureSemantics();
    final hint = await pumpBubble(tester);
    final start = spy.model.violations.length;

    final resting = nodesWith(tester, hint);
    // ignore: avoid_print
    print('RESTING (${resting.length}):\n${resting.join('\n')}');
    expect(resting, hasLength(1), reason: 'resting');

    final chip = find.byWidgetPredicate(
      (w) => w is Semantics && w.properties.identifier == ChatIds.reactionChip,
    );
    expect(chip, findsOneWidget);
    final mouse = TestPointer(5, PointerDeviceKind.mouse);
    await tester.sendEventToBinding(mouse.hover(tester.getCenter(chip)));
    await tester.pump(const Duration(milliseconds: 600));
    await tester.pumpAndSettle();

    final hovered = nodesWith(tester, hint);
    // ignore: avoid_print
    print('HOVERED (${hovered.length}):\n${hovered.join('\n')}');
    // The hover tip must really be shown, or "one node" proves nothing.
    expect(
      find.textContaining(hint),
      findsOneWidget,
      reason:
          'the hover tip text must be on screen, else one node proves nothing',
    );
    expect(hovered, hasLength(1), reason: 'hovered');

    // The one node is the tappable chip: identifier, button, selected, actions.
    final node = tester.getSemantics(chip);
    final data = node.getSemanticsData();
    expect(data.identifier, ChatIds.reactionChip);
    expect(data.label, contains(hint));
    expect(data.flagsCollection.isButton, isTrue);
    expect(data.hasAction(SemanticsAction.tap), isTrue);
    expect(data.hasAction(SemanticsAction.longPress), isTrue);

    await tester.sendEventToBinding(mouse.hover(const Offset(5, 5)));
    await tester.pumpAndSettle();
    final after = spy.model.violations.sublist(start);
    // ignore: avoid_print
    print('SPY over chip hover: ${after.map((v) => v.toString()).toList()}');
    expect(after.map((v) => v.toString()).toList(), isEmpty);
    handle.dispose();
  });
}
