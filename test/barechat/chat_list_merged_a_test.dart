// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// Chat-list keyboard-shortcuts sheet labels (en and ru).
// Each group is one former test file; the group name is the old file name.
import 'package:barechat/barechat/ui/chat_list.dart';
import 'package:barechat/l10n/l10n.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

Future<void> _pump(WidgetTester t, Locale locale) async {
  // The locale library is deferred: load it on real async time before the
  // first frame instead of sleeping.
  await t.runAsync(() => L10n.delegate.load(locale));
  await t.pumpWidget(
    MaterialApp(
      locale: locale,
      localizationsDelegates: L10n.localizationsDelegates,
      supportedLocales: L10n.supportedLocales,
      home: const Scaffold(body: ChatListShortcutsSheet()),
    ),
  );
  await t.pumpAndSettle();
}

void main() {
  group('chat_list_shortcuts_sheet_test.dart', () {
    testWidgets('en: no Esc-logout row, Esc clears search', (t) async {
      await _pump(t, const Locale('en'));
      expect(find.text('Log out'), findsNothing);
      expect(find.text('Esc'), findsOneWidget);
      expect(find.text('Clear search'), findsOneWidget);
      expect(find.text('Ctrl + R'), findsNothing);
    });
  });

  group('chat_list_shortcuts_sheet_ru_test.dart', () {
    testWidgets('ru: labels are Russian', (t) async {
      await _pump(t, const Locale('ru'));
      expect(find.text('Присоединиться к комнате'), findsOneWidget);
      expect(find.text('Очистить поиск'), findsOneWidget);
      expect(find.text('Join room'), findsNothing);
      expect(find.text('Log out'), findsNothing);
    });
  });
}
