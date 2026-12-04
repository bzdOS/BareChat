// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

// covers: REQ-PUSH-031
import 'dart:async';

import 'package:barechat/barechat/app/app_state.dart';
import 'package:barechat/barechat/domain/matrix_backend.dart';
import 'package:barechat/barechat/domain/models.dart';
import 'package:barechat/barechat/domain/notification_decision.dart';
import 'package:barechat/barechat/domain/sync_usecase.dart';
import 'package:barechat/barechat/generated/settings.g.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'notification_l10n_en.dart';

/// Backend whose push-rule lookup waits on a per-room gate the test controls.
class _Backend implements MatrixBackend, EventNotifyActionsSource {
  final List<BCSyncResult?> results;
  final Map<String, Completer<void>> gates = {};
  final List<String> lookups = [];
  int i = 0;
  _Backend(this.results);

  @override
  Future<EventNotifyActions> eventNotifyActions(
    String roomId,
    String eventId,
  ) async {
    lookups.add(roomId);
    final gate = gates[roomId];
    if (gate != null) await gate.future;
    return const EventNotifyActions(notify: true, highlight: false);
  }

  @override
  Future<void> syncStart({String? since}) async {}

  @override
  Future<BCSyncResult?> syncPoll() async =>
      i >= results.length ? null : results[i++];

  @override
  String? get userId => '@me:localhost';

  @override
  Future<List<BCRoom>> getRooms() async => const [];

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

BCRoom _room(String id, String ev) => BCRoom(
  id,
  name: id,
  hasNewMessages: true,
  latestEvent: BCEvent(
    ev,
    senderId: '@other:example.org',
    body: 'hello $ev',
    eventType: 'm.room.message',
  ),
);

String _style(SyncUseCase uc, String id) =>
    (uc
        .messagingStyleFor(
          id,
          conversationTitle: id,
          isGroup: false,
          l10n: enL10n,
        )
        ?.messages
        ?.map((m) => m.text)
        .join('|')) ??
    'none';

Future<SyncUseCase> _make(_Backend b) async {
  SharedPreferences.setMockInitialValues({});
  await AppState().setBool(SettingKeys.notifyGroupRooms, true);
  await AppState().setBool(SettingKeys.notifyFirstUnreadOnly, false);
  final uc = SyncUseCase(b);
  await uc.initNotifications();
  return uc;
}

void main() {
  setUpAll(loadEnL10n);
  TestWidgetsFlutterBinding.ensureInitialized();

  test(
    'new message is emitted and stored while the notification lookup is blocked; '
    'then shown exactly once and not again on the next tick',
    () async {
      final b = _Backend([
        BCSyncResult('b1', rooms: [_room('!r:l', 'e1')]),
        BCSyncResult('b2', rooms: [_room('!r:l', 'e1')]),
      ]);
      b.gates['!r:l'] = Completer<void>();
      final uc = await _make(b);
      final first = uc.onSync.first;
      uc.start();
      final res = await first.timeout(const Duration(seconds: 8));
      // a: on screen while the push-rule lookup is still blocked.
      expect(res.rooms.map((r) => r.latestEvent?.id), contains('e1'));
      expect(uc.store.byId('!r:l')?.latestEvent?.id, 'e1');
      expect(b.gates['!r:l']!.isCompleted, isFalse);
      expect(_style(uc, '!r:l'), 'none');

      // b: release it; exactly one notification.
      b.gates['!r:l']!.complete();
      await uc.notificationsIdleForTest;
      expect(_style(uc, '!r:l'), 'hello e1');

      // Next tick with the same latest id: not shown again.
      while (b.i < 2) {
        await Future<void>.delayed(const Duration(milliseconds: 50));
      }
      await Future<void>.delayed(const Duration(milliseconds: 100));
      await uc.notificationsIdleForTest;
      uc.stop();
      expect(_style(uc, '!r:l'), 'hello e1');
      expect(b.lookups, ['!r:l']);
    },
  );

  test(
    'notifications of consecutive ticks are shown in arrival order',
    () async {
      final b = _Backend([
        BCSyncResult('b1', rooms: [_room('!r1:l', 'e1')]),
        BCSyncResult('b2', rooms: [_room('!r2:l', 'e2')]),
      ]);
      b.gates['!r1:l'] = Completer<void>();
      final uc = await _make(b);
      final two = uc.onSync.take(2).toList();
      uc.start();
      await two.timeout(const Duration(seconds: 8));
      // Both ticks are on screen; R1's lookup is blocked, so R2 must wait
      // behind it instead of overtaking.
      expect(uc.store.byId('!r2:l')?.latestEvent?.id, 'e2');
      expect(b.lookups, ['!r1:l']);
      expect(_style(uc, '!r2:l'), 'none');
      b.gates['!r1:l']!.complete();
      await uc.notificationsIdleForTest;
      uc.stop();
      expect(b.lookups, ['!r1:l', '!r2:l']);
      expect(_style(uc, '!r1:l'), 'hello e1');
      expect(_style(uc, '!r2:l'), 'hello e2');
    },
  );
}
