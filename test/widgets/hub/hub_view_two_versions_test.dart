// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

// START_HUB_VIEW_TWO_VERSIONS_TEST
/// purpose: The update path of the hub view in one run of one binary: the board
///   gets the real server package (v1), then a second version (v2); the
///   canonical dumps of the open screen differ.
/// intent: equal dumps are a failure: a board that does not follow its package
///   cannot pass.
/// fixture: fixtures/hub_view_package.json is the server's bytes;
///   hub_view_package_v2.json a mutated copy. The dumps are compared with
///   fixtures/hub_view_screen_v*.canonical.json (UPDATE_CONFORMANCE=1 rewrites
///   them after a reviewed change).
// END_HUB_VIEW_TWO_VERSIONS_TEST
import 'dart:convert';
import 'dart:io';

import 'package:barechat/barechat/ui/generated/keys.g.dart';
import 'package:barechat/l10n/l10n.dart';
import 'package:barechat/render/hub_view.dart';
import 'package:barechat/widgets/hub/hub_widgets.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:barechat/barechat/generated/design_icons.g.dart';
import '../../barechat/support/glyph_finder.dart';

const String _fixtures = 'test/widgets/hub/fixtures';

/// What the open page draws, in tree order: every hub widget with the arguments
/// it got.
// START_HUB_SCREEN_DUMP
String _dump(WidgetTester t) {
  final drawn = find.descendant(
    of: find.bySemanticsIdentifier(FleetHubIds.hubBoard),
    matching: find.byWidgetPredicate(
      (w) =>
          w is HubTaskCard ||
          w is HubPresenceStrip ||
          w is HubLawsCard ||
          w is HubJournalRow,
    ),
  );
  return const JsonEncoder.withIndent('  ').convert(<Object?>[
    for (final w in t.widgetList(drawn))
      switch (w) {
        HubTaskCard() => <String, Object?>{
          'type': 'TaskCard',
          'id': w.id,
          'title': w.title,
          'priority': w.priority,
        },
        HubPresenceStrip() => <String, Object?>{
          'type': 'PresenceStrip',
          'people': w.people,
        },
        HubLawsCard() => <String, Object?>{'type': 'LawsCard', 'laws': w.laws},
        HubJournalRow() => <String, Object?>{
          'type': 'JournalRow',
          'kind': w.kind,
          'text': w.text,
        },
        _ => throw StateError('not a dumped widget: $w'),
      },
  ]);
}
// END_HUB_SCREEN_DUMP

void _expectReference(String name, String actual) {
  final file = File('$_fixtures/$name');
  if (Platform.environment['UPDATE_CONFORMANCE'] == '1') {
    file.writeAsStringSync('$actual\n');
    return;
  }
  expect(actual, file.readAsStringSync().trim());
}

void main() {
  testWidgets('two package versions in one run give two screen dumps', (
    t,
  ) async {
    Future<String> show(String name) async {
      await t.pumpWidget(
        MaterialApp(
          localizationsDelegates: L10n.localizationsDelegates,
          supportedLocales: L10n.supportedLocales,
          home: Scaffold(
            body: HubViewBoard(
              package:
                  jsonDecode(File('$_fixtures/$name').readAsStringSync())
                      as Map<String, dynamic>,
            ),
          ),
        ),
      );
      await t.pumpAndSettle();
      // the closed column comes folded
      final folded = findGlyph(BCIcons.chevR);
      if (folded.evaluate().isNotEmpty) {
        await t.tap(folded);
        await t.pumpAndSettle();
      }
      return _dump(t);
    }

    final first = await show('hub_view_package.json');
    final second = await show('hub_view_package_v2.json');
    expect(second, isNot(first), reason: 'the board did not follow the package');
    _expectReference('hub_view_screen_v1.canonical.json', first);
    _expectReference('hub_view_screen_v2.canonical.json', second);
    expect(t.takeException(), isNull);
  });
}
