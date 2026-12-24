// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later

import 'package:barechat/barechat/ui/generated/keys.g.dart';
import 'package:barechat/widgets/hub/hub_widgets.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

/// Sixty cards of three kinds; the first links to the rest.
Map<String, Object?> _many() => {
  'total': 221,
  'items': [
    for (var i = 0; i < 60; i++)
      {
        'slug': 'card-with-a-rather-long-name-$i',
        'type': const ['host', 'service', 'role'][i % 3],
      },
  ],
  'edges': [
    for (var i = 1; i < 60; i++)
      {
        'from': 'card-with-a-rather-long-name-$i',
        'rel': 'runs_on',
        'to': 'card-with-a-rather-long-name-0',
      },
  ],
};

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
  for (final width in const [224.0, 700.0]) {
    testWidgets('sixty cards at $width: no node lies on another', (
      tester,
    ) async {
      await _pump(tester, HubResourceMap.fromData(_many()), width);
      final rects = [
        for (var i = 0; i < 60; i++)
          tester.getRect(
            find.byKey(
              HubOverviewKeys.resource('card-with-a-rather-long-name-$i'),
            ),
          ),
      ];
      for (var i = 0; i < rects.length; i++) {
        for (var j = i + 1; j < rects.length; j++) {
          expect(
            rects[i].deflate(0.5).overlaps(rects[j].deflate(0.5)),
            isFalse,
            reason: '$i over $j',
          );
        }
      }
      expect(tester.takeException(), isNull);
    });
  }

  test('linked cards take neighbouring cells, the rest stand by kind', () {
    final order = hubResourceOrder(
      [
        (name: 'z', kind: 'host'),
        (name: 'b', kind: 'service'),
        (name: 'a', kind: 'service'),
        (name: 'y', kind: 'host'),
        (name: 'w', kind: 'vm'),
      ],
      [(from: 'a', rel: 'runs_on', to: 'w'), (from: 'a', rel: 'x', to: 'gone')],
    );
    expect([for (final r in order) r.name], ['a', 'w', 'y', 'z', 'b']);
  });

  testWidgets('a tap names the links of a card, a second one puts it away', (
    tester,
  ) async {
    await _pump(
      tester,
      HubResourceMap.fromData(const {
        'total': 2,
        'items': [
          {'slug': 'edge', 'type': 'host'},
          {'slug': 'relay', 'type': 'service'},
        ],
        'edges': [
          {'from': 'relay', 'rel': 'runs_on', 'to': 'edge'},
        ],
      }),
      224,
    );
    final semantics = tester.ensureSemantics();
    String? caption() =>
        find
            .bySemanticsIdentifier(HubOverviewIds.resourceCaption)
            .evaluate()
            .isEmpty
        ? null
        : tester
              .getSemantics(
                find.bySemanticsIdentifier(HubOverviewIds.resourceCaption),
              )
              .label;
    await tester.tap(find.byKey(HubOverviewKeys.resource('edge')));
    await tester.pump();
    expect(caption(), 'edge · host · ← runs_on: relay');
    await tester.tap(find.byKey(HubOverviewKeys.resource('edge')));
    await tester.pump();
    expect(caption(), isNull);
    semantics.dispose();
  });

  testWidgets('a hub without cards, its lists sent as empty tables', (
    tester,
  ) async {
    await _pump(
      tester,
      HubResourceMap.fromData(const {
        'total': 0,
        'items': <String, Object?>{},
        'edges': <String, Object?>{},
      }),
      224,
    );
    expect(
      find.bySemanticsIdentifier(HubOverviewIds.resourcesEmpty),
      findsOneWidget,
    );
  });
}
