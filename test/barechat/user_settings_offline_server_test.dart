// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// Settings must open at once with the homeserver unreachable: the local rows
// render and tap, the server-backed profile part loads in the background and
// ends in an honest "could not load / did not answer" state.
import 'dart:async';

import 'package:barechat/barechat/barechat_backend.dart';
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

  Future<void> pump(WidgetTester tester, {bool settle = false}) async {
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
    await tester.pump();
    await tester.pump(const Duration(seconds: 2));
    if (settle) {
      // Instant answers still need a few event-loop turns (deferred l10n
      // load) before an ungated page shows; give BOTH trees the same settle
      // so this group measures the dialog, not the first-frame race.
      for (var i = 0; i < 5; i++) {
        await tester.pump(const Duration(seconds: 1));
      }
    }
  }

  void expectLocalContent(WidgetTester tester) {
    final en = L10nEn();
    expect(find.text(en.userSettingsDisplayNameLabel), findsWidgets);
    expect(find.text(en.changePassword), findsOneWidget);
    expect(find.text(en.logout), findsOneWidget);
  }

  for (final mode in ['never answers', 'connection error after 8 s']) {
    group('server $mode', () {
      setUp(() {
        SharedPreferences.setMockInitialValues(<String, Object>{});
        mock = MockMatrixBackend();
        mock.fakeLogin('alice', 'https://example.org');
        Future<T> bad<T>() => mode == 'never answers'
            ? Completer<T>().future
            // A connection error that arrives late, as a real unreachable
            // host does (connect timeout), not instantly.
            : Future<T>.delayed(
                const Duration(seconds: 8),
                () => throw Exception('SocketException: unreachable'),
              );
        when(() => mock.getOwnDisplayName()).thenAnswer((_) => bad<String>());
        when(() => mock.getOwnAvatarUrl()).thenAnswer((_) => bad<String>());
        when(
          () => mock.listCustomProfileFields(),
        ).thenAnswer((_) => bad<List<Map<String, String>>>());
        BareChatBackend.injectTestBackend(mock);
      });
      tearDown(BareChatBackend.resetBackend);

      testWidgets('local content renders within 2 s and is tappable', (
        tester,
      ) async {
        await pump(tester);
        expectLocalContent(tester);
        await tester.tap(find.text(L10nEn().changePassword));
        await tester.pump(const Duration(milliseconds: 500));
        expect(find.byType(AlertDialog), findsOneWidget);
        // Drain the pending timeouts so no timer outlives the test.
        await tester.pump(const Duration(seconds: 60));
      });

      testWidgets('server part ends in an unavailable state', (tester) async {
        await pump(tester);
        await tester.pump(const Duration(seconds: 40));
        await tester.pump(const Duration(milliseconds: 100));
        expectLocalContent(tester);
        expect(find.byType(CircularProgressIndicator), findsNothing);
        expect(
          find.text(
            mode == 'never answers'
                ? L10nEn().userSettingsDisplayNameFetchTimedOut
                : L10nEn().userSettingsDisplayNameFetchFailed,
          ),
          findsOneWidget,
        );
      });
    });
  }

  group('change password with a server that never answers', () {
    setUp(() {
      SharedPreferences.setMockInitialValues(<String, Object>{});
      mock = MockMatrixBackend();
      mock.fakeLogin('alice', 'https://example.org');
      when(() => mock.getOwnDisplayName()).thenAnswer((_) async => 'Alice');
      when(() => mock.getOwnAvatarUrl()).thenAnswer((_) async => '');
      when(
        () => mock.listCustomProfileFields(),
      ).thenAnswer((_) async => <Map<String, String>>[]);
      when(
        () => mock.changePassword(any(), any()),
      ).thenAnswer((_) => Completer<void>().future);
      BareChatBackend.injectTestBackend(mock);
    });
    tearDown(BareChatBackend.resetBackend);

    testWidgets('dialog stays responsive and ends with an error line', (
      tester,
    ) async {
      final en = L10nEn();
      await pump(tester, settle: true);
      await tester.tap(find.text(en.changePassword));
      await tester.pump(const Duration(milliseconds: 500));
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
      await tester.tap(find.descendant(of: find.byType(AlertDialog), matching: find.text(en.change)));
      await tester.pump(const Duration(seconds: 1));
      // Pending: the dialog is still up and Cancel still works.
      expect(find.byType(AlertDialog), findsOneWidget);
      await tester.pump(const Duration(seconds: 40));
      expect(
        find.textContaining(en.userSettingsFailed('').trim().split(':').first),
        findsWidgets,
        reason: 'the unbounded wait must end in a visible error line',
      );
      expect(find.byType(CircularProgressIndicator), findsNothing);
      // Cancel is enabled again, i.e. the dialog is not stuck in "saving".
      final cancel = tester.widget<TextButton>(
        find.widgetWithText(TextButton, en.cancel),
      );
      expect(cancel.onPressed, isNotNull);
    });
  });
}
