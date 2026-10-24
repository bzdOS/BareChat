// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
import 'package:barechat/barechat/ui/media_library.dart';
import 'package:barechat/l10n/l10n.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  // covers: REQ-MEDIA-029
  group('BCMediaLibrary (REQ-MEDIA-029)', () {
    testWidgets('never crashes when the backend is unavailable/not '
        'initialized — shows a graceful empty/error state instead', (
      tester,
    ) async {
      // BareChatBackend() here is the real app-wide singleton, which no
      // other test in this run has necessarily initialized — this
      // deliberately exercises the screen against whatever state that
      // singleton happens to be in (uninitialized in a fresh test
      // process), the same way the screen behaves on a device before
      // login/sync has completed.
      await tester.pumpWidget(
        MaterialApp(
          localizationsDelegates: L10n.localizationsDelegates,
          supportedLocales: L10n.supportedLocales,
          home: const BCMediaLibrary(roomId: '!doesnotexist:localhost'),
        ),
      );

      // Let the async _loadInitial() pagination attempts resolve.
      await tester.pumpAndSettle(const Duration(seconds: 2));

      expect(find.byType(BCMediaLibrary), findsOneWidget);
      expect(tester.takeException(), isNull);
      // Either the friendly empty state or the friendly error message —
      // both are acceptable outcomes of "couldn't fetch anything", the
      // only wrong outcome is a stuck spinner or a crash.
      expect(find.byType(CircularProgressIndicator), findsNothing);
    });

    testWidgets('shows an AppBar titled Media', (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          localizationsDelegates: L10n.localizationsDelegates,
          supportedLocales: L10n.supportedLocales,
          home: const BCMediaLibrary(roomId: '!doesnotexist:localhost'),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('Media'), findsOneWidget);
    });

    // REQ-PLAT-033 (tablet layout follow-up sweep): the media grid/empty
    // state had no dedicated check at tablet-class widths, including a
    // short-and-wide landscape shape a real tablet in landscape often uses.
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
              MaterialApp(
                localizationsDelegates: L10n.localizationsDelegates,
                supportedLocales: L10n.supportedLocales,
                home: const BCMediaLibrary(roomId: '!doesnotexist:localhost'),
              ),
            );
            await tester.pumpAndSettle(const Duration(seconds: 2));

            expect(find.byType(BCMediaLibrary), findsOneWidget);
            expect(tester.takeException(), isNull);
          },
        );
      }
    });
  });
}
