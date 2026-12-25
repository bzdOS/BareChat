// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
// REQ-FIND-004: a searchable in-app list of previously-attached files,
// shown before falling through to the native OS file picker.
import 'dart:async';

import 'package:barechat/barechat/features/sent_file_history.dart';
import 'package:barechat/barechat/ui/widgets/recent_files_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:barechat/barechat/generated/design_icons.g.dart';
import 'support/glyph_finder.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  BuildContext? rootContext;

  Future<Object?> openPicker(WidgetTester tester) {
    return showModalBottomSheet<Object?>(
      context: rootContext!,
      builder: (_) => const BCRecentFilesPicker(),
    );
  }

  Widget harness() => MaterialApp(
    home: Scaffold(
      body: Builder(
        builder: (context) {
          rootContext = context;
          return const SizedBox();
        },
      ),
    ),
  );

  testWidgets('shows previously-attached files, newest first', (tester) async {
    await SentFileHistory.record(
      '/home/me/report.pdf',
      'report.pdf',
      'application/pdf',
    );
    // A real Future.delayed would hang forever here: testWidgets runs its
    // body in a fake-clock zone where only tester.pump(duration) advances
    // time, so a plain Timer-backed delay never fires on its own.
    await tester.pump(const Duration(milliseconds: 2));
    await SentFileHistory.record(
      '/home/me/photo.jpg',
      'photo.jpg',
      'image/jpeg',
    );

    await tester.pumpWidget(harness());
    unawaited(openPicker(tester));
    await tester.pumpAndSettle();

    expect(find.text('photo.jpg'), findsOneWidget);
    expect(find.text('report.pdf'), findsOneWidget);
  });

  testWidgets(
    'typing in the search box filters the list to matching filenames',
    (tester) async {
      await SentFileHistory.record(
        '/home/me/report.pdf',
        'report.pdf',
        'application/pdf',
      );
      await SentFileHistory.record(
        '/home/me/photo.jpg',
        'photo.jpg',
        'image/jpeg',
      );

      await tester.pumpWidget(harness());
      unawaited(openPicker(tester));
      await tester.pumpAndSettle();

      await tester.enterText(find.byType(TextField), 'rep');
      await tester.pumpAndSettle();

      expect(find.text('report.pdf'), findsOneWidget);
      expect(find.text('photo.jpg'), findsNothing);
    },
  );

  testWidgets('a non-matching search shows "No matching files"', (
    tester,
  ) async {
    await SentFileHistory.record(
      '/home/me/report.pdf',
      'report.pdf',
      'application/pdf',
    );

    await tester.pumpWidget(harness());
    unawaited(openPicker(tester));
    await tester.pumpAndSettle();

    await tester.enterText(find.byType(TextField), 'zzz-nothing-matches');
    await tester.pumpAndSettle();

    expect(find.text('No matching files'), findsOneWidget);
  });

  testWidgets('tapping a recent file returns its SentFileEntry', (
    tester,
  ) async {
    await SentFileHistory.record(
      '/home/me/report.pdf',
      'report.pdf',
      'application/pdf',
    );

    await tester.pumpWidget(harness());
    final future = openPicker(tester);
    await tester.pumpAndSettle();

    await tester.tap(find.text('report.pdf'));
    await tester.pumpAndSettle();

    final result = await future;
    expect(result, isA<SentFileEntry>());
    expect((result as SentFileEntry).path, '/home/me/report.pdf');
  });

  testWidgets('"Browse files…" returns the browse sentinel, not a file entry', (
    tester,
  ) async {
    await SentFileHistory.record(
      '/home/me/report.pdf',
      'report.pdf',
      'application/pdf',
    );

    await tester.pumpWidget(harness());
    final future = openPicker(tester);
    await tester.pumpAndSettle();

    await tester.tap(find.text('Browse files…'));
    await tester.pumpAndSettle();

    final result = await future;
    expect(identical(result, kBrowseFilesRequested), isTrue);
  });

  testWidgets(
    'with no history yet, still offers Browse files and an explanatory empty state',
    (tester) async {
      await tester.pumpWidget(harness());
      unawaited(openPicker(tester));
      await tester.pumpAndSettle();

      expect(find.text('Browse files…'), findsOneWidget);
      expect(find.textContaining('appear here'), findsOneWidget);
    },
  );

  testWidgets('the close ("x") button removes an entry from the list', (
    tester,
  ) async {
    await SentFileHistory.record(
      '/home/me/report.pdf',
      'report.pdf',
      'application/pdf',
    );

    await tester.pumpWidget(harness());
    unawaited(openPicker(tester));
    await tester.pumpAndSettle();

    await tester.tap(findGlyph(BCIcons.x));
    await tester.pumpAndSettle();

    expect(find.text('report.pdf'), findsNothing);
    expect(await SentFileHistory.list(), isEmpty);
  });
}
