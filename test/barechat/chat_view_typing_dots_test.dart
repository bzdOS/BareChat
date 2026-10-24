// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// Widget tests for BCTypingDots (REQ-CHAT-059): the "<name> typing" label
// used to be static text that just appeared/disappeared with the typing
// state, never animating in place. The requirement's own verify step calls
// for "a typewriter animation or animated dots" — these tests lock down
// that the dot count actually cycles over time, and that the system
// reduce-motion preference (REQ-PLAT-038) is respected.
import 'package:barechat/barechat/ui/chat_view.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  // covers: REQ-CHAT-059
  group('BCTypingDots (REQ-CHAT-059)', () {
    testWidgets('the dot count cycles between 1 and 3 over time, not static', (
      tester,
    ) async {
      await tester.pumpWidget(
        const MaterialApp(home: Scaffold(body: BCTypingDots())),
      );

      final seen = <int>{};
      // Sample across more than one full 1200ms loop.
      for (var i = 0; i < 8; i++) {
        await tester.pump(const Duration(milliseconds: 200));
        final text = tester.widget<Text>(find.byType(Text));
        seen.add(text.data!.length);
      }

      // A static indicator would only ever produce one distinct length;
      // the animation must produce more than one over this sampling window.
      expect(seen.length, greaterThan(1));
      for (final n in seen) {
        expect(n, inInclusiveRange(1, 3));
      }
    });

    testWidgets('every sampled frame is only dots, never empty or extra text', (
      tester,
    ) async {
      await tester.pumpWidget(
        const MaterialApp(home: Scaffold(body: BCTypingDots())),
      );

      for (var i = 0; i < 6; i++) {
        await tester.pump(const Duration(milliseconds: 250));
        final text = tester.widget<Text>(find.byType(Text));
        expect(
          RegExp(r'^\.{1,3}$').hasMatch(text.data!),
          isTrue,
          reason: 'got "${text.data}"',
        );
      }
    });

    testWidgets(
      'reduce-motion preference shows a static "..." with no animation',
      (tester) async {
        await tester.pumpWidget(
          const MaterialApp(
            home: MediaQuery(
              data: MediaQueryData(disableAnimations: true),
              child: Scaffold(body: BCTypingDots()),
            ),
          ),
        );

        final before = tester.widget<Text>(find.byType(Text)).data;
        expect(before, '...');

        await tester.pump(const Duration(milliseconds: 800));
        final after = tester.widget<Text>(find.byType(Text)).data;
        expect(after, '...');
      },
    );

    testWidgets('applies the given text style', (tester) async {
      const style = TextStyle(fontSize: 42, color: Colors.red);
      await tester.pumpWidget(
        const MaterialApp(
          home: Scaffold(body: BCTypingDots(style: style)),
        ),
      );

      final text = tester.widget<Text>(find.byType(Text));
      expect(text.style, style);
    });
  });
}
