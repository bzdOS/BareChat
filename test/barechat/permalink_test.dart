// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

import 'package:barechat/barechat/ui/widgets/message_bubble.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  // covers: REQ-MISC-005
  test('permalinkFor builds a matrix.to URL with room id and event id', () {
    expect(
      permalinkFor('!abc:server.example', r'$22event$22'),
      r'https://matrix.to/#/!abc:server.example/$22event$22',
    );
    expect(
      permalinkFor('!room:matrix.org', 'ev42'),
      'https://matrix.to/#/!room:matrix.org/ev42',
    );
  });

  // REQ-MISC-005 (FC #154): matrixToTarget is the parsing counterpart of
  // permalinkFor above — it used to only ever return the room id
  // (_matrixToRoomId), silently dropping any event id a permalink named,
  // so tapping an event-specific matrix.to link opened the room but never
  // scrolled to/highlighted the actual message.
  group('matrixToTarget', () {
    test('room-only permalink: eventId is null', () {
      final target = matrixToTarget('https://matrix.to/#/!room:matrix.org');
      expect(target, isNotNull);
      expect(target!.roomId, '!room:matrix.org');
      expect(target.eventId, isNull);
    });

    test('room + event permalink: both are extracted', () {
      final target = matrixToTarget(
        'https://matrix.to/#/!room:matrix.org/\$ev42',
      );
      expect(target, isNotNull);
      expect(target!.roomId, '!room:matrix.org');
      expect(target.eventId, r'$ev42');
    });

    test('round-trips through permalinkFor', () {
      final url = permalinkFor('!abc:server.example', r'$22event$22');
      final target = matrixToTarget(url);
      expect(target, isNotNull);
      expect(target!.roomId, '!abc:server.example');
      expect(target.eventId, r'$22event$22');
    });

    test('a trailing ?via=<server> on the event id is stripped', () {
      final target = matrixToTarget(
        'https://matrix.to/#/!room:matrix.org/\$ev42?via=matrix.org&via=another.example',
      );
      expect(target, isNotNull);
      expect(target!.eventId, r'$ev42');
    });

    test('not a matrix.to URL at all returns null', () {
      expect(matrixToTarget('https://example.org/#/!room:matrix.org'), isNull);
      expect(matrixToTarget('not a url'), isNull);
    });

    test('malformed fragment (no leading slash) returns null', () {
      expect(matrixToTarget('https://matrix.to/#room:matrix.org'), isNull);
    });

    test('empty room id segment returns null rather than an empty roomId', () {
      expect(matrixToTarget('https://matrix.to/#/'), isNull);
    });
  });

  // covers: REQ-CHAT-039
  group('REQ-CHAT-039: permalinkTargetsCurrentRoomEvent', () {
    test(
      'a permalink to an event in the currently-open room is an in-place jump',
      () {
        final parsed = matrixToTarget(
          'https://matrix.to/#/!room:matrix.org/\$ev42',
        )!;
        expect(
          permalinkTargetsCurrentRoomEvent(parsed, '!room:matrix.org'),
          isTrue,
        );
      },
    );

    test(
      'a permalink to a DIFFERENT room is not an in-place jump, even with an event id',
      () {
        final parsed = matrixToTarget(
          'https://matrix.to/#/!other:matrix.org/\$ev42',
        )!;
        expect(
          permalinkTargetsCurrentRoomEvent(parsed, '!room:matrix.org'),
          isFalse,
        );
      },
    );

    test('a room-only permalink (no event id) to the same room is not an '
        'in-place jump — nothing to scroll to', () {
      final parsed = matrixToTarget('https://matrix.to/#/!room:matrix.org')!;
      expect(
        permalinkTargetsCurrentRoomEvent(parsed, '!room:matrix.org'),
        isFalse,
      );
    });
  });
}
