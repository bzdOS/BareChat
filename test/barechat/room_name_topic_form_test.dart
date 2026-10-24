// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// Room-settings save-form cleanup: one save button per screen (not one per
// field), each counter inside its own field, and every icon button carrying
// a real semantics label (not just a tooltip) so the accessibility tree
// names it. Tested here directly against the production `RoomNameTopicForm`
// widget — it takes plain initial values plus an `onSave` callback, so no
// backend is needed to reach it.
import 'package:barechat/barechat/ui/room_settings.dart';
import 'package:barechat/l10n/l10n.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

Widget _harness({
  String name = 'Old name',
  String topic = 'Old topic',
  void Function(String name, String topic)? onSave,
  bool saving = false,
}) {
  return MaterialApp(
    localizationsDelegates: L10n.localizationsDelegates,
    supportedLocales: L10n.supportedLocales,
    home: Scaffold(
      body: RoomNameTopicForm(
        initialName: name,
        initialTopic: topic,
        alias: '#old:localhost',
        roomId: '!room:localhost',
        onSave: (n, t) async => onSave?.call(n, t),
        saving: saving,
      ),
    ),
  );
}

Future<void> _pump(WidgetTester tester, Widget w) async {
  await tester.pumpWidget(w);
  await tester.pumpAndSettle();
}

void main() {
  group('room-settings save form: one save button', () {
    testWidgets('a single save control covers both fields', (tester) async {
      await _pump(tester, _harness());
      // Exactly one save button on the whole form — the per-field
      // "Save Name"/"Save Topic" pair it replaces is gone.
      expect(find.widgetWithText(FilledButton, 'Save'), findsOneWidget);
      expect(find.text('Save Name'), findsNothing);
      expect(find.text('Save Topic'), findsNothing);
    });

    testWidgets('editing either field enables it and saves both together', (
      tester,
    ) async {
      String? savedName;
      String? savedTopic;
      await _pump(
        tester,
        _harness(
          onSave: (n, t) {
            savedName = n;
            savedTopic = t;
          },
        ),
      );
      final save = tester.widget<FilledButton>(
        find.widgetWithText(FilledButton, 'Save'),
      );
      expect(
        save.onPressed,
        isNull,
        reason: 'nothing changed yet — save must start disabled',
      );

      await tester.enterText(find.byType(TextField).first, 'New name');
      await tester.pump();
      expect(
        tester
            .widget<FilledButton>(find.widgetWithText(FilledButton, 'Save'))
            .onPressed,
        isNotNull,
      );

      await tester.tap(find.widgetWithText(FilledButton, 'Save'));
      await tester.pumpAndSettle();
      expect(savedName, 'New name');
      // The untouched field travels along unchanged — one tap saves both.
      expect(savedTopic, 'Old topic');
    });
  });

  group('room-settings save form: counters live inside the fields', () {
    testWidgets('each field carries its own N/255 counter', (tester) async {
      await _pump(tester, _harness(name: 'Twelve chars', topic: 'Hi'));
      // suffixText renders inside the InputDecorator — i.e. inside the
      // field's own border — rather than as a separate line below it.
      final fields = tester.widgetList<TextField>(find.byType(TextField));
      expect(fields, hasLength(2));
      expect(fields.elementAt(0).decoration?.suffixText, '12/255');
      expect(fields.elementAt(1).decoration?.suffixText, '2/255');
      // And no stand-alone counter line remains anywhere on the form.
      expect(find.text('12/255'), findsOneWidget);
      expect(find.text('2/255'), findsOneWidget);
    });
  });

  group('room-settings save form: icon buttons are named', () {
    testWidgets('copy and tag icons expose a semantics label', (tester) async {
      await _pump(tester, _harness());
      final handle = tester.ensureSemantics();
      // IconButton.tooltips alone leave nodes "tooltip-only" (announced but
      // not findable by label); each icon here additionally carries a
      // Semantics(label:) with the same text, so the a11y tree names it.
      expect(find.bySemanticsLabel('Copy the room name'), findsOneWidget);
      expect(find.bySemanticsLabel('Copy room ID'), findsOneWidget);
      expect(find.bySemanticsLabel('Copy topic'), findsOneWidget);
      handle.dispose();
    });
  });
}
