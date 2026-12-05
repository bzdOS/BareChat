// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// The voice-message bubble (play/pause, skip, mute, volume, speed, loop,
// download, duration) must lay out without a RenderFlex overflow on a phone-wide,
// a tablet-wide and a desktop-wide surface, for an own and a foreign message
// with a long duration and a long sender name.
import 'package:barechat/barechat/barechat_backend.dart';
import 'package:barechat/barechat/domain/models.dart';
import 'package:barechat/barechat/ui/widgets/message_bubble.dart';
import 'package:barechat/l10n/l10n.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    await BareChatBackend().init(dbPath: null);
  });
  tearDown(BareChatBackend.resetBackend);

  BCEvent voice({required bool own}) => BCEvent(
    r'$v1',
    senderId: own ? '@me:localhost' : '@you:localhost',
    senderName: own ? null : 'Alexandra-Bartholomew Longname-Haversham III',
    body: 'voice-message.ogg',
    messageType: 'm.audio',
    eventType: 'm.room.message',
    content: {
      'url': 'mxc://localhost/voice',
      'info': {
        'mimetype': 'audio/ogg',
        'duration': 5025000, // 1:23:45
        'size': 123456789,
      },
    },
    originServerTs: 1700000000000,
    status: BCEventStatus.sent,
  );

  for (final w in [360.0, 600.0, 800.0]) {
    for (final own in [true, false]) {
      testWidgets('voice bubble lays out at $w own=$own', (tester) async {
        tester.view.physicalSize = Size(w, 800);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.reset);
        await tester.pumpWidget(
          MaterialApp(
            localizationsDelegates: L10n.localizationsDelegates,
            supportedLocales: L10n.supportedLocales,
            home: Scaffold(
              body: Align(
                alignment: own ? Alignment.centerRight : Alignment.centerLeft,
                child: BCMessageBubble(
                  event: voice(own: own),
                  roomId: '!r:localhost',
                  outgoing: own,
                  reactions: const [],
                  onReact: (_) {},
                  onDelete: () {},
                  resolveMxc: (s) => s,
                ),
              ),
            ),
          ),
        );
        await tester.pump(const Duration(milliseconds: 300));
        await tester.pump(const Duration(seconds: 1));
        expect(
          find.byTooltip(RegExp(r'^Play/pause voice message')),
          findsOneWidget,
        );
        expect(tester.takeException(), isNull);
      });
    }
  }
}
