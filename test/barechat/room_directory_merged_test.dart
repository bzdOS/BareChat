// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

import '../mocks/mock_matrix_backend.dart';
import 'package:barechat/barechat/barechat_backend.dart';
import 'package:barechat/barechat/domain/matrix_backend.dart';
import 'package:barechat/barechat/ui/room_directory.dart';
import 'package:barechat/l10n/l10n.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

/// A backend whose directory answers with [status], so the error copy is
/// checked without any HTTP: the request is the core's now.
class _DirectoryBackend extends MockMatrixBackend implements PublicRoomsSource {
  _DirectoryBackend(this.status);
  final int status;

  @override
  Future<Map<String, dynamic>> publicRooms({
    String? server,
    String? since,
    String? searchTerm,
    int limit = 50,
  }) async => {'error': 'directory failed', 'status': status};
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('room_directory_error_text_test.dart', () {
    // The public rooms page must show a localized, human message when the
    // directory request fails, never a raw "Exception: ..." string.

    Future<void> _pumpWithStatus(WidgetTester tester, int status) async {
      BareChatBackend.injectTestBackend(_DirectoryBackend(status));
      addTearDown(BareChatBackend.resetBackend);
      await tester.pumpWidget(
        const MaterialApp(
          localizationsDelegates: L10n.localizationsDelegates,
          supportedLocales: L10n.supportedLocales,
          locale: Locale('en'),
          home: BCRoomDirectory(),
        ),
      );
      await tester.pumpAndSettle();
    }

    testWidgets('404 says the server has no public room directory', (t) async {
      await _pumpWithStatus(t, 404);
      expect(
        find.text('This server does not offer a public room directory.'),
        findsOneWidget,
      );
      expect(find.textContaining('Exception'), findsNothing);
      expect(find.textContaining('Directory error'), findsNothing);
    });

    testWidgets('500 shows the status code, no Exception prefix', (t) async {
      await _pumpWithStatus(t, 500);
      expect(find.text('The server replied with error 500'), findsOneWidget);
      expect(find.textContaining('Exception'), findsNothing);
    });
  });

  group('room_directory_tablet_width_test.dart', () {
    // REQ-PLAT-048 (tablet listing/coverage follow-up to REQ-PLAT-033/048): the
    // public-room directory had never been checked at tablet-class widths for
    // clipping/overlap. BCRoomDirectory's own `_load()` wraps its real HTTP call
    // (`_backend.getAccessToken()`, then `http.post(...)`) entirely inside a
    // try/catch that sets `_error` on failure, so — matching the same "no live
    // session yet" convention test/barechat/backup_page_test.dart's own
    // REQ-PLAT-033 tablet-width group already established for BCBackupPage —
    // this pumps the real widget directly against the app-wide singleton
    // BareChatBackend(), uninitialized in a fresh test process. `getAccessToken()`
    // throws (a null-check on the not-yet-constructed native backend) before ever
    // reaching the network, so no real HTTP call happens; `_load()`'s own catch
    // renders the error state instead of crashing. No DI seam was needed here —
    // unlike devices_page.dart/space_browser.dart (see their own tablet-width
    // test files), BCRoomDirectory never reads BareChatBackend() state outside a
    // try/catch, so its own established resilience already covers this.
    group('BCRoomDirectory', () {
      testWidgets(
        'never crashes when the backend is unavailable/not initialized',
        (tester) async {
          await tester.pumpWidget(
            const MaterialApp(
              localizationsDelegates: L10n.localizationsDelegates,
              supportedLocales: L10n.supportedLocales,
              home: BCRoomDirectory(),
            ),
          );
          await tester.pumpAndSettle();

          expect(find.byType(BCRoomDirectory), findsOneWidget);
          expect(tester.takeException(), isNull);
        },
      );

      // covers: REQ-PLAT-048
      group('REQ-PLAT-048: tablet-width layout', () {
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
                  home: BCRoomDirectory(),
                ),
              );
              await tester.pumpAndSettle();

              expect(find.byType(BCRoomDirectory), findsOneWidget);
              expect(tester.takeException(), isNull);
            },
          );
        }
      });
    });
  });
}
