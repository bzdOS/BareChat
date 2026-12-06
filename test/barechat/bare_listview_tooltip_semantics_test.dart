// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// Minimal reproduction, no BareChat code. Two sibling Tooltips in one Column
// (as the room settings name and topic fields): each Tooltip is an
// OverlayPortal whose child Semantics carries a traversalParentIdentifier, and
// with no semantic boundary of its own that config is merged into the Column's
// node, where only ONE identifier survives. The hovered second tooltip's
// overlay node is then sent in an update that no node lists as a child (the
// REACH rule of support/semantics_update_spy.dart; the engine's ui::AXTree
// rejects such an update and keeps a broken tree). This is Flutter's
// grafting of OverlayPortal semantics, not ListView scrolling: the same list
// without the second Tooltip, or with each Tooltip in its own
// Semantics(container: true), is clean.
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'support/semantics_update_spy.dart';

enum _Wrap { plain, container }

void main() {
  final spy = SpyTestBinding.ensureInitialized();

  Future<(List<String>, int)> run(
    WidgetTester tester, {
    required int tooltips,
    _Wrap wrap = _Wrap.plain,
  }) async {
    final handle = tester.ensureSemantics();
    tester.view.physicalSize = const Size(1000, 700);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    Widget field(int i) {
      final f = TextField(decoration: InputDecoration(labelText: 'f$i'));
      if (i >= tooltips) return f;
      final t = Tooltip(
        message: 'tip $i',
        child: MergeSemantics(
          child: Semantics(identifier: 'id$i', child: f),
        ),
      );
      return wrap == _Wrap.container ? Semantics(container: true, child: t) : t;
    }

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: ListView(
            children: [
              for (var i = 0; i < 12; i++) ListTile(title: Text('row $i')),
              Column(children: [field(0), field(1)]),
              for (var i = 12; i < 40; i++) ListTile(title: Text('row $i')),
            ],
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.byType(TextField).last);
    await tester.pumpAndSettle();
    spy.model.violations.clear();
    var tipSeen = 0;
    final pointer = TestPointer(1, PointerDeviceKind.mouse);
    await tester.sendEventToBinding(
      pointer.hover(tester.getCenter(find.byType(TextField).last)),
    );
    for (final dy in [120.0, -120.0]) {
      for (var i = 0; i < 25; i++) {
        await tester.sendEventToBinding(pointer.scroll(Offset(0, dy)));
        await tester.pump(const Duration(milliseconds: 50));
        if (find.textContaining('tip ').evaluate().isNotEmpty) {
          tipSeen++;
          // ignore: avoid_print
          print(
            '  shown: ${find.textContaining('tip ').evaluate().map((e) => (e.widget as Text).textSpan?.toPlainText())}',
          );
        }
      }
    }
    await tester.pumpAndSettle();
    handle.dispose();
    return (spy.model.violations.map((v) => v.toString()).toList(), tipSeen);
  }

  testWidgets('one Tooltip in the list: no violation', (tester) async {
    final (v, seen) = await run(tester, tooltips: 1);
    // ignore: avoid_print
    print('one tooltip: shown frames=$seen violations=${v.length}');
    expect(seen, greaterThan(0), reason: 'the hover tooltip really appeared');
    expect(v, isEmpty);
  });

  testWidgets('two sibling Tooltips: second one orphans its overlay node', (
    tester,
  ) async {
    final (v, seen) = await run(tester, tooltips: 2);
    // ignore: avoid_print
    print(
      'two tooltips: shown frames=$seen violations=${v.length}\n${v.join('\n')}',
    );
    expect(seen, greaterThan(0));
    // Documents the Flutter behaviour and falsifies the model on a real
    // defect: without a container the hovered tooltip overlay is orphaned.
    expect(
      v.where((e) => e.startsWith('[REACH]')),
      isNotEmpty,
      reason: 'the model must flag the orphaned tooltip overlay node',
    );
  });

  testWidgets(
    'two sibling Tooltips each in Semantics(container: true): clean',
    (tester) async {
      final (v, seen) = await run(tester, tooltips: 2, wrap: _Wrap.container);
      // ignore: avoid_print
      print(
        'two tooltips, container: shown frames=$seen violations=${v.length}',
      );
      expect(seen, greaterThan(0));
      expect(v, isEmpty);
    },
  );
}
