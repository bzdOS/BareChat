// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

import 'package:barechat/barechat/generated/features.g.dart';
import 'package:barechat/barechat/generated/settings.g.dart';
import 'package:barechat/barechat/ui/icon_map.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:barechat/barechat/generated/design_icons.g.dart';

void main() {
  test('kFeatures is populated from features.xml with valid data', () {
    expect(kFeatures, isNotEmpty);
    for (final f in kFeatures) {
      expect(f.title, isNotEmpty, reason: 'feature has a title');
      expect(f.description, isNotEmpty, reason: '${f.title} has a description');
      expect(f.issue, isNotEmpty, reason: '${f.title} references an issue');
      expect(f.version, isNotEmpty, reason: '${f.title} has a version');
    }
  });

  test(
    'every feature cites its provenance — an FC issue, or BareChat itself',
    () {
      // The original requirement map was derived wholly from the FluffyChat
      // issue archive, so every feature used to carry an "FC #<n>". Work
      // BareChat originated has no upstream issue to cite, and this string is
      // user-visible (whats_new.dart), so it says so plainly rather than
      // borrowing a number that would point at an unrelated upstream report.
      final issuePattern = RegExp(r'^(FC #\d+|BareChat)$');
      for (final f in kFeatures) {
        expect(
          issuePattern.hasMatch(f.issue),
          isTrue,
          reason:
              '${f.title}: issue "${f.issue}" is neither "FC #<number>" '
              'nor "BareChat"',
        );
      }
    },
  );

  test('no duplicate feature titles', () {
    final titles = kFeatures.map((f) => f.title).toList();
    expect(
      titles.length,
      titles.toSet().length,
      reason:
          'a duplicate title means two requirements collapsed into one '
          'feature, or the same requirement got listed twice',
    );
  });

  test('feature count stays honest — list shipped capabilities only, '
      "don't hand-pad this list", () {
    // features.xml holds one feature per shipped, checked capability. An
    // earlier version drifted to 1442 entries citing only 69 distinct issues
    // (a fifth of a real "feature" per cited issue on average).
    // This bound exists to catch that regressing, not to fence off growth:
    // raise it if requirements/map grows and more become shipped for real.
    // The bound has been raised only for real growth, with headroom of a few
    // dozen entries, never as padding: every entry must cite its provenance
    // (the test below) and come from a requirement that really holds.
    expect(
      kFeatures.length,
      lessThan(420),
      reason:
          "suspiciously high — check requirements/map isn't being "
          'padded again instead of listing shipped capabilities',
    );
  });

  test('every kSettings and kFeatures icon name is mapped in bcIcon', () {
    for (final s in kSettings) {
      expect(
        bcIcon(s.icon),
        isNot(equals(BCIcons.check)),
        reason: 'settings icon ${s.icon} falls back to BCIcons.check',
      );
    }
    for (final f in kFeatures) {
      expect(
        bcIcon(f.icon),
        isNot(equals(BCIcons.check)),
        reason: 'feature icon ${f.icon} falls back to BCIcons.check',
      );
    }
  });
}
