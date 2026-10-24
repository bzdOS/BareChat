// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// Resnap of the desktop timeline (chat view) at e321742 (dispatch
// (gate-green-desktop lane). Same
// fixture and acceptance assertions as capture_510_frame_test.dart (8
// messages, 4 unread, no statistics on the feed).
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

const _roomId = '!counter:localhost';
final _history = <String>[for (var i = 8; i >= 1; i--) '\$t$i'];
const _unread = 4;
const _readMarker = '\$t4';

BCEvent _event(String id) => BCEvent(
  id,
  senderId: '@bob:localhost',
  body: 'message $id',
  messageType: 'm.text',
  eventType: 'm.room.message',
  originServerTs: 1700000000000 + int.parse(id.substring(2)),
);

class _ReadMarkerBackend implements MatrixBackend {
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
  }) async => BCMessagesResult(_history.map(_event).toList(), end: '');

  @override
  Future<BCRoom?> getRoom(String roomId) async =>
      BCRoom(roomId, name: 'Design', fullyRead: _readMarker, memberCount: 2);

  @override
  Future<List<BCRoom>> getRooms() async => [
    BCRoom(_roomId, name: 'Design', fullyRead: _readMarker, memberCount: 2),
  ];

  @override
  Future<List<BCUser>> getMembers(String roomId) async => [
    BCUser('@bob:localhost', displayName: 'bob', membership: 'join'),
    BCUser('@me:localhost', displayName: 'me', membership: 'join'),
  ];

  @override
  Future<String?> getStateEvent(String roomId, String eventType) async => null;

  @override
  Future<List<String>> getIgnoredUsers() async => const [];

  @override
  Future<String?> getRoomImagePack(String roomId) async => null;

  @override
  Future<String?> getUserImagePack() async => null;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  final repaintKey = GlobalKey();

  TestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(() async {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    await initializeDateFormatting();
  });

  setUp(() {
    BareChatBackend.injectTestBackend(_ReadMarkerBackend());
  });

  tearDown(BareChatBackend.resetBackend);

  testWidgets('capture timeline frame at 1280x800', (tester) async {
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
    for (var i = 0; i < 8; i++) {
      await tester.pump(const Duration(milliseconds: 120));
    }

    expect(find.textContaining('4 unread'), findsOneWidget);
    expect(find.textContaining('unread'), findsOneWidget);
    expect(find.textContaining('8 msgs'), findsOneWidget);
    expect(find.textContaining('Most active'), findsNothing);
    expect(find.textContaining('Last activity'), findsNothing);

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
    const sha = 'e321742';
    final filename = '${ts}_${sha}_timeline.png';
    final path = '${outDir.path}/$filename';
    File(path).writeAsBytesSync(bytes);

    // ignore: avoid_print
    print('FRAME_CAPTURED: $path ${bytes.length} bytes');
    expect(bytes.length, greaterThan(10000));
  });
}
