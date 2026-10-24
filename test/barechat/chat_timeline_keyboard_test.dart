// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// With the keyboard open the chat timeline collapsed to ~20 px: the
// Scaffold shrinks the body by viewInsets.bottom, but the composer kept
// its own full-screen cap (half the whole screen), starving the
// timeline's Expanded. This pumps the production layout contract — an
// Expanded timeline box plus the real KeyboardCappedComposer around a
// tall composer — fed with the same viewInsets numbers the chat screen
// reads above its Scaffold, and checks the timeline keeps at least half
// of the visible body.
import 'package:barechat/barechat/ui/widgets/keyboard_capped_composer.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

const _timelineKey = ValueKey('timelineProbe');

/// The production layout contract in miniature: timeline Expanded first,
/// composer (a fixed 400 px stand-in for a tall composer state) last,
/// inside a body box already reduced by the keyboard — exactly what the
/// Scaffold hands the chat screen when viewInsets.bottom is open.
Widget _harness({
  required double bodyHeight,
  required double keyboard,
  required bool capped,
}) {
  const composer = SizedBox(height: 400, child: ColoredBox(color: Colors.grey));
  return MaterialApp(
    home: MediaQuery(
      data: const MediaQueryData(
        size: Size(800, 600),
      ).copyWith(viewInsets: EdgeInsets.only(bottom: keyboard)),
      child: Builder(
        builder: (context) {
          // Same reading point as the chat screen: above the body box, so
          // the inset the Scaffold-equivalent consumed is still visible.
          final mq = MediaQuery.of(context);
          final box = capped
              ? KeyboardCappedComposer(
                  keyboardInset: mq.viewInsets.bottom,
                  screenHeight: mq.size.height,
                  child: composer,
                )
              : composer;
          return Center(
            child: SizedBox(
              height: bodyHeight,
              child: Column(
                children: [
                  Expanded(key: _timelineKey, child: Container()),
                  box,
                ],
              ),
            ),
          );
        },
      ),
    ),
  );
}

void main() {
  testWidgets('timeline keeps half the body with the keyboard open', (
    tester,
  ) async {
    // 600 px screen, 300 px keyboard: body reduced to 300, composer
    // wants 400 and is capped at 150 — timeline must hold the other 150.
    await tester.pumpWidget(
      _harness(bodyHeight: 300, keyboard: 300, capped: true),
    );
    expect(tester.takeException(), isNull);
    expect(
      tester.getSize(find.byKey(_timelineKey)).height,
      greaterThanOrEqualTo(150.0),
    );
  });

  testWidgets('uncapped composer starves the timeline (the defect)', (
    tester,
  ) async {
    await tester.pumpWidget(
      _harness(bodyHeight: 300, keyboard: 300, capped: false),
    );
    // A 400 px composer in a 300 px body: the flex timeline gets nothing
    // and the Column overflows — this is the collapse users saw.
    expect(tester.getSize(find.byKey(_timelineKey)).height, lessThan(150.0));
    expect(tester.takeException(), isNotNull);
  });

  testWidgets('keyboard closed: wrapper is a pass-through', (tester) async {
    await tester.pumpWidget(
      _harness(bodyHeight: 600, keyboard: 0, capped: true),
    );
    expect(tester.takeException(), isNull);
    expect(tester.getSize(find.byKey(_timelineKey)).height, 200.0);
  });
}
