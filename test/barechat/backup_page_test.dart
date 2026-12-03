// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// Widget tests for BCBackupPage (backup_page.dart) — chat backup (SSSS)
// status/enable/recovery-key management — previously had zero dedicated
// widget-test coverage of its own.
//
// BareChatBackend() here is the real app-wide singleton, uninitialized in a
// fresh test process — backend.backupState() then throws (a null-check on
// the not-yet-constructed native backend), which _load() already catches
// (see backup_page.dart's `try { _status = await _backend.backupState(); }
// catch (_) {}`), so this exercises the same "no live session yet" state a
// real device shows before first login, the same approach
// test/barechat/media_library_test.dart already documents for its own
// backend-dependent screen.
//
// REQ-PLAT-033 (tablet layout follow-up sweep): this screen had never been
// checked at tablet-class widths for clipping/overlap.
import 'package:barechat/barechat/barechat_backend.dart';
import 'package:barechat/barechat/ui/backup_page.dart';
import 'package:barechat/l10n/l10n.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';

import '../mocks/mock_matrix_backend.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('BCBackupPage', () {
    testWidgets(
      'never crashes when the backend is unavailable/not initialized',
      (tester) async {
        await tester.pumpWidget(
          const MaterialApp(
            localizationsDelegates: L10n.localizationsDelegates,
            supportedLocales: L10n.supportedLocales,
            home: BCBackupPage(),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.byType(BCBackupPage), findsOneWidget);
        expect(tester.takeException(), isNull);
      },
    );

    // covers: REQ-PLAT-033
    group('REQ-PLAT-033: tablet-width layout', () {
      for (final size in const [Size(768, 1024), Size(1024, 600)]) {
        testWidgets(
          'renders with no overflow at ${size.width.toInt()}x${size.height.toInt()}',
          (tester) async {
            tester.view.physicalSize = size;
            tester.view.devicePixelRatio = 1.0;
            addTearDown(tester.view.resetPhysicalSize);
            addTearDown(tester.view.resetDevicePixelRatio);

            await tester.pumpWidget(
              const MaterialApp(
                localizationsDelegates: L10n.localizationsDelegates,
                supportedLocales: L10n.supportedLocales,
                home: BCBackupPage(),
              ),
            );
            await tester.pumpAndSettle();

            expect(find.byType(BCBackupPage), findsOneWidget);
            expect(tester.takeException(), isNull);
          },
        );
      }
    });

    // covers: REQ-E2EE-011
    group('REQ-E2EE-011: recovery key display and clipboard handling', () {
      // 20 chars: mask keeps the first/last 4, dots the middle 12 —
      // BareChatBackend.injectTestBackend (a real @visibleForTesting seam,
      // barechat_backend.dart) lets a mock MatrixBackend answer
      // backupState()/getRecoveryKey() so this reaches the real dialog
      // without a live session.
      const testKey = 'AbCdEfGhIjKlMnOpQrSt';
      const maskedKey = 'AbCd••••••••••••QrSt';
      late MockMatrixBackend mock;
      // Captured rather than read back via Clipboard.getData: in this
      // sandbox (no display server) that read never returns, hanging the
      // test until its timeout — same gotcha and same fix
      // revealable_secret_test.dart already documents for its own copy
      // button.
      final clipboardWrites = <String>[];

      setUp(() {
        mock = MockMatrixBackend();
        when(
          () => mock.backupState(),
        ).thenAnswer((_) async => '{"enabled": true}');
        when(() => mock.getRecoveryKey()).thenAnswer((_) async => testKey);
        BareChatBackend.injectTestBackend(mock);

        clipboardWrites.clear();
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(SystemChannels.platform, (call) async {
              if (call.method == 'Clipboard.setData') {
                clipboardWrites.add((call.arguments as Map)['text'] as String);
              }
              return null;
            });
      });

      tearDown(() {
        BareChatBackend.resetBackend();
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(SystemChannels.platform, null);
      });

      testWidgets(
        'the recovery key dialog shows it masked by default, not as raw plaintext',
        (tester) async {
          await tester.pumpWidget(
            const MaterialApp(
              localizationsDelegates: L10n.localizationsDelegates,
              supportedLocales: L10n.supportedLocales,
              home: BCBackupPage(),
            ),
          );
          await tester.pumpAndSettle();

          await tester.dragUntilVisible(
            find.text('Show recovery key'),
            find.byType(ListView),
            const Offset(0, -200),
          );
          await tester.ensureVisible(find.text('Show recovery key'));
          await tester.pumpAndSettle();
          await tester.tap(find.text('Show recovery key'));
          await tester.pumpAndSettle();

          expect(find.text(maskedKey), findsOneWidget);
          expect(find.text(testKey), findsNothing);
        },
      );

      testWidgets(
        '"Reveal full key" shows the raw key; toggling back re-masks it',
        (tester) async {
          await tester.pumpWidget(
            const MaterialApp(
              localizationsDelegates: L10n.localizationsDelegates,
              supportedLocales: L10n.supportedLocales,
              home: BCBackupPage(),
            ),
          );
          await tester.pumpAndSettle();
          await tester.dragUntilVisible(
            find.text('Show recovery key'),
            find.byType(ListView),
            const Offset(0, -200),
          );
          await tester.ensureVisible(find.text('Show recovery key'));
          await tester.pumpAndSettle();
          await tester.tap(find.text('Show recovery key'));
          await tester.pumpAndSettle();

          await tester.tap(find.text('Reveal full key'));
          await tester.pumpAndSettle();
          expect(find.text(testKey), findsOneWidget);
          expect(find.text(maskedKey), findsNothing);

          await tester.tap(find.text('Hide key'));
          await tester.pumpAndSettle();
          expect(find.text(testKey), findsNothing);
          expect(find.text(maskedKey), findsOneWidget);
        },
      );

      testWidgets(
        'tapping "Copy" on the recovery key dialog puts the raw key on the clipboard',
        (tester) async {
          await tester.pumpWidget(
            const MaterialApp(
              localizationsDelegates: L10n.localizationsDelegates,
              supportedLocales: L10n.supportedLocales,
              home: BCBackupPage(),
            ),
          );
          await tester.pumpAndSettle();
          await tester.dragUntilVisible(
            find.text('Show recovery key'),
            find.byType(ListView),
            const Offset(0, -200),
          );
          await tester.ensureVisible(find.text('Show recovery key'));
          await tester.pumpAndSettle();
          await tester.tap(find.text('Show recovery key'));
          await tester.pumpAndSettle();

          await tester.tap(find.text('Copy'));
          await tester.pumpAndSettle();

          expect(clipboardWrites, [testKey]);
        },
      );
    });

    // A failed backupState() fetch used to be swallowed by a bare
    // `catch (_) {}`, leaving `_status` null — which every null-safe read
    // below (`_status?['enabled'] == true`) then renders exactly like a
    // *confirmed* disabled backup (red icon, "Backup is OFF"). That is a
    // fact the app never actually verified. This asserts the page instead
    // shows a distinct "couldn't check" banner and never claims backup is
    // off on a fetch failure it never confirmed.
    group('a failed status fetch reads as unknown, never as confirmed-off', () {
      late MockMatrixBackend mock;

      setUp(() {
        mock = MockMatrixBackend();
        when(
          () => mock.backupState(),
        ).thenThrow(Exception('network unreachable'));
        BareChatBackend.injectTestBackend(mock);
      });

      tearDown(() => BareChatBackend.resetBackend());

      testWidgets(
        'shows the "couldn\'t confirm status" banner, not "Backup is OFF"',
        (tester) async {
          await tester.pumpWidget(
            const MaterialApp(
              localizationsDelegates: L10n.localizationsDelegates,
              supportedLocales: L10n.supportedLocales,
              home: BCBackupPage(),
            ),
          );
          await tester.pumpAndSettle();

          expect(
            find.textContaining("Couldn't confirm your backup status"),
            findsOneWidget,
          );
          expect(find.text('Backup is OFF'), findsNothing);
        },
      );

      testWidgets(
        'tapping refresh reports the failure instead of claiming "Status refreshed"',
        (tester) async {
          await tester.pumpWidget(
            const MaterialApp(
              localizationsDelegates: L10n.localizationsDelegates,
              supportedLocales: L10n.supportedLocales,
              home: BCBackupPage(),
            ),
          );
          await tester.pumpAndSettle();

          await tester.tap(find.byTooltip('Refresh status'));
          await tester.pumpAndSettle();

          expect(
            find.textContaining("Couldn't check backup status"),
            findsOneWidget,
          );
          expect(find.text('Status refreshed'), findsNothing);
        },
      );
    });
  });
}
