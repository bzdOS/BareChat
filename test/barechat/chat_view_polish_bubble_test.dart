// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// Chat view polish: bubble height, sender avatar initial and alignment.
import 'package:barechat/barechat/app/app_state.dart';
import 'package:barechat/barechat/barechat_backend.dart';
import 'package:barechat/barechat/domain/models.dart';
import 'package:barechat/barechat/ui/widgets/bc_avatar.dart';
import 'package:barechat/barechat/ui/widgets/message_bubble.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:barechat/barechat/ui/generated/keys.g.dart' show ChatKeys;

void main() {
  setUpAll(() async {
    SharedPreferences.setMockInitialValues({});
    await BareChatBackend().init();
    await initializeDateFormatting();
  });

  BCEvent ev({String? name, String sender = '@alice:example.org'}) => BCEvent(
    '\$e1',
    senderId: sender,
    senderName: name,
    body: 'hi',
    messageType: 'm.text',
    eventType: 'm.room.message',
    originServerTs: DateTime.now().millisecondsSinceEpoch,
  );

  Future<void> pumpBubble(WidgetTester t, BCEvent e) async {
    await t.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SingleChildScrollView(
            child: BCMessageBubble(
              event: e,
              roomId: '!room:example.org',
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
    await t.pump();
  }

  testWidgets('bubble surface has no empty band around the time line', (
    t,
  ) async {
    await pumpBubble(t, ev(name: 'Alice'));
    final text = t.getRect(find.text('hi'));
    final time = t.getRect(find.byKey(ChatKeys.bcTimestampText));
    final surface = t.getRect(
      find.byWidgetPredicate(
        (w) =>
            w is DecoratedBox &&
            w.decoration is BoxDecoration &&
            (w.decoration as BoxDecoration).boxShadow != null,
      ),
    );
    // Padding is 12 top and bottom: nothing but the padding may sit under
    // the time line, and the gap between body and time stays small.
    expect(surface.bottom - time.bottom, lessThanOrEqualTo(12 + 4));
    expect(time.top - text.bottom, lessThanOrEqualTo(8));
    expect(surface.height, lessThan(text.height + time.height + 24 + 8));
  });

  testWidgets('avatar initial comes from the display name', (t) async {
    await pumpBubble(t, ev(name: 'Zed', sender: '@bc_user:example.org'));
    expect(
      find.descendant(of: find.byType(BCAvatar), matching: find.text('Z')),
      findsOneWidget,
    );
  });

  testWidgets('avatar initial skips the bc_ test prefix without a name', (
    t,
  ) async {
    await pumpBubble(t, ev(sender: '@bc_mallory:example.org'));
    expect(
      find.descendant(of: find.byType(BCAvatar), matching: find.text('M')),
      findsOneWidget,
    );
    expect(
      find.descendant(of: find.byType(BCAvatar), matching: find.text('B')),
      findsNothing,
    );
  });

  testWidgets('avatar is aligned to the bubble bottom, not centred', (t) async {
    await pumpBubble(t, ev(name: 'Zed'));
    final av = t.getRect(find.byType(BCAvatar));
    final whole = t.getRect(find.byType(BCMessageBubble));
    expect(whole.bottom - av.bottom, lessThanOrEqualTo(12));
  });

  // REQ-THEME-037: the time's real tap area stays 48dp even though the line is
  // laid out at its own height. Measured by tapping, not by node size.
  for (final dy in [-19.5, 19.5]) {
    testWidgets('tap ${dy.abs()}dp ${dy < 0 ? 'above' : 'below'} the time line '
        'reaches the time handler', (t) async {
      await pumpBubble(t, ev(name: 'Alice'));
      final c = t.getCenter(find.byKey(ChatKeys.bcTimestampText));
      expect(find.byType(SnackBar), findsNothing);
      await t.tapAt(c + Offset(0, dy));
      await t.pump();
      await t.pump(const Duration(milliseconds: 300));
      expect(find.byType(SnackBar), findsOneWidget);
    });
  }
}
