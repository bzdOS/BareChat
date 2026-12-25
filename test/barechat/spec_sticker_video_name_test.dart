// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later

// A spec m.sticker event (its own event type, no msgtype) is a sticker in the
// app, and a received video bubble draws its file name like the image bubble.
import 'package:barechat/barechat/barechat_backend.dart';
import 'package:barechat/barechat/domain/models.dart';
import 'package:barechat/barechat/ui/widgets/message_bubble.dart';
import 'package:barechat/l10n/l10n.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:barechat/barechat/generated/design_icons.g.dart';
import 'support/glyph_finder.dart';

void main() {
  setUpAll(() async {
    SharedPreferences.setMockInitialValues({});
    await BareChatBackend().init();
  });

  Map<String, dynamic> coreJson(
    String eventType,
    String msgtype,
    Map<String, dynamic> content,
  ) => {
    'id': 'e1',
    'sender_id': '@alice:example.org',
    'body': content['body'] ?? '',
    'formatted_body': '',
    'message_type': msgtype,
    'event_type': eventType,
    'origin_server_ts': 5,
    'redacted': false,
    'status': 'sent',
    'content': content,
  };

  test('core-shaped m.sticker event (no message_type) is a sticker', () {
    final e = BCEvent.fromJson(
      coreJson('m.sticker', '', {
        'body': 'sticker-y.png',
        'url': 'mxc://example.org/st',
        'info': {'w': 64, 'h': 64, 'mimetype': 'image/png'},
      }),
    );
    expect(e.messageType, 'm.sticker');
    expect(e.eventType, 'm.sticker');
  });

  test('m.room.message m.text event is unchanged', () {
    final e = BCEvent.fromJson(coreJson('m.room.message', 'm.text', {
      'body': 'hi',
      'msgtype': 'm.text',
    }));
    expect(e.messageType, 'm.text');
    final empty = BCEvent.fromJson(coreJson('m.room.message', '', {'body': 'x'}));
    expect(empty.messageType, '');
  });

  Future<void> pump(
    WidgetTester tester,
    BCEvent e, {
    bool isImage = false,
    String? imageUrl,
  }) async {
    await tester.runAsync(() => L10n.delegate.load(const Locale('en')));
    await tester.pumpWidget(
      MaterialApp(
        locale: const Locale('en'),
        localizationsDelegates: L10n.localizationsDelegates,
        supportedLocales: L10n.supportedLocales,
        home: Scaffold(
          body: BCMessageBubble(
            event: e,
            roomId: '!room:example.org',
            outgoing: false,
            canRedactOthers: false,
            reactions: const [],
            resolveMxc: (s) => s,
            isImage: isImage,
            imageUrl: imageUrl,
            encrypted: false,
            isPinned: false,
            ogDataList: const [],
            autoLoadImage: true,
            showCaptions: true,
            onReact: (_) {},
            onDelete: () {},
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.pump(const Duration(milliseconds: 50));
    await tester.pumpAndSettle();
  }

  testWidgets('received spec sticker is not unsupported and has its label', (
    tester,
  ) async {
    final h = tester.ensureSemantics();
    final e = BCEvent.fromJson(
      coreJson('m.sticker', '', {
        'body': 'sticker-y.png',
        'url': 'mxc://example.org/st',
        'info': {'mimetype': 'image/png'},
      }),
    );
    await pump(tester, e, isImage: true, imageUrl: 'mxc://example.org/st');
    expect(find.text('Unsupported message type'), findsNothing);
    expect(find.textContaining('Unsupported'), findsNothing);
    expect(
      find.bySemanticsLabel(RegExp('Sticker sticker-y\\.png')),
      findsWidgets,
    );
    h.dispose();
  });

  BCEvent video(String body) => BCEvent.fromJson(
    coreJson('m.room.message', 'm.video', {
      'msgtype': 'm.video',
      'body': body,
      'url': 'mxc://example.org/clip',
      'info': {'mimetype': 'video/mp4', 'size': 10752},
    }),
  );

  testWidgets('video bubble draws the file name above the MP4 meta', (
    tester,
  ) async {
    await pump(tester, video('clip-x.mp4'));
    expect(find.text('clip-x.mp4'), findsOneWidget);
    expect(find.textContaining('MP4'), findsOneWidget);
    expect(
      tester.getTopLeft(find.text('clip-x.mp4')).dy <
          tester.getTopLeft(find.textContaining('MP4')).dy,
      isTrue,
    );
  });

  testWidgets('video whose body is a URL draws no name line', (tester) async {
    await pump(tester, video('https://example.org/clip.mp4'));
    expect(find.text('https://example.org/clip.mp4'), findsNothing);
    expect(find.textContaining('MP4'), findsOneWidget);
  });

  testWidgets('a 64x64 sticker that fails to load shows no overflow', (
    tester,
  ) async {
    final e = BCEvent.fromJson(
      coreJson('m.sticker', '', {
        'body': 'sticker-y.png',
        'url': 'mxc://example.org/st',
        'info': {'w': 64, 'h': 64, 'mimetype': 'image/png'},
      }),
    );
    await pump(tester, e, isImage: true, imageUrl: 'mxc://example.org/st');
    expect(tester.takeException(), isNull);
    expect(findGlyph(BCIcons.refresh), findsOneWidget);
  });
}
