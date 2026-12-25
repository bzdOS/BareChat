// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

import 'package:barechat/barechat/generated/design_icons.g.dart';
import 'package:barechat/barechat/ui/widgets/bc_icon.dart';
import 'package:barechat/barechat/ui/widgets/bc_state_icon.dart';
import 'dart:ui' show Tristate;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('every icon of the design draws inside its grid', () {
    for (final g in BCIcons.all) {
      // sampled along the line: getBounds counts the control points of arcs
      final points = <Offset>[
        for (final path in [g.stroke(), if (g.fill != null) g.fill!()])
          for (final m in path.computeMetrics())
            for (var i = 0; i <= 32; i++)
              m.getTangentForOffset(m.length * i / 32)!.position,
      ];
      expect(points, isNotEmpty, reason: g.name);
      var box = Rect.fromPoints(points.first, points.first);
      for (final p in points) {
        box = box.expandToInclude(Rect.fromPoints(p, p));
      }
      // an arc of the design may bulge a fraction of a unit past the grid
      expect(box.left, greaterThanOrEqualTo(-0.5), reason: g.name);
      expect(box.top, greaterThanOrEqualTo(-0.5), reason: g.name);
      expect(box.right, lessThanOrEqualTo(BCIcons.grid + 0.5), reason: g.name);
      expect(box.bottom, lessThanOrEqualTo(BCIcons.grid + 0.5), reason: g.name);
    }
  });

  testWidgets('BCIcon takes size and colour from the icon theme', (t) async {
    await t.pumpWidget(
      const MaterialApp(
        home: Center(
          child: IconTheme(
            data: IconThemeData(size: 40, color: Color(0xFF112233)),
            child: BCIcon(BCIcons.chat),
          ),
        ),
      ),
    );
    expect(t.getSize(find.byType(BCIcon)), const Size(40, 40));
    expect(
      find.descendant(
        of: find.byType(BCIcon),
        matching: find.byType(CustomPaint),
      ),
      paints..path(color: const Color(0xFF112233)),
    );
  });

  testWidgets('a name given to BCIcon reaches a screen reader', (t) async {
    final handle = t.ensureSemantics();
    await t.pumpWidget(
      const MaterialApp(
        home: Center(child: BCIcon(BCIcons.lock, semanticLabel: 'Encrypted')),
      ),
    );
    expect(find.bySemanticsLabel('Encrypted'), findsOneWidget);
    handle.dispose();
  });

  testWidgets('a glyph builds its outline once, however often it is painted', (t) async {
    var built = 0;
    final glyph = BCGlyph('counted', () {
      built++;
      return Path()..lineTo(24, 24);
    });
    for (final color in const [Color(0xFF000000), Color(0xFF111111), Color(0xFF222222)]) {
      await t.pumpWidget(MaterialApp(home: Center(child: BCIcon(glyph, color: color))));
    }
    expect(built, 1);
  });

  testWidgets('a forced larger box does not stretch the drawing', (t) async {
    await t.pumpWidget(const MaterialApp(
      home: Center(
        child: SizedBox.square(dimension: 48, child: BCIcon(BCIcons.search, size: 18)),
      ),
    ));
    final drawn = find.descendant(of: find.byType(BCIcon), matching: find.byType(CustomPaint));
    expect(t.getSize(drawn), const Size(18, 18));
    expect(t.getCenter(drawn), t.getCenter(find.byType(BCIcon)));
  });

  testWidgets('a directional glyph is turned over under right-to-left', (t) async {
    Widget at(TextDirection d, BCGlyph g) => Directionality(
      textDirection: d,
      child: Center(child: BCIcon(g, color: const Color(0xFF000000))),
    );
    Theme themed(Widget w) => Theme(data: ThemeData(), child: w);
    await t.pumpWidget(themed(at(TextDirection.ltr, BCIcons.arrowL)));
    expect(find.byType(Transform), findsNothing);
    await t.pumpWidget(themed(at(TextDirection.rtl, BCIcons.lock)));
    expect(find.byType(Transform), findsNothing);
    await t.pumpWidget(themed(at(TextDirection.rtl, BCIcons.arrowL)));
    expect(t.widget<Transform>(find.byType(Transform)).transform.storage[0], -1);
  });

  testWidgets('a switched-on row icon is said, coloured and on a ground', (t) async {
    final handle = t.ensureSemantics();
    Widget row(bool on) => MaterialApp(
      home: Center(child: BCStateIcon(on: on, child: const BCIcon(BCIcons.at))),
    );
    Color ground() => (t
            .widget<DecoratedBox>(find.descendant(
              of: find.byType(BCStateIcon),
              matching: find.byType(DecoratedBox),
            ))
            .decoration as BoxDecoration)
        .color!;
    await t.pumpWidget(row(false));
    final off = t.getSize(find.byType(BCStateIcon));
    expect(ground().a, 0);
    await t.pumpWidget(row(true));
    expect(ground().a, 1);
    expect(t.getSize(find.byType(BCStateIcon)), off);
    expect(
      t.getSemantics(find.byType(BCStateIcon)).getSemanticsData().flagsCollection.isToggled,
      Tristate.isTrue,
    );
    handle.dispose();
  });
}
