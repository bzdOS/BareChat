// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// REQ-MISC-005 (FC #154): the OS-level deep-link handler used to extract
// only the room id from a matrix.to/matrix: permalink, silently dropping
// any event id the link named — so opening BareChat via such a link (as
// opposed to tapping one in-app, which goes through message_bubble.dart's
// own matrixToTarget instead) opened the room but never landed on the
// specific message. targetFromUri is the pure parsing function extracted
// out of DeepLinkHandler specifically so this is directly testable —
// DeepLinkHandler itself needs the app_links plugin's platform channel to
// drive end-to-end, which nothing in this suite mocks.
import 'package:barechat/barechat/features/deep_links.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  // covers: REQ-MISC-005
  group('targetFromUri', () {
    test(
      'im.barechat://chat/<roomId> — no event id concept in this scheme',
      () {
        final target = targetFromUri(
          Uri.parse('im.barechat://chat/!room:matrix.org'),
        );
        expect(target, isNotNull);
        expect(target!.roomId, '!room:matrix.org');
        expect(target.eventId, isNull);
      },
    );

    test('im.barechat://chat/<roomId> decodes a percent-encoded room id', () {
      final target = targetFromUri(
        Uri.parse(
          'im.barechat://chat/${Uri.encodeComponent('!room:matrix.org')}',
        ),
      );
      expect(target, isNotNull);
      expect(target!.roomId, '!room:matrix.org');
    });

    test('matrix.to room-only permalink: eventId is null', () {
      final target = targetFromUri(
        Uri.parse('https://matrix.to/#/!room:matrix.org'),
      );
      expect(target, isNotNull);
      expect(target!.roomId, '!room:matrix.org');
      expect(target.eventId, isNull);
    });

    test('matrix.to room + event permalink: both are extracted', () {
      final target = targetFromUri(
        Uri.parse('https://matrix.to/#/!room:matrix.org/\$ev42'),
      );
      expect(target, isNotNull);
      expect(target!.roomId, '!room:matrix.org');
      expect(target.eventId, r'$ev42');
    });

    test('a trailing ?via=<server> on the event id is stripped', () {
      final target = targetFromUri(
        Uri.parse('https://matrix.to/#/!room:matrix.org/\$ev42?via=matrix.org'),
      );
      expect(target, isNotNull);
      expect(target!.eventId, r'$ev42');
    });

    test('matrix:<roomId> scheme form is also handled', () {
      final target = targetFromUri(
        Uri.parse('matrix:#/!room:matrix.org/\$ev1'),
      );
      expect(target, isNotNull);
      expect(target!.roomId, '!room:matrix.org');
      expect(target.eventId, r'$ev1');
    });

    test('null uri returns null', () {
      expect(targetFromUri(null), isNull);
    });

    test('unrelated scheme/host returns null', () {
      expect(targetFromUri(Uri.parse('https://example.org/whatever')), isNull);
    });

    test('login-callback is not treated as a room/event target here', () {
      // DeepLinkHandler itself special-cases login-callback separately
      // (routed to ssoCallbacks, never reaching targetFromUri in practice)
      // — this just documents that targetFromUri alone has no special
      // knowledge of it and would return null for it too, since it matches
      // neither the im.barechat://chat nor matrix.to/matrix: shapes.
      expect(
        targetFromUri(Uri.parse('im.barechat://login-callback?loginToken=abc')),
        isNull,
      );
    });
  });
}
