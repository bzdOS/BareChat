// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// Chat-list preview of an event that arrived but could not be decrypted:
// it says the message is unavailable on this device, while an encrypted room
// with no readable event keeps the generic "Encrypted message".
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
        home: Scaffold(body: BCChatListItem(room: room, onTap: () {})),
      ),
    );
    await tester.pumpAndSettle();
  }

  testWidgets('undecrypted latest event: unavailable on this device (en, ru)',
      (tester) async {
    final room = BCRoom(
      '!u:s.org',
      name: 'Old',
      isDirectChat: true,
      isEncrypted: true,
      latestEvent: BCEvent('\$u', eventType: 'm.room.encrypted'),
    );
    await show(tester, room, 'en');
    expect(find.text('Message unavailable on this device'), findsOneWidget);
    expect(find.text('Encrypted message'), findsNothing);
    await show(tester, room, 'ru');
    expect(find.text('Сообщение недоступно на этом устройстве'),
        findsOneWidget);
  });

  testWidgets('encrypted room with no readable event keeps generic text',
      (tester) async {
    final room = BCRoom(
      '!g:s.org',
      name: 'Gen',
      isDirectChat: true,
      isEncrypted: true,
      latestEventTime: 1700000000000,
    );
    await show(tester, room, 'en');
    expect(find.text('Encrypted message'), findsOneWidget);
    expect(find.text('Message unavailable on this device'), findsNothing);
  });
}
