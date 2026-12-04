// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

import 'dart:async';

import 'package:barechat/barechat/startup.dart';
import 'package:flutter_test/flutter_test.dart';

// A failing or hanging start-up step must end in an error screen that names
// the failure and offers Retry, not in an endless splash.
Future<void> _settle(WidgetTester tester) async {
  for (var i = 0; i < 10; i++) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 50)),
    );
    await tester.pump(const Duration(milliseconds: 120));
  }
}

void main() {
  testWidgets(
    'init that throws: screen shows the message and Retry calls back',
    (tester) async {
      var retried = 0;
      final w = await runStartupSteps([
        () => startupStep(
          () async => throw const FileSystemLikeError('data dir unreadable'),
        ),
      ], () => retried++);
      expect(w, isNotNull);
      await tester.pumpWidget(w!);
      await _settle(tester);
      expect(find.text('BareChat could not start'), findsOneWidget);
      expect(find.textContaining('data dir unreadable'), findsOneWidget);
      expect(find.text('Server unavailable / no network'), findsNothing);
      await tester.tap(find.text('Retry'));
      expect(retried, 1);
    },
  );

  testWidgets('init that never completes: timeout shows the error screen', (
    tester,
  ) async {
    final never = Completer<void>();
    final w = await tester.runAsync(
      () => runStartupSteps([
        () => startupStep(
          () => never.future,
          timeout: const Duration(milliseconds: 50),
        ),
      ], () {}),
    );
    expect(w, isNotNull);
    await tester.pumpWidget(w!);
    await _settle(tester);
    expect(find.text('BareChat could not start'), findsOneWidget);
    expect(find.textContaining('TimeoutException'), findsOneWidget);
    expect(find.text('Retry'), findsOneWidget);
    never.complete();
  });
}

class FileSystemLikeError implements Exception {
  final String message;
  const FileSystemLikeError(this.message);
  @override
  String toString() => message;
}
