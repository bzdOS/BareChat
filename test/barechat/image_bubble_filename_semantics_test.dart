// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// A received image message draws its file name in a caption under the picture;
// a screen-reader user (and the desktop accessibility bridges: UIA, AT-SPI)
// must get that file name from some semantics node, or cannot tell which image
// it is. The Windows stand found no node containing the name among 63 named.
import 'package:barechat/barechat/barechat_backend.dart';
import 'package:barechat/barechat/domain/models.dart';
import 'package:barechat/barechat/ui/widgets/message_bubble.dart';
import 'package:barechat/l10n/l10n.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  setUpAll(() async {
    SharedPreferences.setMockInitialValues({});
    await BareChatBackend().init();
    await initializeDateFormatting();
    await L10n.delegate.load(const Locale('en'));
  });

  testWidgets('image bubble exposes its file name in the semantics tree', (
    tester,
  ) async {
    final handle = tester.ensureSemantics();
    final e = BCEvent(
      r'$img1',
      senderId: '@alice:example.org',
      senderName: 'Alice',
      body: 'photo110044.jpg',
      messageType: 'm.image',
      eventType: 'm.room.message',
      originServerTs: DateTime.now().millisecondsSinceEpoch,
      content: {
        'msgtype': 'm.image',
        'body': 'photo110044.jpg',
        'url': 'mxc://example.org/abc',
        'info': {'w': 640, 'h': 480, 'size': 13312, 'mimetype': 'image/jpeg'},
      },
    );
    await tester.pumpWidget(
      MaterialApp(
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
            isImage: true,
            imageUrl: 'https://example.org/photo110044.jpg',
            encrypted: false,
            isPinned: false,
            ogDataList: const [],
            autoLoadImage: true,
            showCaptions: true,
            onReact: (_) {},
            onDelete: () {},
            onReply: null,
            onEdit: null,
            onOpenThread: null,
            threadReplyCount: 0,
          ),
        ),
      ),
    );
    for (var i = 0; i < 5; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    final labels = <String>[];
    void walk(SemanticsNode n) {
      labels.add('label="${n.label}" value="${n.value}"');
      n.visitChildren((c) {
        walk(c);
        return true;
      });
    }

    walk(
      tester
          .binding
          .renderViews
          .first
          .owner!
          .semanticsOwner!
          .rootSemanticsNode!,
    );
    // ignore: avoid_print
    print(labels.join('\n'));
    expect(
      labels.any((l) => l.contains('photo110044.jpg')),
      isTrue,
      reason:
          'no semantics node carries the file name; nodes:\n${labels.join('\n')}',
    );
    handle.dispose();
  });
}
