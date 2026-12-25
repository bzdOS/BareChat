import 'package:barechat/barechat/generated/design_icons.g.dart';
import 'package:barechat/barechat/ui/widgets/bc_icon.dart';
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
}
