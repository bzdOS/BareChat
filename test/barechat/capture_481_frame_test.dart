// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
import 'dart:convert';
import 'dart:io';

import 'dart:ui' as ui;

import 'package:barechat/barechat/barechat_backend.dart';
import 'package:barechat/barechat/domain/matrix_backend.dart';
import 'package:barechat/barechat/domain/models.dart';
import 'package:barechat/barechat/ui/chat_view.dart';
import 'package:barechat/l10n/l10n.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:shared_preferences/shared_preferences.dart';

const _fixturePngBase64 =
    'iVBORw0KGgoAAAANSUhEUgAAAPAAAACgCAIAAAC9uXYyAAABXUlEQVR42u3UMRGAMBBEUY5JjQUEpKGOhnjAXRSgKXUkxMfxnoSdPxt3ew/I4jQBggZBg6BB0AgaBA2CBkGDoBE0CBoEDYIGQSNoEDQIGgQNgkbQIGgQNAgaBI2gQdAgaBA0CBpBg6BB0CBoEDSCBkGDoEHQIGgEDYIGQYOgQdAIGgQNggZBg6ARNAgaBA2CRtCQQ6yvWwEPDYIGQYOgETQIGgQNggZBI2gQNAgaBA2CRtAgaBA0CBoEjaBB0CBoEDQIGkGDoEHQIGgQNIIGQYOgQdAgaAQNggZBg6ARNORQ5lhWwEODoEHQIGgEDYIGQYOgQdAIGgQNggZBg6ARNAgaBA2CBkEjaBA0CBoEDYJG0CBoEDQIGgSNoEHQIGgQNAgaQYOgQdAgaAQNOWxDogbQC5G/XQAAAABJRU5ErkJggg==';

/// 240×160 PNG declared in [B5] fixture (its declared [w]/[h] is what the
/// media block sizes itself to). Decoded and written to a temp file by
/// [setUpAll] — the media arrives from local bytes, never the network.
const _fixtureWidth = 240;
const _fixtureHeight = 160;

late String _fixturePath;

const _roomId = '!media:localhost';
final _history = <BCEvent>[
  BCEvent(
    '\$t1',
    senderId: '@bob:localhost',
    body: 'Unread for the room list',
    messageType: 'm.text',
    eventType: 'm.room.message',
    originServerTs: DateTime.now().millisecondsSinceEpoch - 15 * 60000,
  ),
  BCEvent(
    '\$img1',
    senderId: '@bob:localhost',
    body: 'photo.png',
    messageType: 'm.image',
    eventType: 'm.room.message',
    originServerTs: DateTime.now().millisecondsSinceEpoch - 14 * 60000,
    content: const {
      // Local-bytes attachment instead of a network mxc URL: the media
      // block is then delivered through the app's own file path
      // (EncryptedMediaCache.resolve → Image.file), so the image actually
      // assembles at its declared size instead of collapsing on the
      // mock-HTTP 400 every flutter widget test gets.
      'file': {'url': 'mxc://localhost/photo', 'mimetype': 'image/png'},
      'info': {
        'w': _fixtureWidth,
        'h': _fixtureHeight,
        'size': 406,
        'mimetype': 'image/png',
      },
    },
  ),
];

class _MediaBackend implements MatrixBackend {
  @override
  String? get userId => '@me:localhost';

  @override
  Future<void> syncStart({String? since}) async {}

  @override
  Future<void> markRead(String roomId, String eventId) async {}

  @override
  Future<BCSyncResult?> syncPoll() async => null;

  @override
  Future<BCMessagesResult> getMessages(
    String roomId, {
    String? from,
    int limit = 30,
  }) async => BCMessagesResult(_history, end: '');

  @override
  Future<BCRoom?> getRoom(String roomId) async =>
      BCRoom(roomId, name: 'Media', memberCount: 2);

  @override
  Future<List<BCRoom>> getRooms() async => [
    BCRoom(_roomId, name: 'Media', memberCount: 2),
  ];

  @override
  Future<String?> getStateEvent(String roomId, String eventType) async => null;

  @override
  Future<List<String>> getIgnoredUsers() async => const [];

  // The media path asks the backend for a live token through
  // BareChatBackend.mediaAuthHeaders (barechat_backend.dart:902). Without
  // this override the fake's noSuchMethod fallback throws
  // NoSuchMethodError while building BCMediaImage and the frame is never
  // written. No token means no Authorization header, so the mxc request
  // still fails exactly as this harness expects.
  @override
  String? getAccessTokenSync() => null;

  // Local-bytes delivery: the event is an attachment (content.file), so
  // BCMediaImage asks EncryptedMediaCache for a path and renders Image.file.
  // The fake answers with the decoded fixture written by setUpAll — no
  // network request is ever made for the media block.
  @override
  Future<String?> decryptMedia(String jobId, String fileJson) async =>
      _fixturePath;

  @override
  Future<String?> getRoomImagePack(String roomId) async => null;

  @override
  Future<String?> getUserImagePack() async => null;

  @override
  Future<List<BCUser>> getMembers(String roomId) async => const [];

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// Walk up from [from] to the first RenderDecoratedBox whose decoration
/// carries a box shadow — the message bubble Container itself (every other
/// decorated box inside the bubble — the media placeholder cards — has a
/// color/radius but no shadow).
RenderBox bubbleBoxOf(RenderBox from) {
  RenderObject? node = from;
  while (node != null) {
    if (node is RenderDecoratedBox) {
      final dec = node.decoration;
      if (dec is BoxDecoration && dec.boxShadow != null) {
        return node as RenderBox;
      }
    }
    node = node.parent;
  }
  throw StateError('no bubble RenderDecoratedBox above the media block');
}

void main() {
  final repaintKey = GlobalKey();

  TestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(() async {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    await initializeDateFormatting();
    final dir = await Directory.systemTemp.createTemp('barechat-481-media');
    final file = File('${dir.path}/photo.png');
    file.writeAsBytesSync(base64Decode(_fixturePngBase64));
    _fixturePath = file.path;
    addTearDown(() => dir.deleteSync(recursive: true));
  });

  setUp(() {
    BareChatBackend.injectTestBackend(_MediaBackend());
  });

  tearDown(BareChatBackend.resetBackend);

  testWidgets('capture 481 acceptance frame (chat-media)', (tester) async {
    tester.view.physicalSize = const Size(1280, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: L10n.localizationsDelegates,
        supportedLocales: L10n.supportedLocales,
        home: RepaintBoundary(
          key: repaintKey,
          child: const BCChatView(roomId: _roomId),
        ),
      ),
    );
    for (var i = 0; i < 10; i++) {
      await tester.pump(const Duration(milliseconds: 120));
    }

    // 481 post-conditions, measured on the render tree before the frame is
    // written so a run aborted at the known flutter-test shutdown hang
    // still carries the evidence.
    //
    // The media arrives from local bytes (see _fixturePngBase64 and the
    // fake's decryptMedia), so the image is assembled and on screen — the
    // media block is measured on the loaded image, not on an error card.
    //
    // That load is real async work (EncryptedMediaCache.resolve →
    // Image.file → engine decode) and the fake-async pump above does not
    // run it: without a runAsync window the keyed media block never
    // reaches the render tree. Each round gives the codec real time and
    // then pumps the frame its completion schedules.
    final mediaKey = find.byKey(const ValueKey<int>(0));
    for (var i = 0; i < 20 && mediaKey.evaluate().isEmpty; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 20)),
      );
      await tester.pump();
    }
    expect(
      mediaKey,
      findsOneWidget,
      reason: 'the keyed media block must be on screen for the frame',
    );
    expect(
      find.text('Image failed to load'),
      findsNothing,
      reason: 'local bytes must actually load the media',
    );
    final mediaBox = mediaKey.evaluate().first.findRenderObject()! as RenderBox;
    // Media block = the ClipRRect the loaded image sits in (the clamp
    // _ImageContent._buildImage wraps it with), sized by _mediaWidth.
    var clip = mediaBox.parent;
    while (clip != null && clip is! RenderClipRRect) {
      clip = clip.parent;
    }
    final block = (clip ?? mediaBox) as RenderBox;
    final bubble = bubbleBoxOf(mediaBox);

    final caption = find.text('photo.png');
    expect(caption, findsOneWidget);
    final captionBox =
        caption.evaluate().first.findRenderObject()! as RenderBox;
    final captionPos = captionBox.localToGlobal(Offset.zero);
    final bubblePos = bubble.localToGlobal(Offset.zero);

    final blockW = block.size.width;
    final bubbleW = bubble.size.width;
    final leftInset = captionPos.dx - bubblePos.dx;
    final captionRight = captionPos.dx + captionBox.size.width - bubblePos.dx;

    late List<int> bytes;
    await tester.runAsync(() async {
      final renderObject =
          repaintKey.currentContext!.findRenderObject()
              as RenderRepaintBoundary;
      final image = await renderObject.toImage();
      final byteData = await image.toByteData(format: ui.ImageByteFormat.png);
      bytes = byteData!.buffer.asUint8List();
      image.dispose();
    });

    final outDir = Directory(
      Platform.environment['BARECHAT_SHOTS_LINUX'] ?? Directory.systemTemp.path,
    );
    outDir.createSync(recursive: true);

    final now = DateTime.now().toUtc();
    final ts =
        '${now.year}${now.month.toString().padLeft(2, '0')}${now.day.toString().padLeft(2, '0')}-${now.hour.toString().padLeft(2, '0')}${now.minute.toString().padLeft(2, '0')}';
    final sha = Platform.environment['BC_FRAME_SHA'] ?? 'unknown';
    final filename = '${ts}_${sha}_chat-media.png';
    final path = '${outDir.path}/$filename';
    File(path).writeAsBytesSync(bytes);

    expect(bytes.length, greaterThan(10000));

    // Acceptance: the media block is proportionate (not the full feed
    // width) and the caption sits inside the bubble with a real inset.
    expect(
      blockW,
      lessThanOrEqualTo(480.0),
      reason:
          'media block must hug its content, not the 0.75×screen bubble '
          'allowance (960px at 1280)',
    );
    expect(blockW, greaterThanOrEqualTo(96.0));
    expect(
      bubbleW,
      lessThanOrEqualTo(480.0 + 4),
      reason: 'bubble hugs the media block + its 2px padding',
    );
    expect(leftInset, greaterThanOrEqualTo(6.0));
    expect(
      captionRight,
      lessThanOrEqualTo(bubbleW),
      reason: 'caption must end inside the bubble',
    );
  });
}
