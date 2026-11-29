// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

import 'package:barechat/barechat/ui/utils.dart';
import 'package:barechat/barechat/ui/widgets/bc_avatar.dart';
import 'package:barechat/l10n/l10n.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets('avatar of a Cyrillic display name shows its Cyrillic initial', (
    tester,
  ) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: BCAvatar(
            radius: 8,
            name: avatarInitialName('Илья Воронов', '@ilya:example.org'),
          ),
        ),
      ),
    );
    expect(find.text('И'), findsOneWidget);
    expect(find.text('I'), findsNothing);
    expect(BCAvatar.initialOf('😀 fun'), '😀');
    expect(BCAvatar.initialOf(''), '?');
    expect(BCAvatar.initialOf(null), '?');
  });

  testWidgets('smallest list avatar letter is at least the minimum size', (
    tester,
  ) async {
    await tester.pumpWidget(
      const MaterialApp(
        home: Scaffold(body: BCAvatar(radius: 8, name: 'Илья')),
      ),
    );
    final text = tester.widget<Text>(find.text('И'));
    expect(text.style!.fontSize, greaterThanOrEqualTo(10));
    expect(BCAvatar.letterFontSize(48), closeTo(40.8, 0.01));
  });

  testWidgets('ru strings are neutral and read naturally for one account', (
    tester,
  ) async {
    late L10n l10n;
    await tester.pumpWidget(
      MaterialApp(
        locale: const Locale('ru'),
        localizationsDelegates: L10n.localizationsDelegates,
        supportedLocales: L10n.supportedLocales,
        home: Builder(
          builder: (c) {
            l10n = L10n.of(c);
            return const SizedBox();
          },
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.pumpWidget(
      MaterialApp(
        locale: const Locale('ru'),
        localizationsDelegates: L10n.localizationsDelegates,
        supportedLocales: L10n.supportedLocales,
        home: Builder(
          builder: (c) {
            l10n = L10n.of(c);
            return const SizedBox();
          },
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(
      l10n.userSettingsChangeYourMatrixPassword,
      isNot(contains('Matrix')),
    );
    expect(
      l10n.userSettingsChangeYourMatrixPassword,
      'Изменить пароль аккаунта',
    );
    expect(l10n.userSettingsSwitchBetweenAccounts(1), isNot(contains('1')));
    expect(l10n.userSettingsSwitchBetweenAccounts(1), isNot(contains('вашим')));
    expect(l10n.userSettingsSwitchBetweenAccounts(3), contains('3'));
  });
}
