// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// On Linux the accessibility tree (AT-SPI) shows a semantics node's LABEL as
// its name; a semantics VALUE is not shown. Every received media kind that
// the Linux scenario (tool/linux/wl_media.py) sends must carry its file name
// or caption in some node's LABEL. One case per kind; the events carry the
// same content keys the console's send-file builds (body = caption = name,
// filename = name).
import 'package:barechat/barechat/barechat_backend.dart';
import 'package:barechat/barechat/domain/models.dart';
import 'package:barechat/barechat/ui/widgets/message_bubble.dart';
import 'package:flutter/material.dart';
import 'package:flutter/semantics.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'support/semantics.dart';

BCEvent _event(
  String name,
  String msgtype, {
  String eventType = 'm.room.message',
  Map<String, dynamic> info = const {},
  Map<String, dynamic> extra = const {},
  String id = r'$m1',
}) {
  final content = <String, dynamic>{
    'body': name,
    if (eventType == 'm.room.message') 'msgtype': msgtype,
    if (eventType == 'm.room.message') 'filename': name,
    'url': 'mxc://example.invalid/abc',
    'info': info,
    ...extra,
  };
  return BCEvent(
    id,
    senderId: '@alice:example.org',
    senderName: 'Alice',
    body: name,
    messageType: msgtype,
    eventType: eventType,
    originServerTs: DateTime.now().millisecondsSinceEpoch,
    content: content,
  );
}

Future<String?> _labelsMention(
  WidgetTester tester,
  BCEvent e,
  String needle, {
  bool isImage = false,
  String? imageUrl,
}) async {
  await tester.pumpWidget(
    MaterialApp(
      home: Scaffold(
        body: SingleChildScrollView(
          child: BCMessageBubble(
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
            autoLoadImage: false,
            showCaptions: true,
            onReact: (_) {},
            onDelete: () {},
            threadReplyCount: 0,
          ),
        ),
      ),
    ),
  );
  await tester.pump();
  final dump = <String>[];
  var found = false;
  void walk(SemanticsNode n) {
    final d = n.getSemanticsData();
    dump.add(
      'node ${n.id} label="${d.label}" value="${d.value}" '
      'hint="${d.hint}" tooltip="${d.tooltip}"',
    );
    if (d.label.contains(needle)) found = true;
    n.visitChildren((c) {
      walk(c);
      return true;
    });
  }

  walk(rootSemanticsNodeOf(tester));
  return found ? null : 'no node LABEL contains "$needle":\n${dump.join('\n')}';
}

void main() {
  setUpAll(() async {
    SharedPreferences.setMockInitialValues({});
    await BareChatBackend().init();
    await initializeDateFormatting();
  });

  Future<void> check(
    WidgetTester tester,
    BCEvent e,
    String needle, {
    bool isImage = false,
    String? imageUrl,
  }) async {
    final handle = tester.ensureSemantics();
    final problem = await _labelsMention(
      tester,
      e,
      needle,
      isImage: isImage,
      imageUrl: imageUrl,
    );
    handle.dispose();
    expect(problem, isNull);
  }

  testWidgets('archive m.file', (t) async {
    await check(
      t,
      _event('wl-arch-1.zip', 'm.file', info: {'mimetype': 'application/zip', 'size': 10}),
      'wl-arch-1.zip',
    );
  });
  testWidgets('nonlatin m.file', (t) async {
    await check(
      t,
      _event('отчёт-тест.pdf', 'm.file', info: {'mimetype': 'application/pdf', 'size': 10}),
      'отчёт-тест.pdf',
    );
  });
  for (final n in ['image', 'image_exif']) {
    testWidgets('$n m.image', (t) async {
      await check(
        t,
        _event('wl-img-1.jpg', 'm.image', info: {'mimetype': 'image/jpeg', 'w': 640, 'h': 480, 'size': 10}),
        'wl-img-1.jpg',
        isImage: true,
      );
    });
  }
  testWidgets('images_multi: three m.image', (t) async {
    for (var i = 1; i <= 3; i++) {
      await check(
        t,
        _event('wl-multi$i-1.jpg', 'm.image', id: '\$mm$i', info: {'mimetype': 'image/jpeg', 'w': 640, 'h': 480, 'size': 10}),
        'wl-multi$i-1.jpg',
        isImage: true,
      );
    }
  });
  testWidgets('video m.video', (t) async {
    await check(
      t,
      _event('wl-vid-1.mp4', 'm.video', info: {'mimetype': 'video/mp4', 'w': 320, 'h': 320, 'duration': 2000, 'size': 10}),
      'wl-vid-1.mp4',
    );
  });
  testWidgets('video_note: play/pause video message label', (t) async {
    await check(
      t,
      _event('wl-note-1.mp4', 'm.video',
          info: {'mimetype': 'video/mp4', 'w': 320, 'h': 320, 'duration': 2000, 'size': 10},
          extra: {'org.barechat.video_note': true}),
      'video message',
    );
  });
  testWidgets('voice m.audio', (t) async {
    await check(
      t,
      _event('wl-voice-1.ogg', 'm.audio',
          info: {'mimetype': 'audio/ogg', 'duration': 2000, 'size': 10},
          extra: {'org.matrix.msc3245.voice': {}}),
      'wl-voice-1.ogg',
    );
  });
  testWidgets('sticker m.sticker', (t) async {
    await check(
      t,
      _event('wl-sticker-1.png', 'm.sticker',
          eventType: 'm.sticker', info: {'mimetype': 'image/png', 'w': 512, 'h': 512, 'size': 10}),
      'wl-sticker-1.png',
      isImage: true,
    );
  });

  // The same image/sticker kinds once the media has a source (the real
  // received state: the event's url resolves), which takes the tooltip +
  // caption-row path instead of the no-source placeholder.
  const src = 'https://example.invalid/x.jpg';
  testWidgets('image m.image with source', (t) async {
    await check(
      t,
      _event('wl-img-1.jpg', 'm.image', info: {'mimetype': 'image/jpeg', 'w': 640, 'h': 480, 'size': 10}),
      'wl-img-1.jpg',
      isImage: true,
      imageUrl: src,
    );
  });
  testWidgets('images_multi m.image with source', (t) async {
    for (var i = 1; i <= 3; i++) {
      await check(
        t,
        _event('wl-multi$i-1.jpg', 'm.image', id: '\$mm$i', info: {'mimetype': 'image/jpeg', 'w': 640, 'h': 480, 'size': 10}),
        'wl-multi$i-1.jpg',
        isImage: true,
        imageUrl: src,
      );
    }
  });
  testWidgets('sticker m.sticker with source', (t) async {
    await check(
      t,
      _event('wl-sticker-1.png', 'm.sticker',
          eventType: 'm.sticker', info: {'mimetype': 'image/png', 'w': 512, 'h': 512, 'size': 10}),
      'wl-sticker-1.png',
      isImage: true,
      imageUrl: src,
    );
  });
}
