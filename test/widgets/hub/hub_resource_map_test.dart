// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later

import 'package:barechat/barechat/ui/generated/keys.g.dart';
import 'package:barechat/widgets/hub/hub_widgets.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

/// A centre with [near] neighbours, each with one card of its own behind it.
HubResources _star(int near) => HubResources(
  center: 'centre',
  items: [
    (name: 'centre', kind: 'host', degree: near),
    for (var i = 0; i < near; i++)
      (name: 'near-card-with-a-rather-long-name-$i', kind: 'role', degree: 2),
    for (var i = 0; i < near; i++) (name: 'far-$i', kind: 'vm', degree: 1),
  ],
  links: [
    for (var i = 0; i < near; i++) ...[
      (from: 'near-card-with-a-rather-long-name-$i', rel: 'on', to: 'centre'),
      (from: 'near-card-with-a-rather-long-name-$i', rel: 'of', to: 'far-$i'),
    ],
  ],
);

Future<void> _pump(WidgetTester tester, Widget map, double width) =>
    tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Center(
            child: SizedBox(
              width: width,
              child: SingleChildScrollView(child: map),
            ),
          ),
        ),
      ),
    );

void main() {
  test('every card stands once, under the card that links it', () {
    final rows = hubResourceTree(_star(3));
    expect(
      [for (final r in rows) r.card.name.split('-').first],
      ['centre', 'near', 'far', 'near', 'far', 'near', 'far'],
    );
    expect([for (final r in rows) r.level], [0, 1, 2, 1, 2, 1, 2]);
    expect([for (final r in rows) r.parent], [-1, 0, 1, 0, 3, 0, 5]);
    expect(rows[1].rel, '← on');
    expect(rows[2].rel, 'of →');
  });

  test('the column takes the nearest six', () {
    final rows = hubResourceTree(_star(40), most: hubColumnNodes);
    expect(rows.length, 6);
    expect([for (final r in rows) r.level], [0, 1, 1, 1, 1, 1]);
  });

  for (final width in const [224.0, 700.0]) {
    testWidgets('at $width no line of the column lies on another', (
      tester,
    ) async {
      final graph = _star(40);
      await _pump(tester, HubResourceMap(graph: graph), width);
      final shown = hubResourceTree(graph, most: hubColumnNodes);
      final rects = [
        for (final row in shown)
          tester.getRect(find.byKey(HubOverviewKeys.resource(row.card.name))),
      ];
      for (var i = 1; i < rects.length; i++) {
        expect(rects[i].top, greaterThanOrEqualTo(rects[i - 1].bottom));
      }
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('a tap asks for the card and puts it in the centre', (
    tester,
  ) async {
    final asked = <String>[];
    await _pump(
      tester,
      HubResourceMap(
        graph: _star(2),
        around: (name) async {
          asked.add(name);
          return HubResources(
            center: name,
            items: [(name: name, kind: 'vm', degree: 1)],
          );
        },
      ),
      224,
    );
    final semantics = tester.ensureSemantics();
    await tester.tap(
      find.byKey(
        HubOverviewKeys.resource('near-card-with-a-rather-long-name-1'),
      ),
    );
    await tester.pumpAndSettle();
    expect(asked, ['near-card-with-a-rather-long-name-1']);
    expect(
      tester
          .getSemantics(
            find.bySemanticsIdentifier(HubOverviewIds.resourceCaption),
          )
          .label,
      'near-card-with-a-rather-long-name-1 · vm',
    );
    semantics.dispose();
  });

  testWidgets('a hub without cards, its lists sent as empty tables', (
    tester,
  ) async {
    await _pump(
      tester,
      HubResourceMap(
        graph: HubResources.fromData(const {
          'all': 0,
          'items': <String, Object?>{},
          'edges': <String, Object?>{},
        }),
      ),
      224,
    );
    expect(
      find.bySemanticsIdentifier(HubOverviewIds.resourcesEmpty),
      findsOneWidget,
    );
  });
}
