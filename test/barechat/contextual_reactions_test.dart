// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

// REQ-EMOJI-019 (#194/#284/#285/#585/#2598/#12/#2594): "React to a message;
// suggested emoji match the message context rather than random choices."
// contextualReactions/withContextualReactions (lib/barechat/ui/utils.dart)
// are the pure decision logic behind that — checked directly here so the
// keyword matching itself is pinned independent of any picker/hover-bar
// widget wiring it.
import 'package:barechat/barechat/ui/utils.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('contextualReactions', () {
    test('null/blank/whitespace-only body -> no suggestions', () {
      expect(contextualReactions(null), isEmpty);
      expect(contextualReactions(''), isEmpty);
      expect(contextualReactions('   '), isEmpty);
    });

    test('a message with no matching keyword -> no suggestions', () {
      expect(contextualReactions('the meeting is at noon'), isEmpty);
    });

    test('a question mark suggests thinking/acknowledgement emoji', () {
      expect(
        contextualReactions('are you coming tonight?'),
        containsAll(['🤔', '👍']),
      );
    });

    test('"happy birthday" suggests cake/party emoji', () {
      expect(
        contextualReactions('happy birthday!!'),
        containsAll(['🎂', '🎉']),
      );
    });

    test('"thank you" / "thanks" suggest gratitude emoji', () {
      expect(
        contextualReactions('thank you so much for this'),
        containsAll(['🙏', '❤️']),
      );
      expect(contextualReactions('thanks a lot'), containsAll(['🙏', '❤️']));
    });

    test(
      'a sad/loss message suggests sympathetic emoji, not celebratory ones',
      () {
        final result = contextualReactions('so sorry for your loss, rip');
        expect(result, contains('😢'));
        expect(result, isNot(contains('🎉')));
      },
    );

    test('is case-insensitive', () {
      expect(contextualReactions('HAPPY BIRTHDAY'), containsAll(['🎂', '🎉']));
    });

    test('matching multiple keywords merges without duplicate emoji', () {
      final result = contextualReactions(
        'thanks, and congrats on the promotion!',
      );
      expect(result.toSet().length, result.length);
      expect(result, containsAll(['🙏', '❤️', '🎉', '👏']));
    });

    test('respects the take cap', () {
      final result = contextualReactions(
        'thanks, congrats, amazing, awesome, wow?',
        take: 3,
      );
      expect(result.length, 3);
    });
  });

  group('withContextualReactions', () {
    const frequent = ['👍', '❤️', '😂', '😮', '😢', '🙏'];

    test('no contextual match -> falls back to frequent alone', () {
      expect(
        withContextualReactions('the meeting is at noon', frequent),
        frequent,
      );
      expect(withContextualReactions(null, frequent), frequent);
    });

    test('contextual matches lead, backfilled by frequent up to take', () {
      final result = withContextualReactions(
        'happy birthday!',
        frequent,
        take: 6,
      );
      expect(result.take(2), ['🎂', '🎉']);
      expect(result.length, 6);
      // Backfill never duplicates an emoji contextual already suggested.
      expect(result.toSet().length, result.length);
    });

    test('respects the take cap even when contextual alone exceeds it', () {
      final result = withContextualReactions(
        'thanks, congrats, amazing!',
        frequent,
        take: 2,
      );
      expect(result.length, 2);
    });
  });
}
