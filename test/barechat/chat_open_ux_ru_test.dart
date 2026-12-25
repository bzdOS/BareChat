// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// Under the Russian locale a message bubble shows no English UI word, next to
// the lock caption included. Kept in its own file: a locale's deferred first
// load is per process and does not coexist with the screen tests' state.
import 'package:barechat/barechat/barechat_backend.dart';
import 'package:barechat/barechat/domain/models.dart';
import 'package:barechat/barechat/ui/widgets/message_bubble.dart';
import 'package:barechat/l10n/l10n.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:barechat/barechat/generated/design_icons.g.dart';
import 'package:barechat/barechat/ui/widgets/bc_icon.dart';

BCEvent _msg(String id, String sender, String body) => BCEvent(
  id,
  senderId: sender,
  senderName: sender,
  body: body,
  messageType: 'm.text',
  eventType: 'm.room.message',
  originServerTs: 1700000000000,
  status: BCEventStatus.sent,
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    await BareChatBackend().init(dbPath: null);
  });
  tearDown(BareChatBackend.resetBackend);

  testWidgets('own, incoming and deleted bubbles carry no English word', (
    tester,
  ) async {
    final latin = RegExp(r'[A-Za-z]{2,}');
    final events = [
      (_msg(r'$o1', '@me:localhost', 'привет'), true),
      (_msg(r'$i1', '@zara:localhost', 'привет'), false),
      (
        BCEvent(
          r'$d1',
          senderId: '@me:localhost',
          redacted: true,
          messageType: 'm.text',
          eventType: 'm.room.message',
          originServerTs: 1700000000000,
        ),
        true,
      ),
    ];
    for (final c in events) {
      await tester.pumpWidget(
        MaterialApp(
          locale: const Locale('ru'),
          localizationsDelegates: L10n.localizationsDelegates,
          supportedLocales: L10n.supportedLocales,
          home: Scaffold(
            body: SizedBox(
              width: 700,
              child: BCMessageBubble(
                event: c.$1,
                roomId: '!r:localhost',
                outgoing: c.$2,
                encrypted: true,
                reactions: const [],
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
      final texts = [
        for (final t in tester.widgetList<Text>(find.byType(Text))) t.data ?? '',
      ];
      expect(texts, isNotEmpty, reason: 'the bubble must have rendered');
      expect(
        [
          for (final t in texts)
            // the sender's local part is user data, not UI copy
            if (t != 'zara' && latin.hasMatch(t)) t,
        ],
        isEmpty,
        reason: 'English UI text under ru: $texts',
      );
      expect(find.text('Зашифровано'), findsNothing);
      expect(
        find.byWidgetPredicate(
          (w) =>
              w is BCIcon &&
              w.glyph == BCIcons.lock &&
              w.semanticLabel == 'Зашифровано',
        ),
        c.$1.redacted ? findsNothing : findsOneWidget,
      );
    }
  });
}
