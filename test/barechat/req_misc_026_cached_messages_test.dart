// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// REQ-MISC-026: live-verified against the real mrgd homeserver
// (requirements/audit/other.xml) — a room with cached history shows
// "Couldn't load messages" instead of its already-cached content when
// opened offline. native/barechat_core/src/lib.rs's `barechat_get_messages`
// now falls back to matrix-sdk's `RoomEventCache` when the live call fails
// (see that file's `cache_fallback_response` and its own unit tests for the
// Rust-side proof, including that an EMPTY cache must still surface the
// original error rather than fabricate a successful empty room).
//
// This file covers the DART-SIDE half: `ChatController.loadMessages` must
// read the new `BCMessagesResult.fromCache` flag the native layer added and
// expose it as `showingCachedMessages`, distinctly from `loadError` (a
// cache hit is a SUCCESSFUL load, not a failure) — same fake-backend
// pattern as req_chat_064_065_pending_sends_test.dart, no live homeserver
// needed since this only checks how the Dart layer reacts to what the
// backend already reports.
import 'package:barechat/barechat/barechat_backend.dart';
import 'package:barechat/barechat/domain/matrix_backend.dart';
import 'package:barechat/barechat/domain/models.dart';
import 'package:barechat/barechat/ui/chat_controller.dart';
import 'package:flutter_test/flutter_test.dart';

/// Scriptable fake covering only what these tests touch (same
/// `noSuchMethod`-covers-the-rest pattern as
/// req_chat_064_065_pending_sends_test.dart's `_FakeBackend`).
class _FakeBackend implements MatrixBackend {
  BCMessagesResult Function()? onGetMessages;

  @override
  String? get userId => '@me:localhost';

  @override
  Future<void> syncStart({String? since}) async {}

  @override
  Future<BCSyncResult?> syncPoll() async => null;

  @override
  Future<List<Map<String, dynamic>>> getPendingSends(String roomId) async =>
      const [];

  // loadMessages() marks the room read when events.isNotEmpty (default
  // "sendReadReceipts" setting is on) — a plain no-op here, since read
  // receipts are not what these tests are about.
  @override
  Future<void> markRead(String roomId, String eventId) async {}

  @override
  Future<BCMessagesResult> getMessages(
    String roomId, {
    String? from,
    int limit = 30,
  }) async => onGetMessages!();

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

BCEvent fakeEvent(String id) => BCEvent(
  id,
  eventType: 'm.room.message',
  senderId: '@someone:localhost',
  originServerTs: 1000,
  body: 'hello from before offline',
  content: {'body': 'hello from before offline'},
);

void main() {
  const roomId = '!cached:s.org';

  setUp(() {
    BareChatBackend.injectTestBackend(_FakeBackend());
  });
  tearDown(BareChatBackend.resetBackend);

  test(
    'a cache-fallback load (fromCache: true) sets showingCachedMessages and keeps the events',
    () async {
      final backend = _FakeBackend()
        ..onGetMessages = () =>
            BCMessagesResult([fakeEvent('m1')], end: '', fromCache: true);
      BareChatBackend.injectTestBackend(backend);

      final ctrl = ChatController(roomId, BareChatBackend());
      await ctrl.loadMessages();

      expect(ctrl.showingCachedMessages, isTrue);
      expect(
        ctrl.loadError,
        isNull,
        reason: 'a cache hit is a success, not a load failure',
      );
      expect(ctrl.events.map((e) => e.id), contains('m1'));
    },
  );

  test(
    'an ordinary live load (no fromCache) leaves showingCachedMessages false',
    () async {
      final backend = _FakeBackend()
        ..onGetMessages = () => BCMessagesResult([fakeEvent('m2')], end: 'tok');
      BareChatBackend.injectTestBackend(backend);

      final ctrl = ChatController(roomId, BareChatBackend());
      await ctrl.loadMessages();

      expect(ctrl.showingCachedMessages, isFalse);
      expect(ctrl.loadError, isNull);
    },
  );

  test(
    'a live failure with nothing cached still surfaces loadError, not a fabricated empty success',
    () async {
      final backend = _FakeBackend()
        ..onGetMessages = () => throw Exception('GetMessages failed: offline');
      BareChatBackend.injectTestBackend(backend);

      final ctrl = ChatController(roomId, BareChatBackend());
      await ctrl.loadMessages();

      expect(ctrl.loadError, isNotNull);
      expect(ctrl.showingCachedMessages, isFalse);
      expect(ctrl.events, isEmpty);
    },
  );
}
