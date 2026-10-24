// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
import 'package:barechat/barechat/features/download_history.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  // covers: REQ-MEDIA-037
  group('DownloadHistory (REQ-MEDIA-037)', () {
    test('starts empty', () async {
      expect(await DownloadHistory.list(), isEmpty);
    });

    test('records a save, newest first', () async {
      await DownloadHistory.record('/downloads/a.jpg', 'a.jpg', 'image/jpeg');
      await DownloadHistory.record(
        '/downloads/b.pdf',
        'b.pdf',
        'application/pdf',
      );

      final entries = await DownloadHistory.list();
      expect(entries.length, 2);
      expect(entries.first.filename, 'b.pdf');
      expect(entries.first.mimeType, 'application/pdf');
      expect(entries.last.filename, 'a.jpg');
    });

    test('removeAt removes only the matching entry', () async {
      await DownloadHistory.record('/downloads/a.jpg', 'a.jpg', 'image/jpeg');
      await Future<void>.delayed(const Duration(milliseconds: 2));
      await DownloadHistory.record('/downloads/b.jpg', 'b.jpg', 'image/jpeg');

      final before = await DownloadHistory.list();
      final toRemove = before.firstWhere((e) => e.filename == 'a.jpg');
      await DownloadHistory.removeAt(toRemove.path, toRemove.savedAtMs);

      final after = await DownloadHistory.list();
      expect(after.length, 1);
      expect(after.first.filename, 'b.jpg');
    });

    test('clear empties the history', () async {
      await DownloadHistory.record('/downloads/a.jpg', 'a.jpg', 'image/jpeg');
      await DownloadHistory.clear();
      expect(await DownloadHistory.list(), isEmpty);
    });

    test('caps the history length rather than growing unbounded', () async {
      for (var i = 0; i < 250; i++) {
        await DownloadHistory.record(
          '/downloads/f$i.jpg',
          'f$i.jpg',
          'image/jpeg',
        );
      }
      final entries = await DownloadHistory.list();
      expect(entries.length, lessThanOrEqualTo(200));
      // Newest survives.
      expect(entries.first.filename, 'f249.jpg');
    });

    test('open() never throws for a file that doesn\'t exist', () async {
      // No native open_filex/OS shell-out is actually available in the
      // flutter_test host — this exercises the fail-soft contract (returns
      // false rather than throwing) rather than a real file-open.
      final result = await DownloadHistory.open('/does/not/exist.pdf');
      expect(result, isFalse);
    });
  });
}
