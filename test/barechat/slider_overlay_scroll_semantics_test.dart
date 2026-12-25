// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// On Windows the UIA tree collapsed when a message bubble's volume slider
// (a BCSlider in a row of tooltip IconButtons) left the scrollable's semantic
// clip for one frame and came back: the Material Slider's always-shown value
// indicator OverlayPortal child stays attached in the Navigator's Overlay, so
// the second update did not resend it while the engine had destroyed it
// (LEFT_PENDING / R1 "child is neither in the update nor in the tree").
// This builds such a row in a ListView, scrolls it out of the viewport clip
// (still inside the cache extent, so it stays built) and back, and requires
// the AxTreeModel (support/semantics_update_spy.dart) to report no violation.
import 'dart:ui' show SemanticsAction, SemanticsFlag, Tristate;

import 'package:barechat/barechat/ui/utils.dart';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/semantics_update_spy.dart';
import 'package:barechat/barechat/generated/design_icons.g.dart';
import 'package:barechat/barechat/ui/widgets/bc_icon.dart';

Widget _row() => Row(
  children: [
    IconButton(icon: const BCIcon(BCIcons.play), onPressed: () {}),
    withTooltipBoundary(Tooltip(
      message: 'Mute',
      child: IconButton(icon: const BCIcon(BCIcons.volume), onPressed: () {}),
    )),
    withTooltipBoundary(Tooltip(
      message: 'Volume: 50%',
      child: SizedBox(
        width: 60,
        height: 28,
        child: withTooltipBoundary(BCSlider(value: 0.5, onChanged: (_) {})),
      ),
    )),
    IconButton(icon: const BCIcon(BCIcons.gauge), onPressed: () {}),
  ],
);

final _sliderNode = find.descendant(
  of: find.byType(BCSlider),
  matching: find.byWidgetPredicate(
    (w) => w is Semantics && w.properties.slider == true,
  ),
);

void main() {
  final spy = SpyTestBinding.ensureInitialized();

  // covers: REQ-THEME-042
  testWidgets('slider row dropped by the scroll clip and re-added keeps the '
      'engine tree valid', (tester) async {
    final handle = tester.ensureSemantics();
    final controller = ScrollController();
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: ListView(
          controller: controller,
          children: [
            // One tall item (a long bubble): the row sits far below its top,
            // inside the built item but outside the viewport's semantic clip.
            SizedBox(
              height: 3000,
              child: Stack(children: [
                const Positioned(top: 0, child: Text('top of tall item')),
                Positioned(top: 1500, left: 0, right: 0, height: 60,
                    child: _row()),
              ]),
            ),
            for (var i = 0; i < 5; i++)
              SizedBox(height: 100, child: Center(child: Text('tail $i'))),
          ],
        ),
      ),
    ));
    await tester.pumpAndSettle();
    final from = spy.model.engineViolations.length;
    final fromR1 = spy.model.byRule('R1').length;

    // Row sits at y=600 (viewport 600 high): just below the viewport, built
    // via the cache extent. Scroll so it is inside, outside (above), inside.
    for (final offset in [0.0, 1200.0, 0.0, 1100.0, 0.0, 1300.0, 0.0, 1000.0, 0.0]) {
      controller.jumpTo(offset);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));
    }
    await tester.pumpAndSettle();

    final fresh = spy.model.engineViolations.sublist(from);
    expect(fresh, isEmpty, reason: fresh.join('\n'));
    expect(spy.model.byRule('R1').length, fromR1,
        reason: spy.model.byRule('R1').join('\n'));
    handle.dispose();
  });

  // covers: REQ-THEME-042
  testWidgets('BCSlider is an announced, working slider without an overlay',
      (tester) async {
    final handle = tester.ensureSemantics();
    var value = 5.0;
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: Center(
          child: StatefulBuilder(
            builder: (context, setState) => SizedBox(
              width: 200,
              child: BCSlider(
                value: value,
                min: 0,
                max: 10,
                divisions: 10,
                label: 'v',
                onChanged: (v) => setState(() => value = v),
              ),
            ),
          ),
        ),
      ),
    ));
    await tester.pump();
    final node = tester.getSemantics(_sliderNode);
    expect(node.flagsCollection.isSlider, isTrue);
    expect(node.value, '50%');
    expect(node.increasedValue, '60%');
    expect(node.decreasedValue, '40%');

    tester.semantics.performAction(find.semantics.byFlag(SemanticsFlag.isSlider), SemanticsAction.increase);
    await tester.pump();
    expect(value, 6.0);

    await tester.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
    await tester.tap(find.byType(BCSlider));
    await tester.pump();
    final box = tester.getRect(find.byType(BCSlider));
    await tester.tapAt(Offset(box.right - 1, box.center.dy));
    await tester.pump();
    expect(value, 10.0);
    await tester.dragFrom(
        Offset(box.right - 1, box.center.dy), Offset(-box.width / 2, 0));
    await tester.pump();
    expect(value, closeTo(5.0, 1.0));
    handle.dispose();
  });

  // covers: REQ-THEME-042
  testWidgets('BCSlider without onChanged is disabled', (tester) async {
    final handle = tester.ensureSemantics();
    await tester.pumpWidget(const MaterialApp(
      home: Scaffold(body: Center(child: SizedBox(width: 200, child: BCSlider(value: 0.2, onChanged: null)))),
    ));
    await tester.pump();
    final node = tester.getSemantics(_sliderNode);
    expect(node.flagsCollection.isSlider, isTrue);
    expect(node.flagsCollection.isEnabled, Tristate.isFalse);
    handle.dispose();
  });
}
