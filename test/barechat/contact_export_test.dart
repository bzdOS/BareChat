// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

import 'package:barechat/barechat/features/contact_export.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  // covers: REQ-PLAT-014
  group('REQ-PLAT-014: buildVCard', () {
    test('produces a well-formed vCard 3.0 with FN, NOTE and IMPP', () {
      final vcard = buildVCard(
        userId: '@alice:example.org',
        displayName: 'Alice',
      );
      expect(vcard, startsWith('BEGIN:VCARD\r\nVERSION:3.0\r\n'));
      expect(vcard, contains('FN:Alice\r\n'));
      expect(vcard, contains('NOTE:Matrix ID: @alice:example.org\r\n'));
      expect(vcard, contains('IMPP:matrix:@alice:example.org\r\n'));
      expect(vcard, endsWith('END:VCARD\r\n'));
    });

    test(
      'falls back to the Matrix ID as the display name when none is given',
      () {
        final vcard = buildVCard(userId: '@bob:example.org');
        expect(vcard, contains('FN:@bob:example.org\r\n'));
      },
    );

    test(
      'falls back to the Matrix ID when displayName is blank/whitespace',
      () {
        final vcard = buildVCard(
          userId: '@bob:example.org',
          displayName: '   ',
        );
        expect(vcard, contains('FN:@bob:example.org\r\n'));
      },
    );

    test('escapes vCard-structural characters (RFC 2426 §5.8.4) in both '
        'the name and the Matrix ID', () {
      final vcard = buildVCard(
        userId: '@weird;user,name:example.org',
        displayName: 'Back\\slash, Semi;colon',
      );
      expect(vcard, contains('FN:Back\\\\slash\\, Semi\\;colon\r\n'));
      expect(
        vcard,
        contains('NOTE:Matrix ID: @weird\\;user\\,name:example.org\r\n'),
      );
      expect(
        vcard,
        contains('IMPP:matrix:@weird\\;user\\,name:example.org\r\n'),
      );
    });

    test(
      'escapes embedded newlines so they cannot break the vCard line structure',
      () {
        final vcard = buildVCard(
          userId: '@a:example.org',
          displayName: 'Line1\nLine2',
        );
        expect(vcard, contains('FN:Line1\\nLine2\r\n'));
        // A raw (unescaped) newline inside a value would split it across
        // multiple vCard lines — assert none exists in the FN field's value.
        final fnLine = vcard
            .split('\r\n')
            .firstWhere((l) => l.startsWith('FN:'));
        expect(fnLine, isNot(contains('\n')));
      },
    );
  });

  // covers: REQ-PLAT-014
  group('REQ-PLAT-014: contactFileBaseName', () {
    test('uses the display name, sanitized for the filesystem', () {
      expect(
        contactFileBaseName(
          userId: '@alice:example.org',
          displayName: 'Alice: Cool/Person!',
        ),
        'Alice_ Cool_Person_',
      );
    });

    test('falls back to a sanitized Matrix ID with no display name', () {
      expect(
        contactFileBaseName(userId: '@bob:example.org'),
        '_bob_example.org',
      );
    });

    test('never returns an empty string, even for a pathological input', () {
      expect(
        contactFileBaseName(userId: '@@@:::', displayName: '!!!'),
        isNotEmpty,
      );
    });
  });
}
