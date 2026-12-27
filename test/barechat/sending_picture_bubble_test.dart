// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// A picture, a video and a file that have not left the device show themselves:
// while the send runs, and in an account opened again while they wait.

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:barechat/barechat/barechat_backend.dart';
import 'package:barechat/barechat/domain/models.dart';
import 'package:barechat/barechat/features/encrypted_media.dart';
import 'package:barechat/barechat/features/outgoing_preview.dart';
import 'package:barechat/barechat/generated/design_icons.g.dart';
import 'package:barechat/barechat/ui/widgets/bc_icon.dart';
import 'package:barechat/barechat/ui/chat_controller.dart';
import 'package:barechat/barechat/ui/widgets/message_bubble.dart';
import 'package:barechat/l10n/l10n.dart';

import '../mocks/mock_matrix_backend.dart';

const _room = '!room:localhost';

/// A 1x1 PNG.
final _png = base64Decode(
  'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8DwHwAFBQIAX8jx0gAAAABJRU5ErkJggg==',
);

class _Waiting extends MockMatrixBackend {
  _Waiting(this.file);
  final String file;
  List<Map<String, dynamic>> pending = [];

  Future<int> serverUploadLimit() async => 1 << 30;

  /// The network is gone: the send never answers.
  @override
  Future<Map<String, dynamic>?> sendMedia(
    String roomId,
    List<int> bytes,
    String mimeType,
    String filename, {
    String? caption,
    String? replyEventId,
    int? width,
    int? height,
    int? durationMs,
    bool isVoice = false,
    bool videoNote = false,
    List<int>? thumbnailBytes,
    String? thumbnailMimeType,
    int? thumbnailWidth,
    int? thumbnailHeight,
    String? sendToken,
  }) => Completer<Map<String, dynamic>?>().future;

  @override
  Future<List<Map<String, dynamic>>> getPendingSends(String roomId) async =>
      pending;

  @override
  Future<BCMessagesResult> getMessages(
    String roomId, {
    String? from,
    int limit = 30,
  }) async => BCMessagesResult(<BCEvent>[], end: '');

  @override
  Future<String?> decryptMedia(String jobId, String fileJson) async => file;
}

Widget _bubbles(List<BCEvent> events) => MaterialApp(
  localizationsDelegates: L10n.localizationsDelegates,
  supportedLocales: L10n.supportedLocales,
  home: Scaffold(
    body: ListView(
      children: [
        for (final e in events)
          BCMessageBubble(
            event: e,
            roomId: _room,
            outgoing: true,
            canRedactOthers: false,
            reactions: const [],
            resolveMxc: (s) => s,
            isImage: e.messageType == 'm.image',
            // As the chat view passes it: the picture's encrypted source.
            imageFile: e.messageType == 'm.image'
                ? (e.content?['file'] as Map?)?.cast<String, dynamic>()
                : null,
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
      ],
    ),
  ),
);

void main() {
  late _Waiting backend;

  setUpAll(() async {
    SharedPreferences.setMockInitialValues({});
    await initializeDateFormatting();
    await L10n.delegate.load(const Locale('en'));
    final dir = await Directory.systemTemp.createTemp('bcpic');
    final file = File('${dir.path}/queued.png')..writeAsBytesSync(_png);
    backend = _Waiting(file.path);
    BareChatBackend.injectTestBackend(backend);
  });

  tearDownAll(BareChatBackend.resetBackend);

  Finder playMark() => find.byWidgetPredicate(
    (w) => w is BCIcon && w.glyph == BCIcons.playCircle,
  );

  void expectThemselves(WidgetTester tester) {
    expect(playMark(), findsOneWidget, reason: 'the video is told apart');
    expect(find.byType(Image), findsNWidgets(2), reason: 'picture and poster');
    expect(
      find.byWidgetPredicate(
        (w) =>
            w is BCIcon &&
            (w.glyph == BCIcons.imageOff || w.glyph == BCIcons.refresh),
      ),
      findsNothing,
      reason: 'no load failure',
    );
  }

  /// A file has no picture: its bubble shows the size it carries.
  void expectSizedFile(List<BCEvent> events) => expect(
    events
        .singleWhere((e) => e.messageType == 'm.file')
        .content?['info']?['size'],
    400,
  );

  testWidgets('while the send runs', (tester) async {
    final chat = ChatController(_room, BareChatBackend.screen());
    unawaited(chat.sendMedia(_png, 'image/png', 'photo.png', 'm.image'));
    unawaited(
      chat.sendMedia(
        Uint8List(400),
        'video/mp4',
        'clip.mp4',
        'm.video',
        thumbnailBytes: _png,
        thumbnailMimeType: 'image/png',
      ),
    );
    unawaited(
      chat.sendMedia(Uint8List(400), 'application/pdf', 'notes.pdf', 'm.file'),
    );
    await tester.pumpWidget(_bubbles(chat.events));
    await tester.pumpWidget(_bubbles(chat.events));
    await tester.pump(const Duration(milliseconds: 100));
    expectThemselves(tester);
    expectSizedFile(chat.events);
    chat.dispose();
  });

  testWidgets('in an account opened again', (tester) async {
    Map<String, dynamic> entry(
      String txn,
      String type,
      String name, {
      String? media,
      String? thumbnail,
    }) => {
      'transaction_id': txn,
      'msgtype': type,
      'body': name,
      'content': {
        'info': {'size': 400},
        'x_local_media': media,
        'x_local_thumbnail': thumbnail,
      },
    };
    const held = 'mxc://held.localhost/';
    backend.pending = [
      entry('1', 'm.image', 'photo.png', media: '${held}1'),
      entry(
        '2',
        'm.video',
        'clip.mp4',
        media: '${held}2',
        thumbnail: 'mxc://held-thumb.localhost/2',
      ),
      entry('3', 'm.file', 'notes.pdf', media: '${held}3'),
    ];
    final chat = ChatController(_room, BareChatBackend.screen());
    await tester.runAsync(chat.loadMessages);
    await tester.pumpWidget(_bubbles(chat.events));
    for (var i = 0; i < 3; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    expectThemselves(tester);
    expectSizedFile(chat.events);
    chat.dispose();
  });

  /// The delivered event of the same send: a server source, the same info.
  BCEvent delivered(BCEvent e) {
    final video = e.messageType == 'm.video';
    final info = {
      ...?(e.content?['info'] as Map?)?.cast<String, dynamic>(),
      if (video) 'thumbnail_file': {'url': 'mxc://s/poster-${e.id}'},
    };
    return BCEvent(
      e.id,
      body: e.body,
      messageType: e.messageType,
      originServerTs: e.originServerTs,
      content: {
        'info': info,
        'file': {'url': 'mxc://s/${e.id}'},
      },
    );
  }

  testWidgets('delivery changes neither size nor padding', (tester) async {
    final chat = ChatController(_room, BareChatBackend.screen());
    unawaited(
      chat.sendMedia(
        _png,
        'image/png',
        'photo.png',
        'm.image',
        // Wider than the footer: a narrower picture lets the time and status
        // marks, which differ by state, set the bubble's width.
        width: 320,
        height: 192,
      ),
    );
    unawaited(
      chat.sendMedia(
        Uint8List(400),
        'video/mp4',
        'clip.mp4',
        'm.video',
        width: 320,
        height: 180,
        durationMs: 5000,
        thumbnailBytes: _png,
        thumbnailMimeType: 'image/png',
      ),
    );
    await tester.pump(const Duration(milliseconds: 100));
    expect(chat.events, hasLength(2));
    for (final pending in chat.events.toList()) {
      Future<(Size, Rect)> shown(BCEvent event) async {
        await tester.pumpWidget(_bubbles([event]));
        for (var i = 0; i < 3; i++) {
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 30)),
          );
          await tester.pump(const Duration(milliseconds: 100));
        }
        final bubble = tester.getRect(find.byType(BCMessageBubble));
        final media = tester.getRect(find.byType(ClipRRect).last);
        return (bubble.size, media.shift(-bubble.topLeft));
      }

      final before = await shown(pending);
      final after = await shown(delivered(pending));
      expect(after, before, reason: '${pending.messageType}');
    }
    chat.dispose();
  });

  testWidgets('nothing of a session stays after it is left', (tester) async {
    final event = BCEvent('left', messageType: 'm.image', body: 'photo.png');
    Future<void> fill() async {
      OutgoingPreview.hold(event.id, _png);
      await tester.runAsync(
        () => EncryptedMediaCache.resolve(event.id, {'url': 'mxc://s/left'}),
      );
      expect(OutgoingPreview.heldBytes, greaterThan(0));
      expect(EncryptedMediaCache.known({'url': 'mxc://s/left'}), isNotNull);
    }

    void expectForgotten(String when) {
      expect(OutgoingPreview.heldBytes, 0, reason: when);
      expect(OutgoingPreview.of(event), isNull, reason: when);
      expect(
        EncryptedMediaCache.known({'url': 'mxc://s/left'}),
        isNull,
        reason: when,
      );
    }

    BareChatBackend.enableTestMode();
    addTearDown(BareChatBackend.disableTestMode);
    await fill();
    await tester.runAsync(() => BareChatBackend().init());
    expectForgotten('the account was switched');
    await fill();
    await tester.runAsync(() => BareChatBackend().signOut());
    expectForgotten('signed out');
  });
}
