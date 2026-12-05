import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:barechat/barechat/ui/chat_view.dart';
import 'package:barechat/l10n/l10n.dart';

void main() {
  testWidgets('recording status semantics stay stable while time ticks', (
    tester,
  ) async {
    final handle = tester.ensureSemantics();
    final elapsed = ValueNotifier<int>(3);
    await tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: L10n.localizationsDelegates,
        supportedLocales: L10n.supportedLocales,
        home: Scaffold(body: RecordingStatusLine(elapsed: elapsed)),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.textContaining('0:03'), findsOneWidget);
    final node = tester.getSemantics(find.byType(RecordingStatusLine));
    final before = node.label;
    expect(before, isNotEmpty);

    elapsed.value = 4;
    await tester.pump();
    expect(find.textContaining('0:04'), findsOneWidget);
    final after = tester.getSemantics(find.byType(RecordingStatusLine)).label;
    expect(after, before);
    expect(after.contains('0:03'), isFalse);
    expect(after.contains('0:04'), isFalse);
    handle.dispose();
  });
}
