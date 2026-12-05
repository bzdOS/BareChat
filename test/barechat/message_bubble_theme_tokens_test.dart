// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// Design system 0.9: the message bubble's fill comes from the theme (which
// is generated from schema/design_tokens.xml), not from a literal, so the
// light and the dark theme paint different fills.
import 'package:barechat/barechat/barechat_backend.dart';
import 'package:barechat/barechat/domain/models.dart';
import 'package:barechat/barechat/generated/design_tokens.g.dart';
import 'package:barechat/barechat/ui/widgets/message_bubble.dart';
import 'package:barechat/config/themes.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  setUpAll(() async {
    SharedPreferences.setMockInitialValues({});
    await BareChatBackend().init();
    await initializeDateFormatting();
  });

  BCEvent event() => BCEvent(
    r'$e1',
    senderId: '@alice:example.org',
    senderName: 'Alice',
    body: 'hello',
    messageType: 'm.text',
    eventType: 'm.room.message',
    originServerTs: DateTime.now().millisecondsSinceEpoch,
  );

  /// Pumps one bubble under the app's own theme for [brightness] and
  /// returns the fill of the bubble's decorated container.
  Future<Color?> bubbleFill(
    WidgetTester tester, {
    required bool outgoing,
    required Brightness brightness,
  }) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (context) => Theme(
            data: FluffyThemes.buildTheme(context, brightness),
            child: Scaffold(
              body: BCMessageBubble(
                event: event(),
                roomId: '!room:example.org',
                outgoing: outgoing,
                reactions: const [],
                resolveMxc: (s) => s,
                onReact: (_) {},
                onDelete: () {},
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pump();
    final fills = tester
        .widgetList<Container>(
          find.descendant(
            of: find.byType(BCMessageBubble),
            matching: find.byType(Container),
          ),
        )
        .map((c) => c.decoration)
        .whereType<BoxDecoration>()
        .where((d) => d.color != null && d.boxShadow != null)
        .map((d) => d.color)
        .toList();
    expect(fills, isNotEmpty, reason: 'bubble container not found');
    return fills.first;
  }

  testWidgets('own bubble fill is the soft accent token of each theme', (t) async {
    final light = await bubbleFill(
      t,
      outgoing: true,
      brightness: Brightness.light,
    );
    final dark = await bubbleFill(
      t,
      outgoing: true,
      brightness: Brightness.dark,
    );
    expect(light, BCTokens.light.accSoft);
    expect(dark, BCTokens.dark.accSoft);
    expect(light, isNot(dark));
  });

  testWidgets('incoming bubble fill is the surface token (sur) of each theme', (
    t,
  ) async {
    final light = await bubbleFill(
      t,
      outgoing: false,
      brightness: Brightness.light,
    );
    final dark = await bubbleFill(
      t,
      outgoing: false,
      brightness: Brightness.dark,
    );
    expect(light, BCTokens.light.sur);
    expect(dark, BCTokens.dark.sur);
    expect(light, isNot(dark));
  });

  testWidgets('incoming bubble has a bd hairline, own text is ink', (t) async {
    for (final b in [Brightness.light, Brightness.dark]) {
      final p = b == Brightness.light ? BCTokens.light : BCTokens.dark;
      await bubbleFill(t, outgoing: false, brightness: b);
      final inDeco = t
          .widgetList<Container>(find.byType(Container))
          .map((c) => c.decoration)
          .whereType<BoxDecoration>()
          .firstWhere((d) => d.color == p.sur && d.boxShadow != null);
      expect(inDeco.border, Border.all(color: p.bd, width: 1));
      await bubbleFill(t, outgoing: true, brightness: b);
      final rich = t
          .widgetList<RichText>(find.byType(RichText))
          .firstWhere((r) => r.text.toPlainText().contains('hello'));
      final color = rich.text.style?.color ?? DefaultTextStyle.of(
        t.element(find.byType(BCMessageBubble)),
      ).style.color;
      expect(color, p.ink);
    }
  });
}
