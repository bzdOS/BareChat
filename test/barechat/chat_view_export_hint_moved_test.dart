// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
// Regression test for the export-history affordance (chat_view.dart).
//
// The action used to sit as a clickable line permanently between the timeline
// and the composer — one row of height in every non-empty room — while the
// room overflow menu already carried the same action. The line is gone; the
// menu entry is the way in, and it kept the affordances the line had (a real
// button role, a tooltip).
//
// Two things are pinned here, because either could regress silently:
//   1. the export hint text must not appear anywhere under the composer, and
//   2. the menu entry must still be a live way in — tapping it has to reach
//      _exportChat, observed through the SnackBar it reports with.
//
// The only thing borrowed from the sibling header-overflow repro test is the
// harness (a no-op record platform, so a 386-node app does not reach for the
// microphone): the test itself is about an action's location, not about a
// RenderFlex overflow, and it is NOT skip:ped.

import 'package:barechat/barechat/barechat_backend.dart';
import 'package:barechat/barechat/ui/chat_view.dart';
import 'package:barechat/l10n/l10n.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:record_platform_interface/record_platform_interface.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _NoopRecordPlatform extends RecordPlatform {
  @override
  Future<void> create(String recorderId) async {}

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

const _roomId = '!doesnotexist:localhost';

Future<void> _pump(WidgetTester tester) async {
  tester.view.physicalSize = const Size(1280, 800);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  await tester.pumpWidget(
    MaterialApp(
      localizationsDelegates: L10n.localizationsDelegates,
      supportedLocales: L10n.supportedLocales,
      home: const BCChatView(roomId: _roomId),
    ),
  );
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 500));
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(() async {
    SharedPreferences.setMockInitialValues({});
    await BareChatBackend().init();
    await initializeDateFormatting();
  });

  setUp(() {
    RecordPlatform.instance = _NoopRecordPlatform();
  });

  testWidgets('the export-history line is gone from under the composer', (
    tester,
  ) async {
    await _pump(tester);
    expect(
      find.text(
        L10n.of(tester.element(find.byType(BCChatView))).chatViewExportChatHint,
      ),
      findsNothing,
      reason:
          'the export action moved into the header overflow menu; a row '
          'under the composer again would take height the owner asked to give '
          'back to the feed.',
    );
  });

  testWidgets(
    'the overflow menu carries export, and tapping it runs the export',
    (tester) async {
      await _pump(tester);
      final l10n = L10n.of(tester.element(find.byType(BCChatView)));
      await tester.tap(find.byTooltip(l10n.chatViewRoomOptionsTooltip));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));

      // The popup builds its items lazily, and export sits well down a long
      // list, so scroll it into view the way a person would.
      final entry = find.text(l10n.chatViewExportChatItem);
      await tester.scrollUntilVisible(
        entry,
        120,
        scrollable: find.byType(Scrollable).last,
      );
      await tester.pump();

      await tester.tap(entry);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      expect(
        find.byType(SnackBar),
        findsWidgets,
        reason:
            'tapping export must actually reach _exportChat, which reports '
            'success or failure through a SnackBar.',
      );
    },
  );
}
