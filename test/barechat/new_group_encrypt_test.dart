// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

import 'package:barechat/barechat/ui/generated/keys.g.dart';
import 'package:barechat/barechat/ui/widgets/dialogs.dart';
import 'package:barechat/l10n/l10n.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

// covers: REQ-E2EE-005
Future<void> _open(WidgetTester tester, Locale locale, List<Object?> out, {bool initial = true}) async {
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
              out.add(await showDialog<Object>(context: context, builder: (_) => BCCreateRoomDialog(initialEncrypt: initial))),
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
  testWidgets('New group: initial Encrypt follows the preference (true -> on)', (tester) async {
    final out = <Object?>[];
    await _open(tester, const Locale('en'), out, initial: true);
    final sw = find.byKey(DialogKeys.newGroupEncryptSwitch);
    expect(find.text('Encrypt'), findsOneWidget);
    expect(tester.widget<SwitchListTile>(sw).value, isTrue);
    await tester.enterText(find.byType(TextField).first, 'team');
    await tester.tap(find.text('Create'));
    await tester.pumpAndSettle();
    final r = out.single! as ({String name, String topic, List<String> invites, bool encrypt});
    expect(r.name, 'team');
    expect(r.encrypt, isTrue);
  });

  testWidgets('New group: preference false -> off, returned as false', (tester) async {
    final out = <Object?>[];
    await _open(tester, const Locale('en'), out, initial: false);
    final sw = find.byKey(DialogKeys.newGroupEncryptSwitch);
    expect(tester.widget<SwitchListTile>(sw).value, isFalse);
    await tester.tap(find.text('Create'));
    await tester.pumpAndSettle();
    final r = out.single! as ({String name, String topic, List<String> invites, bool encrypt});
    expect(r.encrypt, isFalse);
  });

  for (final initial in [true, false]) {
    testWidgets('New group: flipping the switch returns ${!initial} (initial $initial)', (tester) async {
      final out = <Object?>[];
      await _open(tester, const Locale('en'), out, initial: initial);
      await tester.tap(find.byKey(DialogKeys.newGroupEncryptSwitch));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Create'));
      await tester.pumpAndSettle();
      final r = out.single! as ({String name, String topic, List<String> invites, bool encrypt});
      expect(r.encrypt, !initial);
    });
  }
}
