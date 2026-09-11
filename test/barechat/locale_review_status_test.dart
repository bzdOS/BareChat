// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// Pure-logic tests for REQ-L10N-005's review-status lookup, independent of
// the widget tests in language_picker_test.dart that check what the picker
// actually renders from it.
import 'package:barechat/barechat/features/locale_review_status.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  // covers: REQ-L10N-005
  test('REQ-L10N-005: en is maintainer-reviewed (it is the authored '
      'template, not a translation)', () {
    expect(
      localeReviewStatus(const Locale('en')),
      LocaleReviewStatus.maintainerReviewed,
    );
  });

  // covers: REQ-L10N-005
  test('REQ-L10N-005: a translated locale with no explicit entry defaults '
      'to unreviewed, not to some more flattering status', () {
    // 'kab' (Kabyle) is one of the minority/constructed-language cases named
    // in the requirement as unreviewed machine output; it carries no
    // override in kLocaleReviewStatus and must fall through to the default.
    expect(
      localeReviewStatus(const Locale('kab')),
      LocaleReviewStatus.unreviewed,
    );
  });

  // covers: REQ-L10N-005
  test('REQ-L10N-005: a locale nobody has heard of yet also defaults to '
      'unreviewed -- the fail-safe direction only goes one way', () {
    // A hypothetical future locale code with no entry at all: adding a
    // locale must never silently read as reviewed just because nobody
    // remembered to list it.
    expect(
      localeReviewStatus(const Locale('xx')),
      LocaleReviewStatus.unreviewed,
    );
  });

  // covers: REQ-L10N-005
  test('REQ-L10N-005: kLocaleReviewStatus carries no unearned '
      'maintainer/community claims -- only "en" is overridden', () {
    // This is the assertion that actually keeps this file honest: it fails
    // the moment anyone adds a second entry to kLocaleReviewStatus without
    // updating this test to justify it, which is the point -- a status
    // upgrade should never slip in silently.
    expect(
      kLocaleReviewStatus,
      {'en': LocaleReviewStatus.maintainerReviewed},
    );
  });
}
