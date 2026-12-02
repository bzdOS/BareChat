// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

import 'package:barechat/barechat/domain/core_log_source.dart';
import 'package:barechat/barechat/ui/core_log_overlay.dart';
import 'package:barechat/l10n/l10n.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

class _FakeLog {
  final List<CoreLogLine> all = [];
  final List<int> asked = [];
  List<CoreLogLine> poll(int after) {
    asked.add(after);
    return all.where((l) => l.seq > after).toList();
  }
}

Widget _app(_FakeLog log, {bool enabled = true, Key? tapKey}) => MaterialApp(
      localizationsDelegates: L10n.localizationsDelegates,
      supportedLocales: L10n.supportedLocales,
      home: CoreLogOverlayHost(
        enabled: enabled,
        poll: log.poll,
        interval: const Duration(milliseconds: 100),
        child: Scaffold(
          body: Center(
            child: ElevatedButton(
              key: const Key('under'),
              onPressed: () => tapped++,
              child: const Text('under'),
            ),
          ),
        ),
      ),
    );

int tapped = 0;

void main() {
  setUp(() => tapped = 0);

  testWidgets('lines show, new lines append, polling continues after last seq',
      (tester) async {
    final log = _FakeLog()..all.add(const CoreLogLine(1, 'first line'));
    await tester.pumpWidget(_app(log));
    await tester.pumpAndSettle();
    expect(find.text('first line'), findsOneWidget);

    log.all.add(const CoreLogLine(2, 'second line'));
    await tester.pump(const Duration(milliseconds: 150));
    expect(find.text('first line'), findsOneWidget);
    expect(find.text('second line'), findsOneWidget);
    expect(log.asked.last, 1);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('absent when the flag is off', (tester) async {
    final log = _FakeLog()..all.add(const CoreLogLine(1, 'hidden'));
    await tester.pumpWidget(_app(log, enabled: false));
    await tester.pumpAndSettle();
    expect(find.byType(CoreLogOverlay), findsNothing);
    expect(find.text('hidden'), findsNothing);
    expect(log.asked, isEmpty);
  });

  testWidgets('taps pass through; toggle collapses', (tester) async {
    final log = _FakeLog()..all.add(const CoreLogLine(1, 'a line'));
    await tester.pumpWidget(_app(log));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('under')));
    expect(tapped, 1);
    await tester.tap(find.text('Hide core log'));
    await tester.pump();
    expect(find.text('a line'), findsNothing);
    expect(find.text('Show core log'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
  });
}
