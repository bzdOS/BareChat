// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later

// A received video or sticker bubble tells a screen reader which file it is
// (the image bubble already does): the video play/open button label and the
// sticker's image node carry the event's name plus a localized word.
import 'package:barechat/barechat/barechat_backend.dart';
import 'package:barechat/barechat/domain/models.dart';
import 'package:barechat/barechat/ui/widgets/message_bubble.dart';
import 'package:barechat/l10n/l10n.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  setUpAll(() async {
    SharedPreferences.setMockInitialValues({});
    await BareChatBackend().init();
  });

  BCEvent ev(String type, String body, Map<String, dynamic> content) => BCEvent(
    'e1',
    senderId: '@alice:example.org',
    senderName: 'Alice',
    body: body,
    messageType: type,
    eventType: 'm.room.message',
    content: content,
    originServerTs: DateTime.now().millisecondsSinceEpoch,
  );

  Future<void> pumpBubble(
    WidgetTester tester,
    Locale locale,
    BCEvent e, {
    bool isImage = false,
    String? imageUrl,
  }) async {
    // Deferred L10n: resolve this locale's strings before the first frame.
    await tester.runAsync(() => L10n.delegate.load(locale));
    await tester.pumpWidget(
      MaterialApp(
        locale: locale,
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
    // First deferred L10n load per process can land after the first settle.
    await tester.pump(const Duration(milliseconds: 50));
    await tester.pumpAndSettle();
  }

  for (final c in [
    (const Locale('en'), 'video', 'Sticker'),
    (const Locale('ru'), 'видео', 'Стикер'),
  ]) {
    final locale = c.$1;
    testWidgets('video bubble label has file name and play word ($locale)', (
      tester,
    ) async {
      final h = tester.ensureSemantics();
      await pumpBubble(
        tester,
        locale,
        ev('m.video', 'clip-x.mp4', {
          'url': 'mxc://example.org/clip',
          'info': {'mimetype': 'video/mp4'},
        }),
      );
      final word = locale.languageCode == 'ru' ? 'Открыть видео' : 'Open video';
      expect(
        find.bySemanticsLabel(RegExp('^$word clip-x\\.mp4\$')),
        findsOneWidget,
      );
      h.dispose();
    });

    testWidgets('sticker image node has sticker word and name ($locale)', (
      tester,
    ) async {
      final h = tester.ensureSemantics();
      await pumpBubble(
        tester,
        locale,
        ev('m.sticker', 'sticker-y.png', {'url': 'mxc://example.org/st'}),
        isImage: true,
        imageUrl: 'mxc://example.org/st',
      );
      expect(
        find.bySemanticsLabel(RegExp('${c.$3} sticker-y\\.png')),
        findsWidgets,
      );
      h.dispose();
    });
  }
}
