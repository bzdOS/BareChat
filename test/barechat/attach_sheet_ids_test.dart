// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
// Every entry of the attach sheet and of the recent-files picker carries a
// schema key and semantics id, so scenario drivers tap them by id, not OCR.
import 'package:barechat/barechat/features/sent_file_history.dart';
import 'package:barechat/barechat/ui/widgets/media_sheet.dart';
import 'package:barechat/barechat/ui/widgets/recent_files_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/finders.g.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() => SharedPreferences.setMockInitialValues({}));

  Object? popped;

  Future<void> openSheet(WidgetTester tester, WidgetBuilder sheet) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (context) => ElevatedButton(
              onPressed: () async {
                popped = null;
                popped = await showModalBottomSheet<Object?>(
                  context: context,
                  builder: sheet,
                );
              },
              child: const Text('open'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
  }

  testWidgets(
    'each attach sheet entry is found by key and fires its callback',
    (tester) async {
      final fired = <String>[];
      final entries = <String, Finder>{
        'camera': ChatFinders.attachSheetCameraByKey,
        'photos': ChatFinders.attachSheetPhotosByKey,
        'files': ChatFinders.attachSheetFilesByKey,
        'location': ChatFinders.attachSheetLocationByKey,
        'live-location': ChatFinders.attachSheetLiveLocationByKey,
        'gif': ChatFinders.attachSheetGifByKey,
      };
      for (final e in entries.entries) {
        fired.clear();
        await openSheet(
          tester,
          (_) => BCMediaSheet(
            onCamera: () => fired.add('camera'),
            onMedia: () => fired.add('photos'),
            onFile: () => fired.add('files'),
            onLocation: () => fired.add('location'),
            onLiveLocation: () => fired.add('live-location'),
            onGif: () => fired.add('gif'),
          ),
        );
        expect(e.value, findsOneWidget, reason: e.key);
        await tester.tap(e.value);
        await tester.pumpAndSettle();
        expect(fired, [e.key]);
      }
    },
  );

  testWidgets('attach sheet entries are found by semantics identifier', (
    tester,
  ) async {
    final handle = tester.ensureSemantics();
    await openSheet(
      tester,
      (_) => BCMediaSheet(
        onCamera: () {},
        onMedia: () {},
        onFile: () {},
        onLocation: () {},
        onLiveLocation: () {},
        onGif: () {},
      ),
    );
    for (final f in [
      ChatFinders.attachSheetCamera,
      ChatFinders.attachSheetPhotos,
      ChatFinders.attachSheetFiles,
      ChatFinders.attachSheetLocation,
      ChatFinders.attachSheetLiveLocation,
      ChatFinders.attachSheetGif,
    ]) {
      expect(f, findsOneWidget);
    }
    handle.dispose();
  });

  testWidgets(
    'recent files picker: browse and item entries are tappable by key',
    (tester) async {
      await SentFileHistory.record(
        '/home/me/a.pdf',
        'a.pdf',
        'application/pdf',
      );
      await tester.pump(const Duration(milliseconds: 2));

      Future<void> open() async {
        await openSheet(tester, (_) => const BCRecentFilesPicker());
        await tester.pumpAndSettle();
      }

      await open();
      expect(ChatFinders.recentFilesBrowseByKey, findsOneWidget);
      expect(ChatFinders.recentFilesItemByKey(0), findsOneWidget);
      await tester.tap(ChatFinders.recentFilesItemByKey(0));
      await tester.pumpAndSettle();
      expect(find.byType(BCRecentFilesPicker), findsNothing);

      await open();
      await tester.tap(ChatFinders.recentFilesBrowseByKey);
      await tester.pumpAndSettle();
      expect(find.byType(BCRecentFilesPicker), findsNothing);
      expect(popped, kBrowseFilesRequested);
    },
  );
}
