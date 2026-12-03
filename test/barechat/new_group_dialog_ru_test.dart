// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

import 'package:barechat/barechat/ui/widgets/dialogs.dart';
import 'package:barechat/l10n/l10n.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

// covers: REQ-E2EE-005
Future<void> _open(WidgetTester tester, Locale locale, List<Object?> out) async {
  await tester.pumpWidget(const SizedBox());
  // Throwaway warm-up: the first load of a deferred locale per process
  // races the first frame.
  await tester.pumpWidget(
    MaterialApp(
      locale: locale,
      localizationsDelegates: L10n.localizationsDelegates,
      supportedLocales: L10n.supportedLocales,
      home: const SizedBox(),
    ),
  );
  await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 300)));
  await tester.pumpAndSettle();
  await tester.pumpWidget(
    MaterialApp(
      locale: locale,
      localizationsDelegates: L10n.localizationsDelegates,
      supportedLocales: L10n.supportedLocales,
      home: Builder(
        builder: (context) => TextButton(
          onPressed: () async =>
              out.add(await showDialog<Object>(context: context, builder: (_) => const BCCreateRoomDialog())),
          child: const Text('open'),
        ),
      ),
    ),
  );
  for (var i = 0; i < 20 && find.text('open').evaluate().isEmpty; i++) {
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 100)));
    await tester.pump();
  }
  await tester.pumpAndSettle();
  await tester.tap(find.text('open'));
  await tester.pumpAndSettle();
}

void main() {
  testWidgets('New group dialog is fully Russian in the ru locale', (tester) async {
    final out = <Object?>[];
    await _open(tester, const Locale('ru'), out);
    expect(find.text('Шифровать'), findsOneWidget);
    expect(find.text('Название комнаты'), findsOneWidget);
    expect(find.text('Тема (необязательно)'), findsOneWidget);
    expect(find.text('Создать'), findsOneWidget);
    expect(find.text('Room name'), findsNothing);
    expect(find.text('Create'), findsNothing);
  });
}
