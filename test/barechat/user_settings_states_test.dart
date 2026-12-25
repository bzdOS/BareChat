// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// The settings screen shows its state: a labelled progress row while the
// profile loads, a server-unavailable notice when the homeserver does not
// answer, and a separate sign-out/delete group.
// ignore_for_file: unnecessary_lambdas

import 'dart:async';

import 'package:barechat/barechat/barechat_backend.dart';
import 'package:barechat/barechat/ui/user_settings.dart';
import 'package:barechat/l10n/l10n.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../mocks/mock_matrix_backend.dart';
import 'package:barechat/barechat/ui/widgets/bc_icon.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  Future<void> pump(WidgetTester tester, {required bool answers}) async {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    final mock = MockMatrixBackend();
    mock.fakeLogin('alice', 'https://example.org');
    if (answers) {
      when(() => mock.getOwnDisplayName()).thenAnswer((_) async => 'Alice');
      when(() => mock.getOwnAvatarUrl()).thenAnswer((_) async => '');
      when(
        () => mock.listCustomProfileFields(),
      ).thenAnswer((_) async => <Map<String, String>>[]);
    } else {
      when(
        () => mock.getOwnDisplayName(),
      ).thenAnswer((_) => Completer<String>().future);
      when(
        () => mock.getOwnAvatarUrl(),
      ).thenAnswer((_) => Completer<String>().future);
      when(
        () => mock.listCustomProfileFields(),
      ).thenAnswer((_) => Completer<List<Map<String, String>>>().future);
    }
    BareChatBackend.injectTestBackend(mock);
    addTearDown(BareChatBackend.resetBackend);
    tester.view.physicalSize = const Size(390, 4000);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(
      const MaterialApp(
        localizationsDelegates: L10n.localizationsDelegates,
        supportedLocales: L10n.supportedLocales,
        home: BCUserSettings(),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(seconds: 2));
  }

  Future<void> drain(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 60));
  }

  testWidgets('loading: a labelled progress row, no "set a name" prompt', (
    tester,
  ) async {
    await pump(tester, answers: false);
    expect(find.text('Loading your profile…'), findsOneWidget);
    expect(find.byType(CircularProgressIndicator), findsWidgets);
    expect(find.text('Set a display name'), findsNothing);
    expect(find.textContaining('Server unavailable'), findsNothing);
    await drain(tester);
  });

  testWidgets('server unavailable: notice, no loading row, no false '
      '"homeserver does not support" claim', (tester) async {
    await pump(tester, answers: false);
    await tester.pump(const Duration(seconds: 40));
    await tester.pump(const Duration(milliseconds: 100));
    expect(find.textContaining('Server unavailable'), findsOneWidget);
    expect(find.text('Loading your profile…'), findsNothing);
    expect(
      find.textContaining('did not answer, so custom fields'),
      findsOneWidget,
    );
    expect(find.textContaining('MSC4133'), findsNothing);
    await drain(tester);
  });

  testWidgets('offline: the name field is disabled and neutral, Save is off, '
      'Retry reloads', (tester) async {
    await pump(tester, answers: false);
    await tester.pump(const Duration(seconds: 40));
    await tester.pump(const Duration(milliseconds: 100));
    final field = tester.widget<TextField>(find.byType(TextField).first);
    expect(field.enabled, isFalse);
    expect(field.decoration!.errorText, isNull);
    expect(field.decoration!.error, isNull);
    final icon = field.decoration!.prefixIcon as BCIcon?;
    expect(
      icon?.color,
      isNot(
        Theme.of(
          tester.element(find.byType(TextField).first),
        ).colorScheme.error,
      ),
    );
    expect(
      tester
          .widget<FilledButton>(find.widgetWithText(FilledButton, 'Save'))
          .onPressed,
      isNull,
    );
    expect(find.text('Display name'), findsOneWidget);
    expect(find.widgetWithText(TextButton, 'Retry'), findsOneWidget);
    await tester.tap(find.widgetWithText(TextButton, 'Retry'));
    await tester.pump();
    expect(find.text('Loading your profile…'), findsOneWidget);
    expect(find.textContaining('Server unavailable'), findsNothing);
    await tester.pump(const Duration(seconds: 40));
    await drain(tester);
  });

  testWidgets('normal: the name field is enabled and Save is live', (
    tester,
  ) async {
    await pump(tester, answers: true);
    await tester.pump(const Duration(seconds: 1));
    final field = tester.widget<TextField>(find.byType(TextField).first);
    expect(field.enabled, isTrue);
    await tester.enterText(find.byType(TextField).first, 'Alice B');
    await tester.pump();
    expect(
      tester
          .widget<FilledButton>(find.widgetWithText(FilledButton, 'Save'))
          .onPressed,
      isNotNull,
    );
    expect(find.widgetWithText(TextButton, 'Retry'), findsNothing);
    await drain(tester);
  });

  testWidgets('normal: no loading row, no notice', (tester) async {
    await pump(tester, answers: true);
    await tester.pump(const Duration(seconds: 1));
    expect(find.text('Loading your profile…'), findsNothing);
    expect(find.textContaining('Server unavailable'), findsNothing);
    await drain(tester);
  });

  testWidgets('logout and delete sit in their own group below Export', (
    tester,
  ) async {
    await pump(tester, answers: true);
    await tester.pump(const Duration(seconds: 1));
    final danger = tester.getTopLeft(find.text('Sign out and delete')).dy;
    expect(
      danger,
      greaterThan(tester.getTopLeft(find.text('Export session')).dy),
    );
    expect(tester.getTopLeft(find.text('Logout')).dy, greaterThan(danger));
    expect(
      tester.getTopLeft(find.text('Delete account')).dy,
      greaterThan(danger),
    );
    await drain(tester);
  });
}
