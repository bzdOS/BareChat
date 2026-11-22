// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// The open-chat screen: the top edge of the message list under the header.
// A bubble scrolled half under the header used to leave its bottom strip as a
// blank white card against the page background; the edge now fades out.
import 'dart:ui' as ui;

import 'package:barechat/barechat/barechat_backend.dart';
import 'package:barechat/barechat/domain/matrix_backend.dart';
import 'package:barechat/barechat/domain/models.dart';
import 'package:barechat/barechat/ui/chat_view.dart';
import 'package:barechat/barechat/ui/widgets/message_bubble.dart';
import 'package:barechat/l10n/l10n.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:shared_preferences/shared_preferences.dart';

const _roomId = '!r:localhost';
const _count = 30;

BCEvent _msg(String id, String sender, String body, {int n = 0}) => BCEvent(
  id,
  senderId: sender,
  senderName: sender == '@me:localhost' ? 'Me' : 'Zara',
  body: body,
  messageType: 'm.text',
  eventType: 'm.room.message',
  originServerTs: 1700000000000 + n * 60000,
  status: BCEventStatus.sent,
);

class _Backend implements MatrixBackend {
  @override
  String? get userId => '@me:localhost';
  @override
  Future<void> syncStart({String? since}) async {}
  @override
  Future<void> markRead(String roomId, String eventId) async {}
  @override
  Future<void> setTyping(String roomId, bool typing) async {}
  @override
  Future<BCSyncResult?> syncPoll() async => BCSyncResult('b', rooms: const []);
  @override
  Future<BCMessagesResult> getMessages(
    String roomId, {
    String? from,
    int limit = 30,
  }) async => BCMessagesResult([
    for (var i = 0; i < _count; i++)
      _msg('\$e$i', '@zara:localhost', 'body number $i', n: _count - i),
  ], end: '');
  @override
  Future<BCRoom?> getRoom(String roomId) async =>
      BCRoom(roomId, name: 'room', memberCount: 3, isEncrypted: true);
  @override
  Future<List<BCRoom>> getRooms() async => [
    BCRoom(_roomId, name: 'room', memberCount: 3, isEncrypted: true),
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
  Future<List<BCUser>> getMembers(String roomId) async => const [];
  @override
  String? getAccessTokenSync() => null;
  @override
  Future<String?> decryptMedia(String jobId, String fileJson) async => null;
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() async {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    await initializeDateFormatting();
  });
  tearDown(BareChatBackend.resetBackend);

  testWidgets('a bubble cut by the header leaves no blank card at the edge', (
    tester,
  ) async {
    BareChatBackend.injectTestBackend(_Backend());
    await BareChatBackend().startSync();
    tester.view.physicalSize = const Size(1280, 720);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final boundary = GlobalKey();
    await tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: L10n.localizationsDelegates,
        supportedLocales: L10n.supportedLocales,
        home: RepaintBoundary(
          key: boundary,
          child: const BCChatView(roomId: _roomId),
        ),
      ),
    );
    for (var i = 0; i < 30; i++) {
      await tester.pump(const Duration(milliseconds: 120));
    }
    tester.takeException();

    final listFinder = find.byWidgetPredicate(
      (w) => w is ListView && w.reverse,
    );
    expect(listFinder, findsOneWidget);
    final scrollable = tester.state<ScrollableState>(
      find.descendant(of: listFinder, matching: find.byType(Scrollable)),
    );
    final listTop = tester.getRect(listFinder).top;

    // Scroll so that a bubble's lower 12px stay below the header edge.
    scrollable.position.jumpTo(scrollable.position.maxScrollExtent / 2);
    await tester.pump();
    Finder? cut;
    for (final e in tester.elementList(find.byType(BCMessageBubble))) {
      final r = tester.getRect(find.byElementPredicate((x) => x == e));
      if (r.bottom > listTop + 40) {
        if (cut == null ||
            r.bottom <
                tester.getRect(cut).bottom) {
          cut = find.byElementPredicate((x) => x == e);
        }
      }
    }
    expect(cut, isNotNull, reason: 'a bubble must be on screen');
    final bottom = tester.getRect(cut!).bottom;
    scrollable.position.jumpTo(
      scrollable.position.pixels + (listTop + 12 - bottom),
    );
    await tester.pump();
    final r = tester.getRect(cut);
    expect(r.top, lessThan(listTop), reason: 'the bubble must be cut');
    expect(r.bottom, greaterThan(listTop + 4));

    final rb = tester.renderObject<RenderRepaintBoundary>(
      find.byKey(boundary),
    );
    final data = (await tester.runAsync(() async {
      final image = await rb.toImage();
      return image.toByteData(format: ui.ImageByteFormat.rawRgba);
    }))!;
    Color at(double x, double y) {
      final o = (y.toInt() * 1280 + x.toInt()) * 4;
      return Color.fromARGB(
        255,
        data.getUint8(o),
        data.getUint8(o + 1),
        data.getUint8(o + 2),
      );
    }

    double dist(Color a, Color b) =>
        ((a.r - b.r).abs() + (a.g - b.g).abs() + (a.b - b.b).abs()) * 255;

    // The page colour: a pixel in the empty margin left of the column.
    final page = at(20, listTop + 6);
    final x = r.left + r.width / 2;
    final edge = at(x, listTop + 1);
    expect(
      dist(edge, page),
      lessThan(8),
      reason: 'the strip at the very edge must fade into the page colour',
    );
    await tester.pumpWidget(const SizedBox());
    BareChatBackend.resetBackend();
    await tester.pump(const Duration(seconds: 60));
  });
}
