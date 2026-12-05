// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later

// With accessibility on (TalkBack, Narrator, the Linux a11y bridge) the
// semantics tree is rebuilt every frame. A received video note must not make
// that pass throw "RenderBox was not laid out: _RenderDeferredLayoutBox".
import 'package:barechat/barechat/barechat_backend.dart';
import 'package:barechat/barechat/domain/models.dart';
import 'package:barechat/barechat/ui/widgets/message_bubble.dart';
import 'package:barechat/l10n/l10n.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  setUpAll(() async {
    SharedPreferences.setMockInitialValues({});
    await BareChatBackend().init();
  });

  testWidgets('received video note builds semantics without throwing', (
    tester,
  ) async {
    final h = tester.ensureSemantics();
    await tester.runAsync(() => L10n.delegate.load(const Locale('en')));
    final e = BCEvent(
      r'$vn1',
      senderId: '@alice:example.org',
      senderName: 'Alice',
      body: 'video-note.mp4',
      messageType: 'm.video',
      eventType: 'm.room.message',
      content: {
        'msgtype': 'm.video',
        'url': 'mxc://example.org/v',
        'org.barechat.video_note': true,
        'info': {'w': 480, 'h': 480, 'duration': 4000},
      },
      originServerTs: DateTime.now().millisecondsSinceEpoch,
    );
    await tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: L10n.localizationsDelegates,
        supportedLocales: L10n.supportedLocales,
        home: Scaffold(
          body: SingleChildScrollView(
            child: BCMessageBubble(
              event: e,
              roomId: '!room:example.org',
              outgoing: false,
              canRedactOthers: false,
              reactions: const [],
              resolveMxc: (s) => 'http://example.org/$s',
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
      ),
    );
    for (var i = 0; i < 5; i++) {
      await tester.pump(const Duration(milliseconds: 50));
    }
    final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
    await mouse.addPointer(location: Offset.zero);
    await mouse.moveTo(tester.getCenter(find.byType(ClipOval)));
    for (var i = 0; i < 40; i++) {
      await tester.pump(const Duration(milliseconds: 50));
    }
    await tester.longPress(find.byType(ClipOval), warnIfMissed: false);
    await tester.tap(find.byType(ClipOval), warnIfMissed: false);
    for (var i = 0; i < 5; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    for (var i = 0; i < 5; i++) {
      await tester.pump(const Duration(milliseconds: 50));
    }
    expect(tester.takeException(), isNull);
    expect(find.bySemanticsLabel(RegExp('video message')), findsWidgets);
    h.dispose();
  });
}
