// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// The form's own gate decides whether a login is ever sent.
//
// `_submit` checks the shape of the typed address before it does anything else,
// and one of the shapes it refuses is exactly how a person writes a homeserver:
// `203.0.113.7:REDACTED` (a documentation-range address standing in for a
// stand). Recognised, it sets a message and returns — so no
// request goes out, the password never matters, and the screen looks the same
// whether it was right or wrong. That is the entire signature of a login whose
// roundtrip never reaches the UI, on a stand that answers the very same
// credentials from a console.
//
// The same address works everywhere else: a login bootstrapped from the
// environment is configured rather than typed and goes straight to the shared
// auth code, which is why that path logs in on the same build.
//
// This test pins the rule itself, because the rule is the decision: which
// addresses the form refuses. It deliberately does NOT claim to reproduce the
// screen — driving the form far enough to submit needs all three credential
// fields in one layout, and the harness has no layout that holds them all.
import 'package:barechat/barechat/ui/login.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group(
    'the form refuses an address with no scheme, before sending anything',
    () {
      test('the shapes a person actually types', () {
        expect(
          looksLikeSchemelessHostPort('203.0.113.7:REDACTED'),
          isTrue,
          reason: 'host:port, the way a stand address reads out loud',
        );
        expect(looksLikeSchemelessHostPort('127.0.0.1:1REDACTED'), isTrue);
        expect(looksLikeSchemelessHostPort('localhost:REDACTED'), isTrue);
        expect(
          looksLikeSchemelessHostPort('203.0.113.7'),
          isTrue,
          reason: 'a bare address is just as ambiguous as a port',
        );
        expect(
          looksLikeSchemelessHostPort('//203.0.113.7:REDACTED'),
          isTrue,
          reason:
              'a network-path reference looks like it has a host, and the '
              'SDK behind it still defaults to https',
        );
      });

      test('what it lets through', () {
        expect(
          looksLikeSchemelessHostPort('http://203.0.113.7:REDACTED'),
          isFalse,
          reason:
              'the form proceeds for this one, and this is the difference '
              'between the two shapes',
        );
        expect(
          looksLikeSchemelessHostPort('https://matrix.example.org'),
          isFalse,
        );
        expect(
          looksLikeSchemelessHostPort(''),
          isFalse,
          reason: 'an empty field is a different complaint, further down',
        );
        expect(looksLikeSchemelessHostPort('example.org'), isFalse);
      });
    },
  );
}
