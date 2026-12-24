// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

// START_AI_HEADER
// module: test/barechat/hub_failure_test.dart
// purpose: every kind the core can name has its own phrase in each language;
//   what the app does not know is shown in the core's words, never as nothing.
// END_AI_HEADER

import 'package:barechat/barechat/agent/hub/hub_failure.dart';
import 'package:barechat/l10n/l10n.dart';
import 'package:barechat/l10n/l10n_en.dart';
import 'package:barechat/l10n/l10n_ru.dart';
import 'package:flutter_test/flutter_test.dart';

/// `hub_error::kind` of the core.
const _kinds = [
  'offline', 'silent', 'address', 'revoked', 'refused', 'server-key',
  'no-space', 'key-locked', 'joined', 'record', 'busy', 'read-only',
  'conflict', 'local', //
];

void main() {
  test('every kind of the core has a phrase of its own', () {
    expect(HubFailureKind.values.map((k) => k.word), _kinds);
    for (final l10n in <L10n>[L10nEn(), L10nRu()]) {
      final said = [
        for (final kind in _kinds) hubFailureText(l10n, kind, 'core words'),
      ];
      expect(said.toSet(), hasLength(_kinds.length));
      for (final phrase in said) {
        expect(phrase, allOf(isNotEmpty, isNot('core words')));
      }
    }
  });

  test('an unknown kind shows the words that came with it', () {
    final en = L10nEn();
    expect(hubFailureText(en, 'new-kind', 'core words'), 'core words');
    expect(hubFailureText(en, null, 'core words'), 'core words');
    expect(hubFailureText(en, 'new-kind', ''), en.hubFailOther);
    expect(hubFailureText(en, null, null), en.hubFailOther);
  });
}
