// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// The release Windows build showed the Theme settings OLED switch's
// subtitle rendered verbatim as "FC #2766" — an upstream FluffyChat issue
// number leaking into user-facing UI. Investigating from that screenshot
// found the same defect class in the What's New sheet: every one of
// kFeatures' generated entries carries an `issue:` field (upstream issue
// provenance, legitimate in the generated data), and the sheet used to
// interpolate it straight into the visible subtitle
// ('${f.description}\n${f.issue}') for every row. It also claimed "New in
// this version" while iterating the *entire* historical kFeatures list,
// which would misrepresent every future release once features.g.dart grows
// entries for versions other than the one currently running.
//
// This test asserts the rendered subtitle text never contains an issue
// reference, and that only the newest version group in kFeatures (the
// group sharing kFeatures.first.version, since the list is generated
// newest-first) is shown — not the full historical list.
import 'package:barechat/barechat/features/whats_new.dart';
import 'package:barechat/barechat/generated/features.g.dart';
import 'package:barechat/l10n/l10n.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  Future<void> pumpWhatsNew(WidgetTester tester) async {
    // Tall enough that every ListTile fits inside the viewport without
    // scrolling — otherwise the sliver list only builds elements for rows
    // near the viewport/cache extent, and find.byType(ListTile) would
    // undercount even a correctly-rendered list. A plain ListView(children:
    // [...]) (used here, not .builder) still lazily builds only the
    // on/near-screen slice of a SliverList — the fixed list of Widget
    // *configurations* existing up front doesn't mean Elements exist for
    // off-screen ones. 30000px (the previous bound) was enough for the
    // ~330 features of an earlier pass but not for today's 379 (~80px/row
    // means ~379 rows already exceeds 30000px) — silently missing exactly
    // the last 10 rows, caught via requirements/map's own regeneration in
    // the REQ-MEDIA-039 pass, not a scrolling/rendering bug in the widget
    // itself. Raised well past features_test.dart's own 390 ceiling's
    // headroom (390 rows x ~80px is still well under 60000px) rather than
    // to the bare minimum, so the next reasonable amount of real growth
    // doesn't silently trip this same undercount again.
    tester.view.physicalSize = const Size(800, 60000);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: L10n.localizationsDelegates,
        supportedLocales: L10n.supportedLocales,
        home: const WhatsNewSheet(),
      ),
    );
    await tester.pumpAndSettle();
  }

  group("What's New sheet does not leak upstream issue numbers", () {
    testWidgets('no rendered text contains an issue reference like "FC #"', (
      tester,
    ) async {
      await pumpWhatsNew(tester);

      final issuePattern = RegExp(r'FC #\d+|#\d+');
      final leaked = <String>[];
      for (final element in find.byType(Text).evaluate()) {
        final widget = element.widget as Text;
        final data = widget.data;
        if (data != null && issuePattern.hasMatch(data)) {
          leaked.add(data);
        }
      }
      expect(
        leaked,
        isEmpty,
        reason:
            'An upstream issue reference leaked into a visible Text '
            'widget: $leaked',
      );

      // Sanity: kFeatures genuinely does carry issue text that would have
      // matched the pattern above, so a passing test above is not
      // vacuously true — this proves the pattern is meaningful.
      expect(kFeatures.any((f) => issuePattern.hasMatch(f.issue)), isTrue);
    });

    testWidgets(
      'only the current-version feature group is listed, not all of kFeatures',
      (tester) async {
        await pumpWhatsNew(tester);

        final expectedCount = kFeatures.isEmpty
            ? 0
            : kFeatures
                  .where((f) => f.version == kFeatures.first.version)
                  .length;

        expect(find.byType(ListTile), findsNWidgets(expectedCount));
      },
    );
  });
}
