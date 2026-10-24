// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

import 'package:barechat/barechat/app/app_state.dart';
import 'package:barechat/barechat/ui/widgets/emoji_data.dart';
import 'package:barechat/barechat/ui/widgets/emoji_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    // AppState() is a singleton; reset the usage ranking this picker now
    // reads from so tests in this file don't leak into each other.
    await AppState().clearReactionFrequency();
  });

  test('searchEmojis matches keywords, not just glyphs', () {
    expect(searchEmojis('fire'), contains('🔥'));
    expect(searchEmojis('heart'), contains('❤️'));
    expect(searchEmojis('thumbs'), contains('👍'));
    expect(searchEmojis('poop'), contains('💩'));
  });

  test('searchEmojis matches glyph substring too', () {
    expect(searchEmojis('😀'), contains('😀'));
  });

  test('searchEmojis returns nothing for nonsense', () {
    expect(searchEmojis('zzzz-not-an-emoji'), isEmpty);
  });

  testWidgets('reaction picker shows common reactions when query is empty', (
    tester,
  ) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: BCEmojiPicker(reactionsOnly: true, onSelected: (_) {}),
        ),
      ),
    );

    expect(find.text('👍'), findsOneWidget);
    expect(find.text('❤️'), findsOneWidget);
  });

  testWidgets('reaction picker searches all emoji, not just common reactions', (
    tester,
  ) async {
    String? picked;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: BCEmojiPicker(
            reactionsOnly: true,
            onSelected: (e) => picked = e,
          ),
        ),
      ),
    );

    await tester.enterText(find.byType(TextField), 'fire');
    await tester.pump();

    expect(find.text('🔥'), findsOneWidget);

    await tester.tap(find.text('🔥'));
    expect(picked, '🔥');
  });

  // REQ-EMOJI-019 (#194 etc.): "suggested emoji match the message context" —
  // passing reactingToBody surfaces content-based suggestions (🎂 isn't in
  // the default fallback/frequency list, so its presence here can only come
  // from the contextual keyword match, not the pre-existing frequency-only
  // behavior these other tests already cover).
  testWidgets(
    'reactingToBody surfaces contextual suggestions (birthday -> cake emoji)',
    (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: BCEmojiPicker(
              reactionsOnly: true,
              onSelected: (_) {},
              reactingToBody: 'happy birthday!!',
            ),
          ),
        ),
      );

      expect(find.text('🎂'), findsOneWidget);
    },
  );

  testWidgets('without reactingToBody, contextual-only emoji do not appear', (
    tester,
  ) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: BCEmojiPicker(reactionsOnly: true, onSelected: (_) {}),
        ),
      ),
    );

    expect(find.text('🎂'), findsNothing);
  });

  testWidgets(
    'a reactingToBody with no keyword match falls back to the plain frequency/default row',
    (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: BCEmojiPicker(
              reactionsOnly: true,
              onSelected: (_) {},
              reactingToBody: 'the meeting is at noon',
            ),
          ),
        ),
      );

      expect(find.text('👍'), findsOneWidget);
      expect(find.text('🎂'), findsNothing);
    },
  );

  testWidgets('reaction search yields no emoji for a nonsense query', (
    tester,
  ) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: BCEmojiPicker(reactionsOnly: true, onSelected: (_) {}),
        ),
      ),
    );

    await tester.enterText(find.byType(TextField), 'zzzz-not-an-emoji');
    await tester.pump();

    expect(find.text('No emoji found'), findsOneWidget);
  });

  // covers: REQ-EMOJI-001
  testWidgets(
    'REQ-EMOJI-001: the top row is usage-derived, not the fixed common-reactions list',
    (tester) async {
      // 🤯 isn't in the hardcoded common-reactions/fallback list at all, so it
      // can only appear here because it's genuinely the user's most-used
      // reaction — proving the row tracks real usage, not a fixed set.
      await AppState().recordReactionUsed('🤯');
      await AppState().recordReactionUsed('🤯');
      await AppState().recordReactionUsed('🤯');

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: BCEmojiPicker(reactionsOnly: true, onSelected: (_) {}),
          ),
        ),
      );

      expect(find.text('🤯'), findsOneWidget);
    },
  );

  // covers: REQ-EMOJI-001
  testWidgets(
    'REQ-EMOJI-001: a heavily-used emoji is offered ahead of an unused fallback one',
    (tester) async {
      // 🔥 is in the fallback list too, so this specifically checks *ranking*
      // (not just presence): a heavily-used emoji must sort ahead of one the
      // user has never actually reacted with.
      for (var i = 0; i < 5; i++) {
        await AppState().recordReactionUsed('🔥');
      }

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: BCEmojiPicker(reactionsOnly: true, onSelected: (_) {}),
          ),
        ),
      );

      // Both are laid out left-to-right in the same 8-column grid, so a
      // smaller x offset means an earlier (higher-priority) grid cell.
      final fireOffset = tester.getTopLeft(find.text('🔥').first);
      final thumbOffset = tester.getTopLeft(find.text('👍').first);
      expect(
        fireOffset.dx,
        lessThan(thumbOffset.dx),
        reason:
            '🔥 (heavily used) must be offered before 👍 (never used) in the row',
      );
    },
  );

  // covers: REQ-EMOJI-003
  group('REQ-EMOJI-003: picker theme follows the active app theme', () {
    testWidgets('search bar border uses theme color, not hardcoded', (
      tester,
    ) async {
      await tester.pumpWidget(
        MaterialApp(
          theme: ThemeData(colorScheme: const ColorScheme.dark()),
          home: Scaffold(
            body: BCEmojiPicker(reactionsOnly: true, onSelected: (_) {}),
          ),
        ),
      );
      final searchField = tester.widget<TextField>(find.byType(TextField));
      final border = searchField.decoration?.border;
      expect(border, isA<OutlineInputBorder>());
      final outlineBorder = border as OutlineInputBorder;
      // In dark theme, outlineVariant is a visible grey, not pure white.
      // A hardcoded white border would be distinguishable from the theme color.
      expect(
        outlineBorder.borderSide.color,
        isNot(Colors.white),
        reason:
            'search border must use theme-derived color, not hardcoded white',
      );
    });
  });
}
