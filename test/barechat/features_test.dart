// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

import 'package:barechat/barechat/generated/features.g.dart';
import 'package:barechat/barechat/generated/settings.g.dart';
import 'package:barechat/barechat/ui/icon_map.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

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

  test('feature count stays honest — regenerate from requirements/map, '
      "don't hand-pad this list", () {
    // features.xml is generated (scripts/regen_features.py) from requirements
    // the code audit actually verified VERDICT="implemented" — one feature per
    // shipped, checked capability. The previous hand-maintained file drifted
    // to 1442 entries citing only 69 distinct issues before this pipeline
    // replaced it (a fifth of a real "feature" per cited issue on average).
    // This bound exists to catch that regressing, not to fence off growth:
    // raise it if requirements/map grows and more become implemented for real.
    // Raised from 200 to 260 as Wave 5's audit passes genuinely verified
    // more partial/missing requirements to implemented (206 as of this
    // pass, with a few blocks still merging) — real growth, not padding,
    // per this test's own stated intent above. Raised again to 300 during
    // Wave 7 (260 reached honestly, several blocks still merging). Raised
    // again to 310 reconciling a device-verification pass's own branch with
    // main: main alone was already at exactly 300, and this merge's real,
    // live-device-confirmed promotions of REQ-PLAT-028 (proximity wake lock,
    // both acquire and release genuinely observed via dumpsys power on real
    // Android hardware) and REQ-THEME-017 (app-switcher privacy, real
    // FLAG_SECURE round trip on-device) to VERDICT="implemented" account for
    // exactly the +2 that reaches 302 — modest headroom left for other
    // concurrently-merging passes in this same session, not padding.
    // Raised again to 330: an aggressive re-triage split several bundled
    // partial requirements (isolating already-fixed clauses hidden under
    // an unrelated still-open one) plus a live 4-item device-verification
    // merge (REQ-PUSH-008/014/027, REQ-THEME-028) reached 312 — real
    // decomposition and real on-device confirmation, not padding; headroom
    // left for further in-flight agent merges in this same session.
    // Raised again to 390 (REQ-MEDIA-039 pass): requirements/map had drifted
    // to 379 real VERDICT="implemented" audit entries from many concurrently
    // merged passes since the 330 bump above — regenerating features.xml
    // (scripts/regen_features.py --write, which had not been re-run in a
    // while, per this same file's own generation comment) simply caught this
    // list up to that already-true state, plus this pass's own one new
    // REQ-MEDIA-055 (image_picker lost-data recovery). Also fixed while
    // regenerating: four unrelated, pre-existing requirements
    // (REQ-CHAT-063, REQ-MISC-025, REQ-PLAT-051, REQ-FIND-016) had a
    // genuinely empty `<issues></issues>` — not "BareChat", not an `#id` —
    // which the regeneration surfaced as an `issue=""` feature entry (this
    // file's own "every feature cites its provenance" test below). Filled
    // in as `<issues>BareChat</issues>`, matching every other internally-
    // sourced requirement's own convention; not a content change to what
    // those requirements claim.
    // Raised again to 420: regenerating (regen_features.py --write, then
    // tool/gen.dart) gives 396 features, the real count of VERDICT="implemented"
    // audit entries; the checked-in features.xml (394) and features.g.dart (391)
    // were both stale, but even the fresh 396 is over the old 390 bound, so
    // the bound itself was behind real growth (two auto-save/erase media
    // requirements newly implemented). 420 leaves modest headroom only.
    expect(
      kFeatures.length,
      lessThan(420),
      reason:
          "suspiciously high — check requirements/map isn't being "
          'padded again instead of regenerated from real audit verdicts',
    );
  });

  test('every kSettings and kFeatures icon name is mapped in bcIcon', () {
    for (final s in kSettings) {
      expect(
        bcIcon(s.icon),
        isNot(equals(Icons.check)),
        reason: 'settings icon ${s.icon} falls back to Icons.check',
      );
    }
    for (final f in kFeatures) {
      expect(
        bcIcon(f.icon),
        isNot(equals(Icons.check)),
        reason: 'feature icon ${f.icon} falls back to Icons.check',
      );
    }
  });
}
