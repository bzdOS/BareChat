// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
import 'package:barechat/barechat/features/sent_file_history.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  // covers: REQ-FIND-004
  group('SentFileHistory (REQ-FIND-004)', () {
    test('starts empty', () async {
      expect(await SentFileHistory.list(), isEmpty);
    });

    test('records an attachment, newest first', () async {
      await SentFileHistory.record(
        '/home/me/a.pdf',
        'a.pdf',
        'application/pdf',
      );
      await Future<void>.delayed(const Duration(milliseconds: 2));
      await SentFileHistory.record(
        '/home/me/b.docx',
        'b.docx',
        'application/vnd.openxmlformats',
      );

      final entries = await SentFileHistory.list();
      expect(entries.length, 2);
      expect(entries.first.filename, 'b.docx');
      expect(entries.last.filename, 'a.pdf');
    });

    test(
      're-recording the same path replaces (not duplicates) its entry',
      () async {
        await SentFileHistory.record(
          '/home/me/a.pdf',
          'a.pdf',
          'application/pdf',
        );
        await SentFileHistory.record(
          '/home/me/a.pdf',
          'a.pdf',
          'application/pdf',
        );
        final entries = await SentFileHistory.list();
        expect(entries.length, 1);
      },
    );

    test('removeAt removes only the matching entry', () async {
      await SentFileHistory.record(
        '/home/me/a.pdf',
        'a.pdf',
        'application/pdf',
      );
      await SentFileHistory.record(
        '/home/me/b.pdf',
        'b.pdf',
        'application/pdf',
      );

      await SentFileHistory.removeAt('/home/me/a.pdf');

      final after = await SentFileHistory.list();
      expect(after.length, 1);
      expect(after.first.filename, 'b.pdf');
    });

    test('clear empties the history', () async {
      await SentFileHistory.record(
        '/home/me/a.pdf',
        'a.pdf',
        'application/pdf',
      );
      await SentFileHistory.clear();
      expect(await SentFileHistory.list(), isEmpty);
    });

    test('caps the history length rather than growing unbounded', () async {
      for (var i = 0; i < 150; i++) {
        await SentFileHistory.record(
          '/home/me/f$i.pdf',
          'f$i.pdf',
          'application/pdf',
        );
      }
      final entries = await SentFileHistory.list();
      expect(entries.length, lessThanOrEqualTo(100));
      expect(entries.first.filename, 'f149.pdf');
    });

    test('recording an empty path is a no-op', () async {
      await SentFileHistory.record('', 'x.pdf', 'application/pdf');
      expect(await SentFileHistory.list(), isEmpty);
    });
  });
}
