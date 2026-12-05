// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

import 'dart:async';
import 'dart:io';

import 'package:barechat/barechat/app/app_state.dart';
import 'package:barechat/barechat/domain/matrix_backend.dart';
import 'package:barechat/barechat/domain/models.dart';
import 'package:barechat/barechat/domain/notification_decision.dart';
import 'package:barechat/barechat/domain/sync_usecase.dart';
import 'package:barechat/barechat/features/temp_cleanup.dart';
import 'package:barechat/barechat/generated/settings.g.dart';
import 'package:barechat/barechat/ui/chat_controller.dart';
import 'notification_l10n_en.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _FakeBackend implements MatrixBackend {
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _PollBackend implements MatrixBackend, EventNotifyActionsSource {
  /// The account's default push rules: every event notifies.
  @override
  Future<EventNotifyActions> eventNotifyActions(String roomId, String eventId) async =>
      const EventNotifyActions(notify: true, highlight: false);

  final List<BCSyncResult?> results;
  int i = 0;

  /// When set, the poll for result [gateAt] waits for [gate], so a test can
  /// read what the previous result left before the next one arrives.
  final int? gateAt;
  final Completer<void> gate = Completer<void>();
  _PollBackend(this.results, {this.gateAt});

  @override
  Future<void> syncStart({String? since}) async {}

  @override
  Future<BCSyncResult?> syncPoll() async {
    if (gateAt != null && i == gateAt) await gate.future;
    return i >= results.length ? null : results[i++];
  }

  @override
  String? get userId => '@me:localhost';

  @override
  Future<List<BCRoom>> getRooms() async => const [];

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  setUpAll(loadEnL10n);
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    await AppState().setBool(SettingKeys.showContent, true);
  });

  test('redaction of a notified event removes its line; last line gone '
      'drops the room notification state', () async {
    final useCase = SyncUseCase(_FakeBackend());
    final room = BCRoom('!g:server.org', name: 'G', isDirectChat: false);
    BCEvent ev(String id, String body) => BCEvent(
      id,
      senderId: '@a:server.org',
      senderName: 'A',
      body: body,
      eventType: 'm.room.message',
    );
    await useCase.debugShowRoomNotification(room, ev('e1', 'one'));
    await useCase.debugShowRoomNotification(room, ev('e2', 'two'));

    expect(await useCase.handleRedaction(room, 'e1'), isTrue);
    var style = useCase.messagingStyleFor(
      room.id,
      conversationTitle: 'G',
      isGroup: true,
      l10n: enL10n,
    );
    expect(style!.messages!.map((m) => m.text), ['two']);
    expect(useCase.lastPostedBodyForTest, 'a: two');

    expect(await useCase.handleRedaction(room, 'unknown'), isFalse);
    expect(await useCase.handleRedaction(room, 'e2'), isTrue);
    style = useCase.messagingStyleFor(
      room.id,
      conversationTitle: 'G',
      isGroup: true,
      l10n: enL10n,
    );
    expect(style, isNull);
  });

  test(
    'sync: message notifies, next sync with its redaction drops the line',
    () async {
      final ev = BCEvent(
        'e1',
        senderId: '@other:example.org',
        body: 'hello',
        eventType: 'm.room.message',
      );
      final redaction = BCEvent(
        'r1',
        senderId: '@other:example.org',
        eventType: 'm.room.redaction',
        content: {'redacts': 'e1'},
      );
      BCRoom room(List<BCEvent> n) => BCRoom(
        '!r:l',
        name: 'r',
        hasNewMessages: true,
        latestEvent: ev,
        newEvents: n,
      );
      await AppState().setBool(SettingKeys.notifyGroupRooms, true);
      await AppState().setBool(SettingKeys.notifyFirstUnreadOnly, false);
      final backend = _PollBackend(
        [
          BCSyncResult(
            'b1',
            rooms: [
              room([ev]),
            ],
          ),
          BCSyncResult(
            'b2',
            rooms: [
              room([redaction]),
            ],
          ),
        ],
        gateAt: 1,
      );
      final uc = SyncUseCase(backend);
      await uc.initNotifications();
      String lines() =>
          uc
              .messagingStyleFor(
                '!r:l',
                conversationTitle: 'r',
                isGroup: false,
                l10n: enL10n,
              )
              ?.messages
              ?.map((m) => m.text)
              .join('|') ??
          'none';
      // REQ-PUSH-031: notifications run on a chain after the sync emit, so
      // each read waits for that chain; b2 is held back until b1 is read.
      final seen = <String>[];
      final first = uc.onSync.first;
      uc.start();
      await first.timeout(const Duration(seconds: 8));
      await uc.notificationsIdleForTest;
      seen.add(lines());
      final second = uc.onSync.first;
      backend.gate.complete();
      await second.timeout(const Duration(seconds: 8));
      await uc.notificationsIdleForTest;
      seen.add(lines());
      uc.stop();
      expect(seen, ['hello', 'none']);
    },
  );

  test('server m.upload.size caps the limit when smaller, never raises it', () {
    const mb = 1024 * 1024;
    expect(() => checkAttachmentSize(60 * mb), returnsNormally);
    expect(
      () => checkAttachmentSize(60 * mb, serverLimitBytes: 50 * mb),
      throwsA(
        isA<AttachmentTooLargeException>().having(
          (e) => e.limitBytes,
          'limit',
          50 * mb,
        ),
      ),
    );
    // Server limit larger than the client cap: client cap stays.
    expect(
      () => checkAttachmentSize(300 * mb, serverLimitBytes: 500 * mb),
      throwsA(
        isA<AttachmentTooLargeException>().having(
          (e) => e.limitBytes,
          'limit',
          maxAttachmentBytes,
        ),
      ),
    );
    // Null / non-positive server value leaves the client limit alone.
    expect(
      () => checkAttachmentSize(60 * mb, serverLimitBytes: 0),
      returnsNormally,
    );
  });

  test('voice temp files older than 24h are removed, nothing else', () async {
    final dir = await Directory.systemTemp.createTemp('bc_voice_prune_');
    try {
      final old = File('${dir.path}/voice_1.m4a')..writeAsStringSync('x');
      final oldOgg = File('${dir.path}/voice_2.ogg')..writeAsStringSync('x');
      final fresh = File('${dir.path}/voice_3.m4a')..writeAsStringSync('x');
      final other = File('${dir.path}/other_old.m4a')..writeAsStringSync('x');
      final past = DateTime.now().subtract(const Duration(hours: 25));
      old.setLastModifiedSync(past);
      oldOgg.setLastModifiedSync(past);
      other.setLastModifiedSync(past);

      final removed = await TempCleanup.pruneVoiceTemp(dir);

      expect(removed, 2);
      expect(old.existsSync(), isFalse);
      expect(oldOgg.existsSync(), isFalse);
      expect(fresh.existsSync(), isTrue);
      expect(other.existsSync(), isTrue);
    } finally {
      dir.deleteSync(recursive: true);
    }
  });
}
