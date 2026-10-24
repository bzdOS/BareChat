// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// REQ-EMOJI-019's remaining open verify clause: "Use GKeyboard or similar to
// insert combined emoji like skin tone modifiers; the combined emoji insert
// as a single unit, not as separate characters." The audit's prior gap text
// worried that a combined/skin-tone-modified emoji or ZWJ sequence (a single
// user-perceived character made of multiple Unicode code points) might be
// corrupted by the composer's own text editing — e.g. a single backspace
// deleting only the trailing modifier code point instead of the whole
// visible glyph, since a naive UTF-16-code-unit-based delete would do
// exactly that.
//
// Investigation (this pass) found this is NOT actually broken: this Flutter
// SDK (3.44.8) already makes `EditableText` delete/select by extended
// grapheme cluster rather than by UTF-16 code unit for any non-obscured text
// field — see `EditableTextState._characterBoundary()` in
// flutter/lib/src/widgets/editable_text.dart, which returns
// `CharacterBoundary(_value.text)` (from `package:characters`, the same
// grapheme-cluster machinery this requirement's own background section
// pointed at) for `DeleteCharacterIntent`/`ExtendSelectionByCharacterIntent`
// — i.e. exactly the actions backspace and arrow-key selection route
// through. The composer's TextField (BCInputBar, chat_input.dart) sets
// neither `obscureText: true` nor any custom `inputFormatters` or Actions
// override that would bypass this, so it already gets grapheme-cluster-safe
// backspace for free from the framework.
//
// These tests exist to PIN that framework behavior against regression (a
// future Flutter upgrade, or an app-side change to BCInputBar's key
// handling/Actions, could silently reintroduce the fragmentation this
// requirement worried about) — not to add any new app-side splitting/
// re-encoding logic, since there is nothing broken here to fix.
import 'package:barechat/barechat/ui/widgets/chat_input.dart';
import 'package:characters/characters.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  // covers: REQ-EMOJI-019
  group('REQ-EMOJI-019: extended grapheme clusters delete atomically on backspace', () {
    Future<void> pumpComposer(
      WidgetTester tester, {
      required TextEditingController controller,
      required FocusNode focusNode,
    }) async {
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: BCInputBar(
              controller: controller,
              focusNode: focusNode,
              onSend: () {},
              onPickMedia: () {},
            ),
          ),
        ),
      );
      focusNode.requestFocus();
      await tester.pump();
    }

    Future<void> backspace(WidgetTester tester) async {
      await tester.sendKeyDownEvent(LogicalKeyboardKey.backspace);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.backspace);
      await tester.pump();
    }

    testWidgets('(a) a skin-tone-modified emoji is removed as one unit, not left as an '
        'orphan modifier code point', (tester) async {
      // U+1F44D THUMBS UP SIGN + U+1F3FD EMOJI MODIFIER FITZPATRICK TYPE-4 —
      // two code points, one user-perceived glyph (👍🏽).
      const emoji = '👍🏽';
      expect(
        emoji.characters.length,
        1,
        reason:
            'sanity check on the test fixture itself: this must really be a single '
            'extended grapheme cluster built from two code points, or this test would not '
            'be testing what it claims to',
      );
      expect(
        emoji.length,
        4,
        reason: 'sanity check: 4 UTF-16 code units (2 surrogate pairs)',
      );

      final controller = TextEditingController(text: emoji);
      final focusNode = FocusNode();
      addTearDown(controller.dispose);
      addTearDown(focusNode.dispose);
      await pumpComposer(tester, controller: controller, focusNode: focusNode);
      controller.selection = TextSelection.collapsed(
        offset: controller.text.length,
      );
      await tester.pump();

      await backspace(tester);

      expect(
        controller.text,
        isEmpty,
        reason:
            'a single backspace must remove the whole cluster (base glyph + skin-tone '
            'modifier) together — leaving a bare 👍 or an orphan modifier code point behind '
            'would mean the composer fragmented the grapheme cluster instead of treating it '
            'as one unit',
      );
    });

    testWidgets(
      '(b) a ZWJ family sequence is removed as one unit, not fragmented into its '
      'joined-together people',
      (tester) async {
        // Man + ZWJ + Woman + ZWJ + Girl + ZWJ + Boy — 7 code points (4 people
        // + 3 zero-width joiners), one user-perceived "family" glyph.
        const family = '👨‍👩‍👧‍👦';
        expect(
          family.characters.length,
          1,
          reason:
              'sanity check on the test fixture: a ZWJ-joined sequence like this is one '
              'extended grapheme cluster per Unicode UAX #29, even though it is 7 code points',
        );

        final controller = TextEditingController(text: family);
        final focusNode = FocusNode();
        addTearDown(controller.dispose);
        addTearDown(focusNode.dispose);
        await pumpComposer(
          tester,
          controller: controller,
          focusNode: focusNode,
        );
        controller.selection = TextSelection.collapsed(
          offset: controller.text.length,
        );
        await tester.pump();

        await backspace(tester);

        expect(
          controller.text,
          isEmpty,
          reason:
              'a single backspace on a ZWJ family sequence must remove the whole family '
              'in one go, not peel off one joined member (or a lone ZWJ) at a time',
        );
      },
    );

    testWidgets(
      'a combined emoji in the middle of other text is removed whole, leaving the '
      'rest of the message untouched',
      (tester) async {
        const family = '👨‍👩‍👧‍👦';
        final controller = TextEditingController(text: 'hi $family bye');
        final focusNode = FocusNode();
        addTearDown(controller.dispose);
        addTearDown(focusNode.dispose);
        await pumpComposer(
          tester,
          controller: controller,
          focusNode: focusNode,
        );
        // Cursor placed right after the family emoji, before the trailing " bye".
        final offset = 'hi $family'.length;
        controller.selection = TextSelection.collapsed(offset: offset);
        await tester.pump();

        await backspace(tester);

        expect(
          controller.text,
          'hi  bye',
          reason:
              'only the emoji cluster should disappear — the surrounding plain text and '
              'the space before/after it must be left exactly as typed',
        );
      },
    );

    testWidgets(
      'two adjacent skin-toned emoji: one backspace removes only the trailing one',
      (tester) async {
        const thumbsUp = '👍🏽'; // medium skin tone
        const wave = '👋🏾'; // medium-dark skin tone
        final controller = TextEditingController(text: '$thumbsUp$wave');
        final focusNode = FocusNode();
        addTearDown(controller.dispose);
        addTearDown(focusNode.dispose);
        await pumpComposer(
          tester,
          controller: controller,
          focusNode: focusNode,
        );
        controller.selection = TextSelection.collapsed(
          offset: controller.text.length,
        );
        await tester.pump();

        await backspace(tester);

        expect(
          controller.text,
          thumbsUp,
          reason:
              'deleting the second combined emoji must not touch the first one, and must '
              'not require two backspaces to clear one glyph',
        );
      },
    );

    testWidgets(
      '(c-1) regression guard: plain ASCII text still deletes one code point per '
      'backspace, unaffected by grapheme-aware deletion',
      (tester) async {
        final controller = TextEditingController(text: 'hello');
        final focusNode = FocusNode();
        addTearDown(controller.dispose);
        addTearDown(focusNode.dispose);
        await pumpComposer(
          tester,
          controller: controller,
          focusNode: focusNode,
        );
        controller.selection = TextSelection.collapsed(
          offset: controller.text.length,
        );
        await tester.pump();

        await backspace(tester);
        expect(controller.text, 'hell');
        await backspace(tester);
        expect(controller.text, 'hel');
      },
    );

    testWidgets(
      '(c-2) regression guard: a combining-mark character (base letter + combining '
      'accent, as used to compose some languages\' text) still deletes as one unit, the same '
      'way a precomposed accented letter already does',
      (tester) async {
        // "café" spelled with a bare "e" followed by COMBINING ACUTE ACCENT
        // (U+0301) instead of the precomposed U+00E9 — two code points, one
        // user-perceived letter, exactly the same shape of case as the emoji
        // tests above but via ordinary Latin-script text rather than emoji.
        const combining = 'café';
        expect(
          combining.characters.length,
          4,
          reason: 'c-a-f-é(combining) = 4 user-perceived characters',
        );
        expect(
          combining.length,
          5,
          reason: 'sanity check: 5 UTF-16 code units, one more than characters',
        );

        final controller = TextEditingController(text: combining);
        final focusNode = FocusNode();
        addTearDown(controller.dispose);
        addTearDown(focusNode.dispose);
        await pumpComposer(
          tester,
          controller: controller,
          focusNode: focusNode,
        );
        controller.selection = TextSelection.collapsed(
          offset: controller.text.length,
        );
        await tester.pump();

        await backspace(tester);

        expect(
          controller.text,
          'caf',
          reason:
              'the "e" + combining accent must be removed together as the one letter they '
              'visually form, not leaving a bare combining accent orphaned on "caf"',
        );
      },
    );

    testWidgets(
      '(c-3) regression guard: an ordinary precomposed accented letter (single code '
      'point, no combining mark involved) still deletes in one backspace as before',
      (tester) async {
        const precomposed = 'café'; // é here is the single precomposed U+00E9
        expect(precomposed.characters.length, 4);
        expect(
          precomposed.length,
          4,
          reason:
              'no surrogate pairs or combining marks: 4 code units for 4 characters',
        );

        final controller = TextEditingController(text: precomposed);
        final focusNode = FocusNode();
        addTearDown(controller.dispose);
        addTearDown(focusNode.dispose);
        await pumpComposer(
          tester,
          controller: controller,
          focusNode: focusNode,
        );
        controller.selection = TextSelection.collapsed(
          offset: controller.text.length,
        );
        await tester.pump();

        await backspace(tester);

        expect(controller.text, 'caf');
      },
    );
  });
}
