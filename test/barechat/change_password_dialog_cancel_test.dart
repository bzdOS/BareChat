// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// The change-password dialog must not use its TextEditingControllers after
// disposal while its exit animation runs (cancel and success paths).
import 'package:barechat/barechat/barechat_backend.dart';
import 'package:barechat/barechat/domain/matrix_backend.dart';
import 'package:barechat/barechat/ui/user_settings.dart';
import 'package:barechat/l10n/l10n.dart';
import 'package:barechat/l10n/l10n_en.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../mocks/mock_matrix_backend.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late MockMatrixBackend mock;

  setUp(() {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    mock = MockMatrixBackend();
    mock.fakeLogin('alice', 'https://example.org');
    when(() => mock.getOwnDisplayName()).thenAnswer((_) async => 'Alice');
    when(() => mock.getOwnAvatarUrl()).thenAnswer((_) async => '');
    when(
      () => mock.listCustomProfileFields(),
    ).thenAnswer((_) async => <Map<String, String>>[]);
    when(() => mock.changePassword(any(), any())).thenAnswer((_) async {});
    when(() => mock.deactivateAccountUiaInfo()).thenAnswer(
      (_) async => const DeactivateUiaInfo(
        session: 's',
        flows: [
          ['m.login.password'],
        ],
      ),
    );
    BareChatBackend.injectTestBackend(mock);
  });
  tearDown(BareChatBackend.resetBackend);

  Future<void> openSettings(WidgetTester tester) async {
    tester.view.physicalSize = const Size(800, 6000);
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
    for (var i = 0; i < 6; i++) {
      await tester.pump(const Duration(seconds: 1));
    }
  }

  Future<void> imeComposing(WidgetTester tester, Finder field) async {
    await tester.tap(field);
    await tester.pump();
    // An IME is mid-composition in the focused field (autocorrect, CJK, voice).
    // Losing focus clears the composing range through the controller, which is
    // what throws if the controller was already disposed.
    tester.testTextInput.updateEditingValue(
      const TextEditingValue(
        text: 'newpass123',
        selection: TextSelection.collapsed(offset: 10),
        composing: TextRange(start: 0, end: 10),
      ),
    );
    await tester.pump();
  }

  Future<void> openAndFill(WidgetTester tester) async {
    final en = L10nEn();
    await openSettings(tester);
    await tester.tap(find.text(en.changePassword));
    await tester.pump(const Duration(milliseconds: 500));
    await tester.tap(
      find.widgetWithText(TextField, en.userSettingsCurrentPassword),
    );
    await tester.pump();
    await tester.enterText(
      find.widgetWithText(TextField, en.userSettingsCurrentPassword),
      'oldpass',
    );
    await tester.enterText(
      find.widgetWithText(TextField, en.newPassword),
      'newpass123',
    );
    await tester.enterText(
      find.widgetWithText(TextField, en.loginConfirmNewPasswordLabel),
      'newpass123',
    );
    // Leave focus in a field, as a user who types and then cancels does.
    await imeComposing(
      tester,
      find.widgetWithText(TextField, en.loginConfirmNewPasswordLabel),
    );
  }

  testWidgets('cancel closes the dialog without a disposed-controller error', (
    tester,
  ) async {
    final en = L10nEn();
    await openAndFill(tester);
    await tester.tap(find.text(en.cancel));
    await tester.pumpAndSettle();
    expect(find.byType(AlertDialog), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('successful change closes the dialog without an error', (
    tester,
  ) async {
    final en = L10nEn();
    await openAndFill(tester);
    await tester.tap(find.widgetWithText(FilledButton, en.change));
    for (var i = 0; i < 10; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    verify(() => mock.changePassword('oldpass', 'newpass123')).called(1);
    expect(find.byType(AlertDialog), findsNothing);
    expect(tester.takeException(), isNull);
    await tester.pump(const Duration(seconds: 5));
  });

  testWidgets('delete-account password dialog cancel has no disposed error', (
    tester,
  ) async {
    final en = L10nEn();
    await openSettings(tester);
    await tester.tap(find.text(en.deleteAccount).first);
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(FilledButton, en.continueText));
    await tester.pumpAndSettle();
    await imeComposing(
      tester,
      find.widgetWithText(TextField, en.userSettingsCurrentPassword),
    );
    await tester.tap(find.text(en.cancel));
    await tester.pumpAndSettle();
    expect(find.byType(AlertDialog), findsNothing);
    expect(tester.takeException(), isNull);
  });
}
