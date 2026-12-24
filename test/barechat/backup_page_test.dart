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
import 'package:barechat/barechat/ui/generated/keys.g.dart';
import 'package:barechat/l10n/l10n.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/test/test_flutter_secure_storage_platform.dart';
import 'package:flutter_secure_storage_platform_interface/flutter_secure_storage_platform_interface.dart';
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
    group('REQ-E2EE-011: the recovery key is never read back', () {
      const newKey = 'AbCdEfGhIjKlMnOpQrSt';
      late MockMatrixBackend mock;
      // Captured rather than read back via Clipboard.getData: in this
      // sandbox (no display server) that read never returns.
      final clipboardWrites = <String>[];

      setUp(() {
        mock = MockMatrixBackend();
        when(
          () => mock.backupState(),
        ).thenAnswer((_) async => '{"enabled": true}');
        when(() => mock.checkRecoveryKey(any())).thenAnswer(
          (i) async => {
            'state': i.positionalArguments.first == 'saved key'
                ? 'valid'
                : 'wrong_key',
          },
        );
        when(() => mock.newRecoveryKey()).thenAnswer(
          (_) async => {'state': 'created', 'recovery_key': newKey},
        );
        BareChatBackend.injectTestBackend(mock);
        FlutterSecureStoragePlatform.instance =
            TestFlutterSecureStoragePlatform(<String, String>{});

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

      Future<void> open(WidgetTester tester) async {
        tester.view.physicalSize = const Size(1200, 12000);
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
      }

      Future<void> tapId(WidgetTester tester, String id) async {
        await tester.tap(find.bySemanticsIdentifier(id));
        await tester.pumpAndSettle();
      }

      Future<String?> check(WidgetTester tester, String typed) async {
        await tapId(tester, BackupIds.backupCheckKey);
        await tester.enterText(find.byKey(BackupKeys.backupCheckInput), typed);
        await tapId(tester, BackupIds.backupCheckConfirm);
        return tester
            .widget<Text>(find.byKey(BackupKeys.backupCheckResult))
            .data;
      }

      testWidgets('an unsaved key can be shown and copied, the same one, '
          'until the user says it is saved', (tester) async {
        await BareChatBackend().keepRecoveryKey('saved key');
        await open(tester);
        for (var i = 0; i < 2; i++) {
          await tapId(tester, BackupIds.backupCopyKey);
        }
        await tapId(tester, BackupIds.backupShowKey);
        await tapId(tester, DialogIds.secretCopy);
        expect(clipboardWrites, ['saved key', 'saved key', 'saved key']);
        verifyNever(() => mock.newRecoveryKey());

        await tapId(tester, BackupIds.backupKeySaved);
        await tapId(tester, DialogIds.cancel);
        expect(await BareChatBackend().unsavedRecoveryKey(), 'saved key');
        await tapId(tester, BackupIds.backupKeySaved);
        await tapId(tester, DialogIds.confirm);
        expect(await BareChatBackend().unsavedRecoveryKey(), isNull);
        expect(
          find.bySemanticsIdentifier(BackupIds.backupShowKey),
          findsNothing,
        );
        expect(
          find.bySemanticsIdentifier(BackupIds.backupKeyNote),
          findsOneWidget,
        );
      });

      testWidgets('a kept key another device has replaced is dropped, not '
          'offered', (tester) async {
        await BareChatBackend().keepRecoveryKey('stale key');
        await open(tester);
        await tapId(tester, BackupIds.backupCopyKey);
        expect(clipboardWrites, isEmpty);
        expect(await BareChatBackend().unsavedRecoveryKey(), isNull);
        expect(
          find.bySemanticsIdentifier(BackupIds.backupCopyKey),
          findsNothing,
        );
      });

      testWidgets('with no key held here (an earlier version, or already '
          'saved) there is nothing to show and nothing is asked of the core', (tester) async {
        await open(tester);
        expect(
          find.bySemanticsIdentifier(BackupIds.backupKeyNote),
          findsOneWidget,
        );
        expect(
          find.bySemanticsIdentifier(BackupIds.backupShowKey),
          findsNothing,
        );
        expect(
          find.bySemanticsIdentifier(BackupIds.backupCopyKey),
          findsNothing,
        );
        verifyNever(() => mock.newRecoveryKey());
        verifyNever(() => mock.checkRecoveryKey(any()));
      });

      testWidgets('checking says yes or no and creates nothing', (
        tester,
      ) async {
        await open(tester);
        final l10n = L10n.of(tester.element(find.byType(BCBackupPage)));
        expect(await check(tester, ' saved key '), l10n.backupCheckKeyValid);
        verify(() => mock.checkRecoveryKey('saved key')).called(1);
        ScaffoldMessenger.of(
          tester.element(find.byType(BCBackupPage)),
        ).removeCurrentSnackBar();
        await tester.pumpAndSettle();
        expect(await check(tester, 'other key'), l10n.backupCheckKeyWrong);
        verifyNever(() => mock.newRecoveryKey());
      });

      testWidgets('cancelling a check or a new key changes nothing', (
        tester,
      ) async {
        await open(tester);
        await tapId(tester, BackupIds.backupCheckKey);
        await tapId(tester, DialogIds.cancel);
        await tapId(tester, BackupIds.backupNewKey);
        await tapId(tester, DialogIds.cancel);
        verifyNever(() => mock.checkRecoveryKey(any()));
        verifyNever(() => mock.newRecoveryKey());
      });

      testWidgets('a new key is made only after the warning and copied from '
          'the dialog that shows it', (tester) async {
        await open(tester);
        await tapId(tester, BackupIds.backupNewKey);
        verifyNever(() => mock.newRecoveryKey());
        await tapId(tester, DialogIds.confirm);
        verify(() => mock.newRecoveryKey()).called(1);
        await tapId(tester, DialogIds.secretCopy);
        expect(clipboardWrites, [newKey]);
        expect(await BareChatBackend().unsavedRecoveryKey(), newKey);
      });

      testWidgets('a device without the secrets is told so and shows no key', (
        tester,
      ) async {
        when(
          () => mock.newRecoveryKey(),
        ).thenAnswer((_) async => {'state': 'needs_recovery_key'});
        await open(tester);
        await tapId(tester, BackupIds.backupNewKey);
        await tapId(tester, DialogIds.confirm);
        expect(
          find.bySemanticsIdentifier(DialogIds.recoveryClose),
          findsNothing,
        );
      });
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
