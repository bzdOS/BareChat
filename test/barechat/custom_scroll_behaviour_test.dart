// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later

/// REQ-PLAT-016 (#2287): a stylus-only drag on an Android/iPad tablet used
/// to not scroll at all, because this app's ScrollBehavior override dropped
/// PointerDeviceKind.stylus/invertedStylus from Flutter's own Material
/// default drag-device set. Covers both the exact set contents and an
/// actual drag-gesture simulation with only a stylus pointer.
import 'package:barechat/utils/custom_scroll_behaviour.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  // covers: REQ-PLAT-016
  test('dragDevices includes touch, trackpad, stylus and invertedStylus', () {
    final devices = CustomScrollBehavior().dragDevices;
    expect(
      devices,
      containsAll(<PointerDeviceKind>[
        PointerDeviceKind.touch,
        PointerDeviceKind.trackpad,
        PointerDeviceKind.stylus,
        PointerDeviceKind.invertedStylus,
      ]),
    );
  });

  // covers: REQ-PLAT-016
  testWidgets('a list scrolls when dragged with only a stylus pointer', (
    tester,
  ) async {
    await tester.pumpWidget(
      MaterialApp(
        scrollBehavior: CustomScrollBehavior(),
        home: Scaffold(
          body: ListView.builder(
            itemCount: 50,
            itemBuilder: (context, i) =>
                SizedBox(height: 60, child: Text('Item $i')),
          ),
        ),
      ),
    );

    final scrollableFinder = find.byType(Scrollable);
    final before = tester
        .state<ScrollableState>(scrollableFinder)
        .position
        .pixels;

    final gesture = await tester.startGesture(
      const Offset(200, 300),
      kind: PointerDeviceKind.stylus,
    );
    await gesture.moveBy(const Offset(0, -300));
    await tester.pump();
    await gesture.up();
    await tester.pumpAndSettle();

    final after = tester
        .state<ScrollableState>(scrollableFinder)
        .position
        .pixels;
    expect(
      after,
      greaterThan(before),
      reason: 'a pure-stylus drag should scroll the list, not be ignored',
    );
  });
}
