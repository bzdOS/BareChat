// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// A room's end-to-end encryption can never be switched off in Matrix, and a
// missing reading is not a "no". After a restart the local cache can be only
// partly restored and the first sync ticks then carry the room without an
// encryption state, or with a stale `false`. Both used to flow through the
// room store (which wrote the absent field as a reported `false`) into the
// open chat, which then claimed "This room is not end-to-end encrypted" and
// dropped the lock marks of a room that is encrypted.
//
// Driven through the live sync path (backend.syncPoll -> SyncUseCase ->
// RoomStore -> ChatController.onSync), not by poking the controller fields,
// because the defect lives in the hand-over between those pieces.
import 'package:barechat/barechat/barechat_backend.dart';
import 'package:barechat/barechat/domain/matrix_backend.dart';
import 'package:barechat/barechat/domain/models.dart';
import 'package:barechat/barechat/domain/room_store.dart';
import 'package:barechat/barechat/ui/chat_controller.dart';
import 'package:barechat/barechat/ui/chat_view.dart';
import 'package:barechat/l10n/l10n.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:shared_preferences/shared_preferences.dart';

const _id = '!r:localhost';

class _Backend implements MatrixBackend {
  List<BCSyncResult?> pollResults = const [];
  int polled = 0;

  @override
  String? get userId => '@me:localhost';
  @override
  Future<void> syncStart({String? since}) async {}
  @override
  Future<void> markRead(String roomId, String eventId) async {}
  @override
  Future<BCSyncResult?> syncPoll() async {
    if (polled >= pollResults.length) return null;
    return pollResults[polled++];
  }

  @override
  Future<BCMessagesResult> getMessages(String roomId,
          {String? from, int limit = 30}) async =>
      BCMessagesResult(<BCEvent>[], end: '');
  @override
  Future<BCRoom?> getRoom(String roomId) async => null;
  @override
  Future<List<BCRoom>> getRooms() async => [];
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
  Future<List<Map<String, dynamic>>> getPendingSends(String roomId) async =>
      const [];
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// One sync tick carrying this room; [encrypted] null leaves the field out,
/// the way the core does while the state is unknown.
BCSyncResult _tick({bool? encrypted}) => BCSyncResult('b', rooms: [
      BCRoom.fromJson({
        'id': _id,
        'name': 'R',
        'membership': 'join',
        'is_encrypted': ?encrypted,
      }),
    ]);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late _Backend backend;

  setUpAll(() async {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    await initializeDateFormatting();
  });
  setUp(() {
    backend = _Backend();
    BareChatBackend.injectTestBackend(backend);
  });
  tearDown(() {
    BareChatBackend().stopSync();
    BareChatBackend.resetBackend();
  });

  group('RoomStore merge', () {
    BCRoom json(bool? enc) => BCRoom.fromJson({
          'id': _id,
          'is_encrypted': ?enc,
        });

    test('encrypted then false: stays encrypted', () {
      final s = RoomStore()..merge([json(true)]);
      s.merge([json(false)]);
      expect(s.byId(_id)!.isEncrypted, isTrue);
    });

    test('encrypted then field absent: stays encrypted', () {
      final s = RoomStore()..merge([json(true)]);
      s.merge([json(null)]);
      expect(s.byId(_id)!.isEncrypted, isTrue);
      expect(s.byId(_id)!.encryptionReported, isTrue);
    });

    test('field never reported then absent again: still unreported', () {
      final s = RoomStore()..merge([json(null)]);
      s.merge([json(null)]);
      expect(s.byId(_id)!.encryptionReported, isFalse);
    });

    test('honest unencrypted room stays reported false', () {
      final s = RoomStore()..merge([json(false)]);
      s.merge([json(false)]);
      expect(s.byId(_id)!.encryptionReported, isTrue);
      expect(s.byId(_id)!.isEncrypted, isFalse);
    });
  });

  group('controller over the live sync path', () {
    Future<ChatController> run(
      WidgetTester tester,
      List<BCSyncResult> ticks,
    ) async {
      final c = ChatController(_id, BareChatBackend());
      backend.pollResults = ticks;
      await BareChatBackend().startSync();
      for (var i = 0; i < 100 && backend.polled < ticks.length; i++) {
        await tester.pump(const Duration(milliseconds: 100));
      }
      expect(backend.polled, ticks.length, reason: 'all ticks were consumed');
      await tester.pump(const Duration(milliseconds: 100));
      // The pending sync timer must be gone before the test body returns.
      BareChatBackend().stopSync();
      return c;
    }

    testWidgets('(a) seen encrypted, then a tick says false: stays encrypted',
        (tester) async {
      final c = await run(tester, [_tick(encrypted: true), _tick(encrypted: false)]);
      expect(c.isEncrypted, isTrue);
      expect(c.isConfirmedUnencrypted, isFalse);
      c.dispose();
    });

    testWidgets('(b) restart with an incomplete cache: no field, no claim', (tester) async {
      final c = await run(tester, [_tick(), _tick()]);
      expect(c.encryptionKnown, isFalse);
      expect(c.isConfirmedUnencrypted, isFalse);
      c.dispose();
    });

    testWidgets('(c) genuinely unencrypted room: confirmed unencrypted', (tester) async {
      final c = await run(tester, [_tick(encrypted: false), _tick(encrypted: false)]);
      expect(c.isConfirmedUnencrypted, isTrue);
      c.dispose();
    });
  });

  group('banner', () {
    Future<void> pumpUntilPolled(WidgetTester tester, int ticks) async {
      tester.view.physicalSize = const Size(1280, 800);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      backend.pollResults = [for (var i = 0; i < ticks; i++) _tick()];
      await tester.pumpWidget(MaterialApp(
        localizationsDelegates: L10n.localizationsDelegates,
        supportedLocales: L10n.supportedLocales,
        home: const BCChatView(roomId: _id),
      ));
      await BareChatBackend().startSync();
      for (var i = 0; i < 80; i++) {
        await tester.pump(const Duration(milliseconds: 120));
      }
    }

    String bannerText(WidgetTester tester) =>
        L10n.of(tester.element(find.byType(BCChatView)))
            .chatViewUnencryptedBannerText;

    testWidgets('(b) incomplete cache after restart: no "not protected" banner',
        (tester) async {
      await pumpUntilPolled(tester, 3);
      expect(backend.polled, 3);
      expect(find.text(bannerText(tester)), findsNothing);
      BareChatBackend().stopSync();
    });

    testWidgets('(a) encrypted, then a false tick: no banner', (tester) async {
      await pumpUntilPolled(tester, 0);
      backend.pollResults = [_tick(encrypted: true), _tick(encrypted: false)];
      backend.polled = 0;
      for (var i = 0; i < 40; i++) {
        await tester.pump(const Duration(milliseconds: 120));
      }
      expect(backend.polled, 2);
      expect(find.text(bannerText(tester)), findsNothing);
      BareChatBackend().stopSync();
    });

    testWidgets('(c) genuinely unencrypted room: banner shown', (tester) async {
      await pumpUntilPolled(tester, 0);
      backend.pollResults = [_tick(encrypted: false)];
      backend.polled = 0;
      for (var i = 0; i < 40; i++) {
        await tester.pump(const Duration(milliseconds: 120));
      }
      expect(backend.polled, 1);
      expect(find.text(bannerText(tester)), findsWidgets);
      BareChatBackend().stopSync();
    });
  });
}
