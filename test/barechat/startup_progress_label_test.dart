import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:barechat/barechat/domain/startup_progress.dart';
import 'package:barechat/barechat/ui/widgets/startup_progress_label.dart';
import 'package:barechat/l10n/l10n.dart';

class _FakeSource implements StartupProgressSource {
  BCStartupProgress value;
  _FakeSource(this.value);
  @override
  Future<BCStartupProgress> readStartupProgress() async => value;
}

Future<void> _pump(WidgetTester t, _FakeSource s) async {
  await t.pumpWidget(MaterialApp(
    localizationsDelegates: L10n.localizationsDelegates,
    supportedLocales: L10n.supportedLocales,
    home: Scaffold(body: BCStartupProgressLabel(source: s)),
  ));
  await t.pumpAndSettle();
}

void main() {
  testWidgets('probing 3 of 10 shows "3 / 10"', (t) async {
    await _pump(t, _FakeSource(const BCStartupProgress('probing', 3, 10)));
    expect(find.text('3 / 10'), findsOneWidget);
    await t.pumpWidget(const SizedBox()); // disposes the polling timer
  });

  testWidgets('total 0 shows nothing', (t) async {
    await _pump(t, _FakeSource(BCStartupProgress.none));
    expect(find.textContaining('/'), findsNothing);
    await t.pumpWidget(const SizedBox());
  });

  testWidgets('follows the source on the next poll', (t) async {
    final s = _FakeSource(const BCStartupProgress('probing', 3, 10));
    await _pump(t, s);
    s.value = const BCStartupProgress('probing', 4, 10);
    await t.pump(const Duration(milliseconds: 600));
    expect(find.text('4 / 10'), findsOneWidget);
    await t.pumpWidget(const SizedBox());
  });
}
