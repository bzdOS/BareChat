// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// Chat-list preview of an undecryptable event distinguishes "waiting for the
// key" from "key not available" via the core's `utd_reason` (REQ-E2EE-027);
// an absent or unknown reason keeps the pre-existing text.
import 'package:barechat/barechat/barechat_backend.dart';
import 'package:barechat/barechat/domain/models.dart';
import 'package:barechat/barechat/ui/widgets/chat_list_item.dart';
import 'package:barechat/l10n/l10n.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  setUpAll(() async {
    SharedPreferences.setMockInitialValues({});
    await BareChatBackend().init();
  });

  Future<void> show(WidgetTester tester, BCRoom room, String locale) async {
    await tester.pumpWidget(
      MaterialApp(
        locale: Locale(locale),
        localizationsDelegates: L10n.localizationsDelegates,
        supportedLocales: L10n.supportedLocales,
        home: Scaffold(
          body: BCChatListItem(room: room, onTap: () {}),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  BCRoom roomWith(String? reason) => BCRoom(
    '!r:s.org',
    name: 'R',
    isDirectChat: true,
    isEncrypted: true,
    latestEvent: BCEvent.fromJson({
      'id': '\$u',
      'event_type': 'm.room.encrypted',
      if (reason != null) 'utd_reason': reason,
    }),
  );

  testWidgets('waiting reason shows the waiting text (en, ru)', (tester) async {
    await show(tester, roomWith('waiting'), 'en');
    expect(find.text('Waiting for the encryption key…'), findsOneWidget);
    await show(tester, roomWith('waiting'), 'ru');
    expect(find.text('Ожидание ключа шифрования…'), findsOneWidget);
  });

  testWidgets('unavailable reason shows the no-key text (en, ru)', (
    tester,
  ) async {
    await show(tester, roomWith('unavailable'), 'en');
    expect(find.text('Encryption key not available'), findsOneWidget);
    await show(tester, roomWith('unavailable'), 'ru');
    expect(find.text('Ключ шифрования недоступен'), findsOneWidget);
  });

  for (final r in <String?>[null, 'unknown', 'something-new']) {
    testWidgets('reason $r keeps the old text', (tester) async {
      await show(tester, roomWith(r), 'en');
      expect(find.text('Message unavailable on this device'), findsOneWidget);
    });
  }
}
