// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// What the chat screen shows of the records of an account: a queue that cannot
// be read is said, not shown as empty, and a reply that was not sent is in the
// field until the field is emptied.

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:barechat/barechat/app/account_drafts.dart';
import 'package:barechat/barechat/app/account_records.dart';
import 'package:barechat/barechat/app/app_state.dart';
import 'package:barechat/barechat/app/device_records.dart';
import 'package:barechat/barechat/barechat_backend.dart';
import 'package:barechat/barechat/ui/chat_view.dart';
import 'package:barechat/config/setting_keys.dart';
import 'package:barechat/l10n/l10n.dart';
import 'package:barechat/l10n/l10n_en.dart';
import 'package:intl/date_symbol_data_local.dart';

import 'b3_chat_view_harness.dart';
import 'support/finders.g.dart';
import 'support/memory_records.dart';

const _room = '!r:localhost';
const _path = '/docs/barechat.db';

Future<void> _open(WidgetTester tester) async {
  await tester.pumpWidget(
    const MaterialApp(
      localizationsDelegates: L10n.localizationsDelegates,
      supportedLocales: L10n.supportedLocales,
      home: BCChatView(roomId: _room),
    ),
  );
  for (var i = 0; i < 10; i++) {
    await tester.pump(const Duration(milliseconds: 120));
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final en = L10nEn();

  setUpAll(() async {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    await initializeDateFormatting();
    await BareChatBackend().init();
    await AppSettings.init(loadWebConfigFile: false);
  });
  setUp(() {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    AccountDrafts.clear();
    BareChatBackend.injectTestBackend(B3ChatBackend());
  });
  tearDown(BareChatBackend.resetBackend);

  testWidgets('a queue that cannot be read is said to be unavailable', (
    tester,
  ) async {
    (AccountRecords.at(_path) as MemoryRecords).failure = 'no_key';
    await AppState().scheduledSend.load();
    await _open(tester);
    expect(
      tester.widget<Text>(ChatFinders.scheduledBannerByKey).data,
      en.chatViewScheduledUnavailable,
    );
    await tester.tap(ChatFinders.scheduledManage);
    await tester.pump(const Duration(seconds: 1));
    expect(
      tester
          .widget<Text>(ChatFinders.scheduledUnavailableByKey('@me:localhost'))
          .data,
      en.chatViewScheduledUnavailableOf('@me:localhost'),
    );
    expect(ChatFinders.scheduledEmpty, findsNothing);
    (AccountRecords.at(_path) as MemoryRecords).failure = null;
    await AppState().scheduledSend.load();
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('a reply not sent stays stored until the field is emptied', (
    tester,
  ) async {
    await AccountRecords.at(_path).apply([
      RecordOp.put(
        'unsent_reply',
        '1',
        '["@me:localhost","$_room","still to say"]',
      ),
    ]);
    await _open(tester);
    final field = tester.widget<TextField>(
      find.descendant(
        of: ChatFinders.chatComposerFieldByKey,
        matching: find.byType(TextField),
        matchRoot: true,
      ),
    );
    expect(field.controller!.text, 'still to say');
    expect(await AccountRecords.at(_path).list('unsent_reply'), hasLength(1));
    await tester.enterText(ChatFinders.chatComposerField, '');
    await tester.pump(const Duration(milliseconds: 120));
    expect(await AccountRecords.at(_path).list('unsent_reply'), isEmpty);
    await tester.pumpWidget(const SizedBox());
  });
}
