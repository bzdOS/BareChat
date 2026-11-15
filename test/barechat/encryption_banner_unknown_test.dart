// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// The "not end-to-end encrypted" banner must appear only for a room that is
// reliably known to be unencrypted. The single-room lookup does not report
// encryption at all, which used to be read as "not encrypted" and showed the
// banner in encrypted rooms.
import 'package:barechat/barechat/barechat_backend.dart';
import 'package:barechat/barechat/domain/matrix_backend.dart';
import 'package:barechat/barechat/domain/models.dart';
import 'package:barechat/barechat/ui/chat_controller.dart';
import 'package:barechat/barechat/ui/chat_view.dart';
import 'package:barechat/l10n/l10n.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _Backend implements MatrixBackend {
  Future<BCRoom?> Function(String) room = (id) async => null;
  String? encryptionState;

  @override
  String? get userId => '@me:localhost';
  @override
  Future<void> syncStart({String? since}) async {}
  @override
  Future<void> markRead(String roomId, String eventId) async {}
  @override
  Future<BCSyncResult?> syncPoll() async => null;
  @override
  Future<BCMessagesResult> getMessages(String roomId,
          {String? from, int limit = 30}) async =>
      BCMessagesResult(<BCEvent>[], end: '');
  @override
  Future<BCRoom?> getRoom(String roomId) => room(roomId);
  @override
  Future<List<BCRoom>> getRooms() async => [];
  @override
  Future<String?> getStateEvent(String roomId, String eventType) async =>
      eventType == 'm.room.encryption' ? encryptionState : null;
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
  Future<List<Map<String, dynamic>>> getPendingSends(String roomId) async =>
      const [];
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const id = '!r:localhost';
  late _Backend backend;

  setUpAll(() async {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    await initializeDateFormatting();
  });
  setUp(() {
    backend = _Backend();
    BareChatBackend.injectTestBackend(backend);
  });
  tearDown(BareChatBackend.resetBackend);

  group('controller state', () {
    Future<ChatController> loaded() async {
      final c = ChatController(id, BareChatBackend());
      addTearDown(c.dispose);
      await c.loadRoomInfo();
      return c;
    }

    test('single-room lookup without the field: unknown, not unencrypted',
        () async {
      backend.room = (r) async => BCRoom.fromJson({'id': r, 'name': 'R'});
      final c = await loaded();
      expect(c.encryptionKnown, isFalse);
      expect(c.isConfirmedUnencrypted, isFalse);
    });

    test('lookup failing: unknown', () async {
      backend.room = (r) async => throw Exception('db locked');
      final c = await loaded();
      expect(c.isConfirmedUnencrypted, isFalse);
    });

    test('lookup missing the room: unknown', () async {
      final c = await loaded();
      expect(c.isConfirmedUnencrypted, isFalse);
    });

    test('state event with an algorithm: encrypted', () async {
      backend.room = (r) async => BCRoom.fromJson({'id': r, 'name': 'R'});
      backend.encryptionState = '{"algorithm":"m.megolm.v1.aes-sha2"}';
      final c = await loaded();
      expect(c.isEncrypted, isTrue);
      expect(c.isConfirmedUnencrypted, isFalse);
    });

    test('explicit is_encrypted:false: confirmed unencrypted', () async {
      backend.room =
          (r) async => BCRoom.fromJson({'id': r, 'is_encrypted': false});
      final c = await loaded();
      expect(c.isConfirmedUnencrypted, isTrue);
    });
  });

  group('banner', () {
    Future<void> pump(WidgetTester tester) async {
      tester.view.physicalSize = const Size(1280, 800);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      await tester.pumpWidget(MaterialApp(
        localizationsDelegates: L10n.localizationsDelegates,
        supportedLocales: L10n.supportedLocales,
        home: const BCChatView(roomId: id),
      ));
      for (var i = 0; i < 20; i++) {
        await tester.pump(const Duration(milliseconds: 120));
      }
    }

    String bannerText(WidgetTester tester) =>
        L10n.of(tester.element(find.byType(BCChatView)))
            .chatViewUnencryptedBannerText;

    testWidgets('unknown encryption state: no banner', (tester) async {
      backend.room = (r) async => BCRoom.fromJson({'id': r, 'name': 'R'});
      await pump(tester);
      expect(find.text(bannerText(tester)), findsNothing);
      expect(tester.takeException(), isNull);
    });

    testWidgets('encrypted: no banner', (tester) async {
      backend.room = (r) async => BCRoom(r, name: 'R', isEncrypted: true);
      await pump(tester);
      expect(find.text(bannerText(tester)), findsNothing);
    });

    testWidgets('confirmed unencrypted: banner', (tester) async {
      backend.room = (r) async => BCRoom(r, name: 'R', isEncrypted: false);
      await pump(tester);
      expect(find.text(bannerText(tester)), findsWidgets);
    });
  });
}
