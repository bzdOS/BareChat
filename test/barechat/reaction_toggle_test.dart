// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// REQ-EMOJI-005: "tap reaction twice: first tap adds, second tap removes (no
// duplicates)" was not real — chat_controller.dart's old sendReaction path
// always sent a new m.reaction event regardless of prior state, while
// message_bubble.dart's _toggleReaction only used the "already reacted?"
// check to pick a Snackbar string. This tests the pure decision logic that
// now actually drives the toggle (findOwnReaction, used by
// ChatController.toggleReaction) without requiring a live backend.
import 'package:barechat/barechat/domain/models.dart';
import 'package:barechat/barechat/ui/chat_controller.dart';
import 'package:flutter_test/flutter_test.dart';

BCEvent reaction(String id, {required String sender, required String key}) =>
    BCEvent(
      id,
      senderId: sender,
      eventType: 'm.reaction',
      content: {
        'm.relates_to': {
          'event_id': 'target-event',
          'key': key,
          'rel_type': 'm.annotation',
        },
      },
    );

void main() {
  const me = '@alice:example.org';
  const other = '@bob:example.org';

  // covers: REQ-EMOJI-005
  group('REQ-EMOJI-005: findOwnReaction', () {
    test('returns null when there are no reactions at all', () {
      expect(findOwnReaction(const [], me, '👍'), isNull);
    });

    test('returns null when only other users reacted with this key', () {
      final reactions = [reaction('r1', sender: other, key: '👍')];
      expect(findOwnReaction(reactions, me, '👍'), isNull);
    });

    test('returns null when I reacted, but with a different key', () {
      final reactions = [reaction('r1', sender: me, key: '❤️')];
      expect(findOwnReaction(reactions, me, '👍'), isNull);
    });

    test('finds my own reaction with the exact matching key', () {
      final mine = reaction('r1', sender: me, key: '👍');
      final reactions = [reaction('r0', sender: other, key: '👍'), mine];
      expect(findOwnReaction(reactions, me, '👍'), same(mine));
    });

    test('does not confuse two different keys from the same user', () {
      final fire = reaction('r1', sender: me, key: '🔥');
      final heart = reaction('r2', sender: me, key: '❤️');
      final reactions = [fire, heart];
      expect(findOwnReaction(reactions, me, '❤️'), same(heart));
      expect(findOwnReaction(reactions, me, '🔥'), same(fire));
      expect(findOwnReaction(reactions, me, '😂'), isNull);
    });
  });

  // covers: REQ-EMOJI-005
  group('REQ-EMOJI-005: toggle simulation (first tap adds, second removes)', () {
    // Mirrors exactly what ChatController.toggleReaction does with
    // findOwnReaction, but drives it against a plain mutable list instead
    // of a live ChatController/backend, so the add<->remove cycle (the
    // actual behaviour the requirement's <verify> describes) is exercised
    // without FFI.
    test('same emoji twice nets zero duplicates; a third tap re-adds it', () {
      final reactions = <BCEvent>[];
      var nextId = 0;

      bool tap(String key) {
        final mine = findOwnReaction(reactions, me, key);
        if (mine != null) {
          reactions.remove(mine);
          return false; // removed
        }
        reactions.add(reaction('gen-${nextId++}', sender: me, key: key));
        return true; // added
      }

      expect(tap('🔥'), isTrue);
      expect(
        reactions.where(
          (r) => r.senderId == me && r.content?['m.relates_to']?['key'] == '🔥',
        ),
        hasLength(1),
      );

      expect(tap('🔥'), isFalse);
      expect(reactions.where((r) => r.senderId == me), isEmpty);

      expect(tap('🔥'), isTrue);
      expect(
        reactions.where(
          (r) => r.senderId == me && r.content?['m.relates_to']?['key'] == '🔥',
        ),
        hasLength(1),
      );
    });

    test('reacting with a different emoji does not remove the first', () {
      final reactions = <BCEvent>[reaction('r1', sender: me, key: '👍')];
      final mineForFire = findOwnReaction(reactions, me, '🔥');
      expect(
        mineForFire,
        isNull,
      ); // a different key -> this is an add, not a remove
      reactions.add(reaction('r2', sender: me, key: '🔥'));
      expect(reactions.where((r) => r.senderId == me), hasLength(2));
    });

    test(
      'another user reacting with the same key never affects my own reaction',
      () {
        final reactions = <BCEvent>[reaction('r1', sender: me, key: '👍')];
        // Bob reacting with the same key must resolve against Bob's identity,
        // not mine — otherwise Bob's tap would incorrectly redact my reaction.
        expect(findOwnReaction(reactions, other, '👍'), isNull);
        reactions.add(reaction('r2', sender: other, key: '👍'));
        expect(findOwnReaction(reactions, me, '👍')!.id, 'r1');
        expect(findOwnReaction(reactions, other, '👍')!.id, 'r2');
      },
    );
  });
}
