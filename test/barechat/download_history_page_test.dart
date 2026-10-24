// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// Widget tests for BCDownloadHistory (download_history_page.dart) — the UI
// screen listing saved files. test/barechat/download_history_test.dart
// already covers the underlying DownloadHistory data layer thoroughly, but
// never pumps this actual widget.
//
// REQ-PLAT-033 (tablet layout follow-up sweep): the per-entry ListTile
// (icon + filename + date/path subtitle + open/remove action row) had never
// been checked at tablet-class widths for clipping/overlap, including with
// a long filename/path that stresses its title/subtitle `overflow`
// guards.
import 'package:barechat/barechat/features/download_history.dart';
import 'package:barechat/barechat/ui/download_history_page.dart';
import 'package:barechat/l10n/l10n.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  group('BCDownloadHistory', () {
    testWidgets('shows the empty state when there is no history', (
      tester,
    ) async {
      await tester.pumpWidget(
        const MaterialApp(
          localizationsDelegates: L10n.localizationsDelegates,
          supportedLocales: L10n.supportedLocales,
          home: BCDownloadHistory(),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('Downloads'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('lists a saved entry', (tester) async {
      await DownloadHistory.record(
        '/downloads/a-genuinely-long-filename-example.jpg',
        'a-genuinely-long-filename-example.jpg',
        'image/jpeg',
      );

      await tester.pumpWidget(
        const MaterialApp(
          localizationsDelegates: L10n.localizationsDelegates,
          supportedLocales: L10n.supportedLocales,
          home: BCDownloadHistory(),
        ),
      );
      await tester.pumpAndSettle();

      // The filename legitimately appears twice — once as the ListTile's
      // own title, and again inside the subtitle's date+path line — so
      // this only checks it was rendered at all, not exactly once.
      expect(
        find.textContaining('a-genuinely-long-filename-example.jpg'),
        findsWidgets,
      );
      expect(tester.takeException(), isNull);
    });

    // covers: REQ-PLAT-033
    group('REQ-PLAT-033: tablet-width layout', () {
      for (final size in const [Size(768, 1024), Size(1024, 600)]) {
        testWidgets('a long filename/path entry renders with no overflow at '
            '${size.width.toInt()}x${size.height.toInt()}', (tester) async {
          tester.view.physicalSize = size;
          tester.view.devicePixelRatio = 1.0;
          addTearDown(tester.view.resetPhysicalSize);
          addTearDown(tester.view.resetDevicePixelRatio);

          await DownloadHistory.record(
            '/downloads/some/genuinely/deeply/nested/path/that/keeps/going/a-genuinely-extremely-long-filename-example.jpg',
            'a-genuinely-extremely-long-filename-example.jpg',
            'image/jpeg',
          );

          await tester.pumpWidget(
            const MaterialApp(
              localizationsDelegates: L10n.localizationsDelegates,
              supportedLocales: L10n.supportedLocales,
              home: BCDownloadHistory(),
            ),
          );
          await tester.pumpAndSettle();

          expect(find.byType(BCDownloadHistory), findsOneWidget);
          expect(tester.takeException(), isNull);
        });
      }
    });
  });
}
