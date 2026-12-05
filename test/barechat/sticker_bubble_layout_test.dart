// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// The sticker bubble (image, "Sticker" chip, sticker name, time row, reactions)
// must lay out without a RenderFlex overflow on a phone-wide, a tablet-wide and a
// desktop-wide surface, for an own and a foreign sticker, under the sticker-size
// cap the chat gives it. The cap used to bound the bubble's height as well as its
// width, which is smaller than the picture plus chip, name and time row.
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

  BCEvent sticker({required bool own}) => BCEvent(
    r'$s1',
    senderId: own ? '@me:localhost' : '@you:localhost',
    senderName: own ? null : 'Alice',
    body: 'my-photo',
    messageType: 'm.sticker',
    eventType: 'm.room.message',
    content: {
      'url': 'mxc://localhost/sticker',
      'info': {'mimetype': 'image/png'},
    },
    originServerTs: 1700000000000,
    status: BCEventStatus.sent,
  );

  BCEvent reaction(String key, String sender) => BCEvent(
    '\$r$key$sender',
    senderId: sender,
    body: key,
    messageType: 'm.reaction',
    eventType: 'm.reaction',
    content: {
      'm.relates_to': {
        'rel_type': 'm.annotation',
        'event_id': r'$s1',
        'key': key,
      },
    },
    originServerTs: 1700000001000,
  );

  for (final w in [360.0, 600.0, 800.0]) {
    for (final own in [true, false]) {
      for (final reacted in [false, true]) {
        for (final autoLoad in [false, true]) {
          testWidgets(
            'sticker bubble lays out at $w own=$own reactions=$reacted '
            'autoLoad=$autoLoad',
            (tester) async {
              tester.view.physicalSize = Size(w, 800);
              tester.view.devicePixelRatio = 1;
              addTearDown(tester.view.reset);
              final errors = <String>[];
              final prev = FlutterError.onError;
              FlutterError.onError = (d) => errors.add(d.toString());
              try {
                await tester.pumpWidget(
                  MaterialApp(
                    localizationsDelegates: L10n.localizationsDelegates,
                    supportedLocales: L10n.supportedLocales,
                    home: Scaffold(
                      body: Align(
                        alignment: own
                            ? Alignment.centerRight
                            : Alignment.centerLeft,
                        child: BCMessageBubble(
                          event: sticker(own: own),
                          roomId: '!r:localhost',
                          outgoing: own,
                          reactions: reacted
                              ? [
                                  reaction('👍', '@you:localhost'),
                                  reaction('❤', '@me:localhost'),
                                ]
                              : const [],
                          onReact: (_) {},
                          onDelete: () {},
                          resolveMxc: (s) => s,
                          isImage: true,
                          imageUrl: 'mxc://localhost/sticker',
                          autoLoadImage: autoLoad,
                          stickerMaxExtent: 100,
                        ),
                      ),
                    ),
                  ),
                );
                await tester.pump(const Duration(milliseconds: 300));
                await tester.pump(const Duration(seconds: 1));
              } finally {
                FlutterError.onError = prev;
              }
              expect(errors, isEmpty, reason: 'layout reported an error');
              expect(find.text('Sticker'), findsOneWidget);
            },
          );
        }
      }
    }
  }
}
