// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// Settings screen cleanup, four points from one audit frame:
//
//  1. the display-name field carried five explanatory lines saying one thing
//     (section heading, a tooltip on the field, the field's hint, and two
//     paragraphs underneath) — now the heading and the field's own hint;
//  2. the page mixed three grids: some headings left, some content centred,
//     paragraphs left again — now every row is full width, so a heading and
//     the content under it start at the same edge;
//  3. the MXID appeared twice in a row, once with a copy button and once in a
//     "you are signed in as …" line — now once;
//  4. the avatar placeholder was "?" whenever the display name had not arrived
//     — now the initial of the display name, or of the MXID localpart.
//
// These read the source rather than pumping the page: the page needs a live
// session (its own note says so), and the four things above are all statements
// about what the page contains rather than about how it looks. Each test names
// the change it would catch regressing.
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

void main() {
  final page = File('lib/barechat/ui/user_settings.dart').readAsStringSync();
  final avatar = File(
    'lib/barechat/ui/widgets/bc_avatar.dart',
  ).readAsStringSync();

  group('(1) the display name is explained once', () {
    test(
      'the two duplicate paragraphs are gone, the heading and hint remain',
      () {
        // NOT dropped: user_settings_name_explanations_test pins
        // shownToMembers as one of the two explanations that must survive — it
        // is the "where it shows up" half, not a third copy of "what it is".
        expect(
          page,
          contains('userSettingsDisplayNameShownToMembers'),
          reason:
              'a pin elsewhere in the suite keeps this one, and it says '
              'something the heading does not',
        );
        expect(
          page,
          isNot(contains('userSettingsChangesSyncToDevices')),
          reason: 'a second paragraph saying the same thing about the field',
        );
        expect(
          page,
          contains('userSettingsDisplayNameWhatOthersSee'),
          reason: 'the heading stays: it labels the section',
        );
        expect(
          page,
          contains('hintText: l10n.userSettingsYourDisplayNameHint'),
          reason:
              "the field's own hint stays — it is also its accessible "
              'name, which the a11y work depends on',
        );
      },
    );

    test('the tooltip that repeated the heading is gone', () {
      expect(
        page,
        isNot(contains('userSettingsYourPublicName')),
        reason:
            'a tooltip saying the same as the heading directly above the '
            'field is the third copy of one sentence',
      );
    });

    test('at most two explanatory strings remain in that block', () {
      // Counted, not listed: a new duplicate added later fails here whatever
      // it is called.
      final block = page.substring(
        page.indexOf('userSettingsDisplayNameWhatOthersSee'),
      );
      // Only the family that EXPLAIN the name; the field's own label, its
      // error text, the length counter and the "set a name" hint are distinct
      // functional texts and are not what the audit was about.
      const explanatory = {
        'userSettingsDisplayNameWhatOthersSee',
        'userSettingsYourPublicName',
        'userSettingsDisplayNameShownToMembers',
        'userSettingsChangesSyncToDevices',
      };
      // The field's own hintText is NOT one of the rendered lines: it is the
      // placeholder inside the field, drawn by the decorator, and it is the
      // field's accessible name — so it is counted by neither this test nor
      // the suite's pin.
      // Two are allowed and two of them are pinned by
      // user_settings_name_explanations_test: the heading (what a name is)
      // and shownToMembers (where it appears).
      final markers = block
          .substring(0, block.indexOf('FilledButton'))
          .split('l10n.')
          .map((piece) => piece.split(RegExp(r'[^A-Za-z]')).first)
          .where(explanatory.contains)
          .toSet();
      expect(
        markers.length,
        lessThanOrEqualTo(2),
        reason:
            'the field may be explained by at most two rendered lines; '
            'found: $markers',
      );
      expect(
        markers,
        containsAll(<String>[
          'userSettingsDisplayNameWhatOthersSee',
          'userSettingsDisplayNameShownToMembers',
        ]),
        reason:
            'and the two it keeps are the ones the other suite pins: what '
            'a name is, and where it shows up',
      );
    });
  });

  group('(2) one grid: every row full width, heading above content', () {
    test('the settings list maps its rows through the full-width helper', () {
      expect(
        page,
        contains('static Widget _fullWidth(Widget row)'),
        reason: 'the helper is what gives every row the same left edge',
      );
      expect(
        page,
        contains('].map(_fullWidth).toList()'),
        reason: 'and it must be applied to the row list, not to one row',
      );
    });

    test('the page heading is no longer a centred row', () {
      expect(
        page,
        isNot(
          contains('''                    Center(
                      child: Text(
                        l10n.userSettingsYourPublicProfile,'''),
        ),
        reason: 'the heading was the one row pinned to the centre',
      );
    });

    test('the helper really stretches, it does not just re-align', () {
      expect(
        page,
        contains('SizedBox(width: double.infinity, child: row)'),
        reason:
            'without the full width the alignment still comes from the '
            'scroll view default, which is what made the grid inconsistent',
      );
    });
  });

  group('(3) the MXID is mentioned once', () {
    test('the "signed in as" duplicate is gone, the copyable row remains', () {
      expect(
        page,
        isNot(contains('userSettingsSignedInAs')),
        reason: 'it repeated the identifier shown with the copy button',
      );
      expect(
        page,
        contains('userSettingsCopyUserIdSemantics'),
        reason:
            'the copyable row keeps its own accessible label — that row '
            'is the one that stays',
      );
    });
  });

  group('(4) the avatar placeholder is an initial, not "?"', () {
    test('the page passes a name that always exists', () {
      expect(
        page,
        contains('name: _avatarInitialSource'),
        reason:
            'the page must hand BCAvatar something to take an initial '
            'from; null is what produced the "?"',
      );
      expect(
        page,
        contains('String? get _avatarInitialSource'),
        reason: 'the fallback getter is the fix',
      );
    });

    test('the getter prefers the display name and falls back to the MXID', () {
      final start = page.indexOf('String? get _avatarInitialSource');
      final getter = page.substring(start, page.indexOf('void _onNameChanged'));
      expect(
        getter,
        contains('_displayName'),
        reason: 'the real name is the best source for the initial',
      );
      expect(
        getter,
        contains("userId.startsWith('@')"),
        reason: 'and the MXID localpart is the always-there fallback',
      );
    });

    test('BCAvatar still draws "?" when it is given nothing at all', () {
      // The "?" stays as the last resort — it is the null name, not this
      // screen. Asserted so a future "fix" cannot quietly delete it and
      // leave a blank circle with no explanation.
      expect(
        avatar,
        contains(": '?'"),
        reason:
            'the placeholder itself is unchanged; only the screen '
            'stopped arriving here without a name',
      );
    });
  });
}
